"""Real-time AeroPilot execution engine.

Connects Screen Stream + AXUIElement Context -> Streaming Planner -> LineParser
-> 2-Tier Safety Gate -> Overlay / Foreground / Background Executor.
Supports true line-by-line streaming (`stream_goal`), Dry-Run & Guide modes,
Double-Esc emergency stop, and session usage tracking.
"""

from __future__ import annotations

from dataclasses import dataclass
import threading
import time
from typing import Any, Callable, Iterator

from aeropilot.config import AeroPilotConfig
from aeropilot.decision import FastDecisionMonitor
from aeropilot.protocol import ActionCommand, DisplayGeometry, LineParser
from aeropilot.providers import PlannerProvider, create_provider
from aeropilot.safety import SafetyDecision, SafetyGate, SafetyVerdict
from aeropilot.vision import FrameChangeDetector, ScreenFrame


@dataclass
class ExecutionEvent:
    timestamp: float
    command: ActionCommand
    verdict: SafetyVerdict
    status: str  # "executed" | "dry_run" | "guide_overlay" | "blocked" | "awaiting_confirm" | "aborted"
    screen_point: tuple[float, float] | None = None
    note: str = ""

    def to_dict(self) -> dict[str, Any]:
        return {
            "timestamp": self.timestamp,
            "command": self.command.to_dict(),
            "verdict": self.verdict.to_dict(),
            "status": self.status,
            "screen_point": list(self.screen_point) if self.screen_point else None,
            "note": self.note,
        }


ActionDispatcher = Callable[[ActionCommand, tuple[float, float] | None, str], None]
ConfirmationCallback = Callable[[ActionCommand, SafetyVerdict], bool]


class EmergencyStopTracker:
    """Implements the universal Double-Esc within 1.0 second emergency kill switch."""

    def __init__(self, window_seconds: float = 1.0) -> None:
        self.window_seconds = window_seconds
        self._last_esc_ts: float = 0.0
        self._stop_event = threading.Event()

    def register_escape_press(self, now: float | None = None) -> bool:
        """Record an Esc press. Returns True and triggers abort if pressed twice within window."""
        ts = time.monotonic() if now is None else now
        if self._last_esc_ts > 0.0 and (ts - self._last_esc_ts) <= self.window_seconds:
            self._stop_event.set()
            self._last_esc_ts = 0.0
            return True
        self._last_esc_ts = ts
        return False

    def trigger(self) -> None:
        self._stop_event.set()

    def reset(self) -> None:
        self._stop_event.clear()
        self._last_esc_ts = 0.0

    @property
    def is_triggered(self) -> bool:
        return self._stop_event.is_set()


