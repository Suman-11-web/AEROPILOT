"""Observation-Action-Verification Agent Brain for AEROPILOT.

Ties together Vision (ScreenFrame + AX ElementTable) -> Instant Command Router ->
Provider (Gemini default on EC2/local) -> LineParser -> SafetyEngine ->
ComputerController -> 6-Clock SessionClock -> TaskManager + SQLiteStore.
"""

from __future__ import annotations

import threading
import time
from typing import Any, Iterator

from aeropilot.brain.clock import ActionTiming, SessionClock
from aeropilot.brain.draw import ALL_DRAW_VERBS, DrawBudget, feedback_line
from aeropilot.brain.elements import ElementStore
from aeropilot.brain.instant import is_stop_utterance, match_instant_command
from aeropilot.brain.schemas import ExecutionMode, ScreenAnalysis, TaskState
from aeropilot.computer.controller import ComputerController, ControlResult
from aeropilot.config import AeroPilotConfig
from aeropilot.decision import FastDecisionMonitor
from aeropilot.diagnostics.logging_config import configure_logging
from aeropilot.protocol import LineParser, parse_command_line
from aeropilot.providers import PlannerProvider, create_provider
from aeropilot.safety.engine import SafetyEngine, strip_password_elements
from aeropilot.storage.sqlite_store import SQLiteStore
from aeropilot.tasks.manager import TaskManager, TaskRecord
from aeropilot.tasks.routines import RoutineCatalog, RoutinePlan
from aeropilot.vision.capture import FrameChangeDetector, ScreenFrame
from aeropilot.voice.service import VoiceService


class AgentBrain:
    """Complete AEROPILOT observation-plan-act-verify orchestrator."""

    def __init__(
        self,
        config: AeroPilotConfig | None = None,
        provider: PlannerProvider | None = None,
        store: SQLiteStore | None = None,
    ) -> None:
        self.config = config or AeroPilotConfig()
        self.logger = configure_logging()
        self.store = store or SQLiteStore(":memory:")
        self.clock = SessionClock()
        self.tasks = TaskManager(store=self.store)
        self.decision_monitor = FastDecisionMonitor(self.config)
        self.safety = SafetyEngine(
            confirmations_enabled=self.config.confirmations,
            fast_risk_scorer=self.decision_monitor.score_action_risk,
        )
        self.controller = ComputerController(
            safety_engine=self.safety,
            mode=ExecutionMode(
                self.config.mode
                if self.config.mode in ("dry_run", "background", "drive", "guide")
                else "dry_run"
            ),
        )
        self.provider: PlannerProvider = provider or create_provider(self.config)
        self.voice = VoiceService()
        self.frame_detector = FrameChangeDetector(diff_threshold=self.config.frame_diff_threshold)
        self.elements = ElementStore()
        self.draw_budget = DrawBudget()
        self.routines = RoutineCatalog()

        self.observation_active: bool = False
        self.live_session_active: bool = False
        self.latest_frame: ScreenFrame | None = None
        self.latest_ax_tree: list[dict[str, Any]] = []
        self.latest_timings: list[dict[str, Any]] = []
        self.user_memory: str = ""
        self.draw_feedback: list[str] = []
        self.history: list[dict[str, str]] = []
        self._recent_commands: list[str] = []
        self._emergency_stop = threading.Event()
        self._lock = threading.Lock()

        # Load persisted routines from SQLite
        for raw in self.store.list_routines():
            self.routines.upsert(RoutinePlan.from_dict(raw))

    def start_observation(self) -> None:
        self.observation_active = True

    def stop_observation(self) -> None:
        self.observation_active = False

    def ingest_frame(self, frame: ScreenFrame, force: bool = False) -> bool:
        if not self.observation_active and not force:
            return False
        if frame.active_bundle_id in self.config.excluded_apps:
            return False
        if self.config.private_mode and self.config.private_app_bundle_id:
            if frame.active_bundle_id != self.config.private_app_bundle_id:
                return False
        if self.frame_detector.should_emit(frame, force=force):
            with self._lock:
                self.latest_frame = frame
            return True
        return False

    def ingest_ax_tree(self, elements: list[dict[str, Any]], app_name: str = "", frame_seq: int = 0) -> int:
        sanitized = strip_password_elements(elements[:150])
        table = self.elements.receive(
            {
                "table": f"t_{frame_seq or int(time.time() * 1000)}",
                "frame_seq": frame_seq,
                "frame": [
                    self.latest_frame.width if self.latest_frame else 1280,
                    self.latest_frame.height if self.latest_frame else 800,
                ],
                "app": app_name,
                "elements": sanitized,
            }
        )
        with self._lock:
            self.latest_ax_tree = table.to_list()
            return len(self.latest_ax_tree)

    def handle_draw_event(self, kind: str, ids: list[str] | None = None, by: str = "user") -> str:
        if kind == "cleared":
            self.draw_budget.cleared()
        elif kind == "dismissed":
            self.draw_budget.dismissed(ids or [])
        note = feedback_line(kind, ids, by)
        if note not in self.draw_feedback:
            self.draw_feedback = (self.draw_feedback + [note])[-6:]
        return note

    def set_memory(self, text: str) -> None:
        self.user_memory = text.strip()[:2000]

    def observe(self, question: str = "What applications are open and what am I working on?") -> dict[str, Any]:
        """Analyze the current screen observation (never exposes password fields)."""
        analysis: ScreenAnalysis = self.provider.analyze_screen(question, self.latest_frame)
        return {
            "observation_active": self.observation_active,
            "live_session_active": self.live_session_active,
            "mode": self.controller.mode.value,
            "frame": self.latest_frame.to_summary() if self.latest_frame else None,
            "ax_element_count": len(self.latest_ax_tree),
            "analysis": analysis.to_dict(),
        }

    def set_mode(self, mode: str) -> str:
        resolved = self.controller.set_mode(mode)
        self.config.mode = resolved.value
        return resolved.value

    def emergency_stop(self) -> dict[str, Any]:
        """Immediately halt all active tasks, release inputs, and stop voice/live."""
        self._emergency_stop.set()
        self.live_session_active = False
        self.controller.release_all_inputs()
        self.voice.cancel_session()
        cancelled = self.tasks.cancel_all_active()
        return {"stopped": True, "cancelled_tasks": cancelled}

    def execute_single_action(
        self,
        command_dsl: str,
        mode: str | None = None,
        approved: bool = False,
    ) -> dict[str, Any]:
        """Parse, safety-validate, and execute/preview a single DSL action with 6-clock timing."""
        frame_t = self.clock.now()
        cmd = parse_command_line(command_dsl)
        if cmd is None:
            return {"ok": False, "error": f"Invalid action DSL: {command_dsl}"}
        if cmd.kind in ALL_DRAW_VERBS:
            refusal = self.draw_budget.check_and_record(
                cmd.kind,
                self.clock.now(),
                draw_id=str(cmd.args.get("id", "")) or None,
                keep=bool(cmd.args.get("keep", False)),
            )
            if refusal:
                return {"ok": False, "error": refusal}
        t_start = self.clock.now()
        res = self.controller.dispatch(
            cmd,
            frame=self.latest_frame,
            ax_elements=self.latest_ax_tree,
            mode_override=mode,
            approved=approved,
        )
        t_end = self.clock.now()
        timing = ActionTiming(
            cmd_id=f"act_{int(time.time() * 1000)}",
            turn=1,
            index=1,
            command=command_dsl,
            frame_t=frame_t,
            request_t=t_start,
            line_start_t=t_start,
            line_done_t=t_start,
            dispatched_t=t_end,
        )
        report = timing.to_clock_report()
        self.latest_timings = (self.latest_timings + [report])[-100:]
        return {"ok": True, "result": res.to_dict(), "timing": report}

    def stream_task(
        self,
        goal: str,
        mode: str | None = None,
        approved: bool = False,
        pointer_norm: tuple[int, int] | None = None,
    ) -> tuple[TaskRecord, Iterator[ControlResult]]:
        """Create a tracked task (checking instant commands & routines first) and stream ControlResults."""
        self._emergency_stop.clear()
        self.draw_budget.new_turn()
        active_mode = mode or self.controller.mode.value

        # Handle spoken/typed stop command immediately
        if is_stop_utterance(goal):
            self.emergency_stop()
            task = self.tasks.create_task(
                goal=goal,
                mode=active_mode,
                provider="instant",
                model="instant",
            )
            self.tasks.update_state(task.task_id, TaskState.CANCELLED, summary="Stopped by user directive")
            return task, iter([])

        # Check zero-latency instant commands
        instant = match_instant_command(goal, pointer_norm=pointer_norm)
        if instant is not None:
            task = self.tasks.create_task(
                goal=goal,
                mode=active_mode,
                provider="instant",
                model="instant",
            )
            self.tasks.update_state(task.task_id, TaskState.RUNNING, progress=0.2)

            def _instant_gen() -> Iterator[ControlResult]:
                step_idx = 0
                for dsl in instant.commands:
                    cmd = parse_command_line(dsl)
                    if cmd is None:
                        continue
                    step_idx += 1
                    t0 = self.clock.now()
                    res = self.controller.dispatch(
                        cmd,
                        frame=self.latest_frame,
                        ax_elements=self.latest_ax_tree,
                        mode_override=active_mode,
                        approved=approved,
                    )
                    t1 = self.clock.now()
                    timing = ActionTiming(
                        cmd_id=f"{task.task_id}_{step_idx}",
                        turn=0,
                        index=step_idx,
                        command=dsl,
                        frame_t=t0,
                        request_t=t0,
                        line_start_t=t0,
                        line_done_t=t0,
                        dispatched_t=t1,
                    ).to_clock_report()
                    self.latest_timings = (self.latest_timings + [timing])[-100:]
                    self.store.log_action(
                        task_id=task.task_id,
                        step_index=step_idx,
                        action_type=cmd.kind,
                        target_label=str(cmd.args.get("label", "")),
                        payload=cmd.args,
                        verdict=res.verdict.decision.value,
                        status=res.status,
                        note=res.note,
                        timings=timing,
                    )
                    yield res
                self.tasks.update_state(
                    task.task_id,
                    TaskState.COMPLETED,
                    progress=1.0,
                    steps_completed=step_idx,
                    summary=f"Instant: {instant.summary}",
                )

            return task, _instant_gen()

        task = self.tasks.create_task(
            goal=goal,
            mode=active_mode,
            provider=self.config.provider,
            model=self.config.resolved_model(),
        )
        self.tasks.update_state(task.task_id, TaskState.RUNNING, progress=0.1)

        def _gen() -> Iterator[ControlResult]:
            parser = LineParser()
            step_idx = 0
            frame_t = self.clock.now()
            request_t = self.clock.now()
            turn_cmds: list[str] = []
            raw_chunks: list[str] = []
            ax_lines = self.elements.latest.format_for_prompt(max_items=60) if self.elements.latest else []
            ax_summary = "\n".join(ax_lines)
            try:
                try:
                    plan_stream = self.provider.stream_plan(
                        goal,
                        self.latest_frame,
                        mode=active_mode,
                        history=self.history,
                        ax_summary=ax_summary,
                    )
                except TypeError:
                    plan_stream = self.provider.stream_plan(
                        goal,
                        self.latest_frame,
                        mode=active_mode,
                        history=self.history,
                    )
                for chunk in plan_stream:
                    if self._emergency_stop.is_set() or self.tasks.is_cancelled(task.task_id):
                        self.tasks.update_state(task.task_id, TaskState.CANCELLED, summary="Interrupted by user")
                        return
                    raw_chunks.append(chunk)
                    line_t = self.clock.now()
                    for cmd in parser.feed(chunk):
                        step_idx += 1
                        turn_cmds.append(cmd.raw_line)
                        res = self.controller.dispatch(
                            cmd,
                            frame=self.latest_frame,
                            ax_elements=self.latest_ax_tree,
                            mode_override=active_mode,
                            approved=approved,
                        )
                        disp_t = self.clock.now()
                        timing = ActionTiming(
                            cmd_id=f"{task.task_id}_{step_idx}",
                            turn=1,
                            index=step_idx,
                            command=cmd.raw_line,
                            frame_t=frame_t,
                            request_t=request_t,
                            line_start_t=line_t,
                            line_done_t=line_t,
                            dispatched_t=disp_t,
                        ).to_clock_report()
                        self.latest_timings = (self.latest_timings + [timing])[-100:]
                        self.store.log_action(
                            task_id=task.task_id,
                            step_index=step_idx,
                            action_type=cmd.kind,
                            target_label=str(cmd.args.get("label", "")),
                            payload=cmd.args,
                            verdict=res.verdict.decision.value,
                            status=res.status,
                            note=res.note,
                            timings=timing,
                        )
                        self.tasks.update_state(
                            task.task_id,
                            TaskState.RUNNING,
                            progress=min(0.95, 0.15 * step_idx),
                            steps_completed=step_idx,
                        )
                        yield res

                for cmd in parser.flush():
                    if self._emergency_stop.is_set() or self.tasks.is_cancelled(task.task_id):
                        self.tasks.update_state(task.task_id, TaskState.CANCELLED, summary="Interrupted by user")
                        return
                    step_idx += 1
                    line_t = self.clock.now()
                    res = self.controller.dispatch(
                        cmd,
                        frame=self.latest_frame,
                        ax_elements=self.latest_ax_tree,
                        mode_override=active_mode,
                        approved=approved,
                    )
                    disp_t = self.clock.now()
                    turn_cmds.append(cmd.raw_line)
                    timing = ActionTiming(
                        cmd_id=f"{task.task_id}_{step_idx}",
                        turn=1,
                        index=step_idx,
                        command=cmd.raw_line,
                        frame_t=frame_t,
                        request_t=request_t,
                        line_start_t=line_t,
                        line_done_t=line_t,
                        dispatched_t=disp_t,
                    ).to_clock_report()
                    self.latest_timings = (self.latest_timings + [timing])[-100:]
                    self.store.log_action(
                        task_id=task.task_id,
                        step_index=step_idx,
                        action_type=cmd.kind,
                        target_label=str(cmd.args.get("label", "")),
                        payload=cmd.args,
                        verdict=res.verdict.decision.value,
                        status=res.status,
                        note=res.note,
                        timings=timing,
                    )
                    yield res

                # If the model answered conversationally in plain text without DSL prefixes, emit a say command cleanly.
                if step_idx == 0:
                    plain_reply = " ".join("".join(raw_chunks).replace("```", "").split()).strip()
                    if plain_reply:
                        safe_reply = plain_reply.replace('"', "'")[:600]
                        say_cmd = parse_command_line(f'say "{safe_reply}"')
                        if say_cmd is not None:
                            step_idx = 1
                            turn_cmds.append(say_cmd.raw_line)
                            res = self.controller.dispatch(
                                say_cmd,
                                frame=self.latest_frame,
                                ax_elements=self.latest_ax_tree,
                                mode_override=active_mode,
                                approved=approved,
                            )
                            yield res

                self._recent_commands = turn_cmds[-10:]
                self.history.append({"role": "user", "content": goal})
                say_texts = [
                    line[4:].strip().strip('"').strip("'")
                    for line in turn_cmds
                    if line.startswith("say ") and line[4:].strip()
                ]
                done_texts = [
                    line[5:].strip().strip('"').strip("'")
                    for line in turn_cmds
                    if line.startswith("done ") and line[5:].strip()
                ]
                if say_texts:
                    summary_text = " ".join(say_texts)
                elif done_texts:
                    summary_text = " ".join(done_texts)
                else:
                    summary_text = f"Completed {step_idx} step(s) in {active_mode} mode"
                self.tasks.update_state(
                    task.task_id,
                    TaskState.COMPLETED,
                    progress=1.0,
                    steps_completed=step_idx,
                    summary=summary_text,
                )
            except Exception as exc:
                self.tasks.update_state(task.task_id, TaskState.FAILED, error=str(exc))
                raise

        return task, _gen()