class AeroPilotEngine:
    """Core real-time orchestrator for AeroPilot."""

    def __init__(
        self,
        config: AeroPilotConfig | None = None,
        provider: PlannerProvider | None = None,
        safety_gate: SafetyGate | None = None,
        dispatcher: ActionDispatcher | None = None,
        confirm_callback: ConfirmationCallback | None = None,
    ) -> None:
        self.config = config or AeroPilotConfig()
        self.decision_monitor = FastDecisionMonitor(self.config)
        self.provider = provider or create_provider(self.config)
        self.safety_gate = safety_gate or SafetyGate(
            confirmations_enabled=self.config.confirmations,
            fast_risk_scorer=self.decision_monitor.score_action_risk,
        )
        self.dispatcher = dispatcher
        self.confirm_callback = confirm_callback
        self.frame_detector = FrameChangeDetector(diff_threshold=self.config.frame_diff_threshold)
        self.emergency_stop = EmergencyStopTracker()
        self.latest_frame: ScreenFrame | None = None
        self.latest_ax_tree: list[dict[str, Any]] = []
        self.history: list[dict[str, str]] = []
        self.audit_log: list[dict[str, Any]] = []
        self.total_steps_executed: int = 0
        self._lock = threading.Lock()

    def reconfigure(self, updates: dict[str, Any]) -> dict[str, Any]:
        """Hot-reload runtime configuration (provider, model, mode, privacy, mouse_speed, etc.)."""
        with self._lock:
            provider_changed = False
            for key, value in updates.items():
                if key == "base_urls" and isinstance(value, dict):
                    for k, v in value.items():
                        self.config.base_urls[str(k)] = str(v)
                    provider_changed = True
                elif hasattr(self.config, key):
                    setattr(self.config, key, value)
                    if key in ("provider", "model", "api_key", "fast_model"):
                        provider_changed = True
            self.safety_gate.confirmations_enabled = bool(self.config.confirmations)
            self.frame_detector.diff_threshold = float(self.config.frame_diff_threshold)
            if provider_changed:
                self.provider = create_provider(self.config)
                self.decision_monitor = FastDecisionMonitor(self.config)
            return self.config.to_dict()

    def ingest_frame(self, frame: ScreenFrame, force: bool = False) -> bool:
        """Store a new frame if it passed privacy filters and changed beyond threshold."""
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

    def ingest_ax_tree(self, elements: list[dict[str, Any]]) -> int:
        """Store semantic Accessibility (AXUIElement) elements from the active/target macOS app."""
        with self._lock:
            self.latest_ax_tree = elements[:80]
            return len(self.latest_ax_tree)

    def _geometry_for_frame(self, frame: ScreenFrame | None) -> DisplayGeometry:
        if frame is None:
            return DisplayGeometry()
        return DisplayGeometry(
            logical_width=frame.logical_width,
            logical_height=frame.logical_height,
            image_width=frame.width,
            image_height=frame.height,
            scale_factor=frame.scale_factor,
            normalized_coords=True,
        )

    def _process_command(
        self,
        cmd: ActionCommand,
        geometry: DisplayGeometry,
        active_frame: ScreenFrame | None,
        active_mode: str,
    ) -> ExecutionEvent:
        if self.emergency_stop.is_triggered:
            verdict = SafetyVerdict(SafetyDecision.BLOCK, "Emergency stop active", 1.0)
            return ExecutionEvent(time.time(), cmd, verdict, "aborted", note="Stopped by user")

        screen_pt: tuple[float, float] | None = None
        if "x" in cmd.args and "y" in cmd.args:
            screen_pt = geometry.to_screen_point(float(cmd.args["x"]), float(cmd.args["y"]))

        context = active_frame.active_app if active_frame else ""
        verdict = self.safety_gate.evaluate(cmd, active_context=context)

        if verdict.decision == SafetyDecision.BLOCK:
            return ExecutionEvent(time.time(), cmd, verdict, "blocked", screen_pt, verdict.reason)

        if verdict.decision == SafetyDecision.CONFIRM:
            approved = False
            if self.confirm_callback is not None:
                approved = bool(self.confirm_callback(cmd, verdict))
            if not approved:
                return ExecutionEvent(
                    time.time(),
                    cmd,
                    verdict,
                    "awaiting_confirm",
                    screen_pt,
                    verdict.reason,
                )

        if active_mode == "dry_run" and cmd.kind not in ("annotate", "say", "done", "wait"):
            status = "dry_run"
            note = f"Dry-run preview at {screen_pt}" if screen_pt else "Dry-run preview"
        elif active_mode == "guide" and cmd.kind not in ("annotate", "say", "done", "wait"):
            status = "guide_overlay"
            note = f"Guide mode: converted {cmd.kind} to overlay highlight"
        else:
            status = "executed"
            note = f"{self.config.execution_mode} dispatch"
            if self.dispatcher is not None:
                self.dispatcher(cmd, screen_pt, self.config.execution_mode)

        self.total_steps_executed += 1
        return ExecutionEvent(time.time(), cmd, verdict, status, screen_pt, note)

    def stream_goal(
        self,
        goal: str,
        frame: ScreenFrame | None = None,
        mode: str | None = None,
    ) -> Iterator[ExecutionEvent]:
        """Yield ExecutionEvents immediately as each DSL line finishes streaming."""
        self.emergency_stop.reset()
        active_mode = mode or self.config.mode
        active_frame = frame or self.latest_frame
        geometry = self._geometry_for_frame(active_frame)
        parser = LineParser()
        recorded: list[ExecutionEvent] = []

        enriched_goal = goal
        if self.latest_ax_tree:
            summary_items = [
                f"{el.get('role', '')}:{el.get('title', '')}@({el.get('x', 0)},{el.get('y', 0)})"
                for el in self.latest_ax_tree[:15]
            ]
            enriched_goal = f"{goal}\n[AX Elements: {', '.join(summary_items)}]"

        for chunk in self.provider.stream_plan(
            enriched_goal, active_frame, mode=active_mode, history=self.history
        ):
            if self.emergency_stop.is_triggered:
                break
            for cmd in parser.feed(chunk):
                ev = self._process_command(cmd, geometry, active_frame, active_mode)
                recorded.append(ev)
                yield ev

        if not self.emergency_stop.is_triggered:
            for cmd in parser.flush():
                ev = self._process_command(cmd, geometry, active_frame, active_mode)
                recorded.append(ev)
                yield ev

        self.history.append({"role": "user", "content": goal})
        self.audit_log.append(
            {
                "timestamp": time.time(),
                "goal": goal,
                "mode": active_mode,
                "provider": self.config.provider,
                "model": self.config.resolved_model(),
                "frame": active_frame.to_summary() if active_frame else None,
                "events": [e.to_dict() for e in recorded],
            }
        )

    def run_goal(
        self,
        goal: str,
        frame: ScreenFrame | None = None,
        mode: str | None = None,
    ) -> list[ExecutionEvent]:
        """Execute a full plan and return all ExecutionEvents."""
        return list(self.stream_goal(goal, frame=frame, mode=mode))
