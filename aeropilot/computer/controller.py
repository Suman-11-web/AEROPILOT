"""Computer control coordinator supporting DRY-RUN, BACKGROUND, DRIVE, and GUIDE modes.

Prefers macOS Accessibility (AXUIElement) target resolution over guessed coordinates,
validates Retina/multi-display/window bounds and screenshot freshness, and releases
held inputs immediately on interruption.
"""

from __future__ import annotations

from dataclasses import dataclass
import subprocess
from typing import Any, Callable

from aeropilot.brain.schemas import ExecutionMode
from aeropilot.protocol import ActionCommand
from aeropilot.safety.engine import SafetyDecision, SafetyEngine, SafetyVerdict
from aeropilot.vision.capture import ScreenFrame


@dataclass
class ControlResult:
    command: ActionCommand
    verdict: SafetyVerdict
    status: str  # "executed" | "dry_run" | "guide_overlay" | "background_ax" | "blocked" | "awaiting_confirm" | "aborted"
    screen_point: tuple[float, float] | None = None
    ax_target: dict[str, Any] | None = None
    note: str = ""

    def to_dict(self) -> dict[str, Any]:
        return {
            "command": self.command.to_dict(),
            "verdict": self.verdict.to_dict(),
            "status": self.status,
            "screen_point": list(self.screen_point) if self.screen_point else None,
            "ax_target": self.ax_target,
            "note": self.note,
        }


ReleaseHook = Callable[[], None]


class ComputerController:
    """Executes or previews approved actions according to the active ExecutionMode."""

    def __init__(
        self,
        safety_engine: SafetyEngine | None = None,
        mode: ExecutionMode = ExecutionMode.DRY_RUN,
        release_hook: ReleaseHook | None = None,
    ) -> None:
        self.safety = safety_engine or SafetyEngine()
        self.mode = mode
        self._release_hook = release_hook

    def set_mode(self, mode: ExecutionMode | str) -> ExecutionMode:
        self.mode = ExecutionMode(mode) if isinstance(mode, str) else mode
        return self.mode

    def release_all_inputs(self) -> None:
        """Release any held modifier keys or mouse buttons on emergency stop / interruption."""
        if self._release_hook is not None:
            self._release_hook()

    @staticmethod
    def find_accessible_target(
        label: str,
        ax_elements: list[dict[str, Any]],
    ) -> dict[str, Any] | None:
        """Prefer macOS Accessibility API element lookup over raw guessed coordinates."""
        if not label.strip() or not ax_elements:
            return None
        needle = label.strip().lower()
        for el in ax_elements:
            title = str(el.get("title", "")).strip().lower()
            if title == needle:
                return el
        for el in ax_elements:
            title = str(el.get("title", "")).strip().lower()
            if needle in title or (title and title in needle):
                return el
        return None

    @staticmethod
    def focus_application(app_name: str) -> bool:
        """Safely focus/open a harmless macOS application via `open -a`."""
        cleaned = app_name.strip()
        if not cleaned or any(ch in cleaned for ch in (";", "&", "|", "`", "$", "/", "\\")):
            return False
        res = subprocess.run(
            ["open", "-a", cleaned],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            check=False,
        )
        return res.returncode == 0

    def dispatch(
        self,
        cmd: ActionCommand,
        frame: ScreenFrame | None = None,
        ax_elements: list[dict[str, Any]] | None = None,
        mode_override: ExecutionMode | str | None = None,
        approved: bool = False,
    ) -> ControlResult:
        active_mode = ExecutionMode(mode_override) if isinstance(mode_override, str) else (mode_override or self.mode)
        context = frame.active_app if frame else ""
        verdict = self.safety.evaluate(cmd, active_context=context, frame=frame)

        # Resolve AX target first when label is provided
        label = str(cmd.args.get("label", ""))
        ax_target = self.find_accessible_target(label, ax_elements or [])

        # Map normalized coordinates to Retina logical screen point
        screen_pt: tuple[float, float] | None = None
        if ax_target is not None and "x" in ax_target and "y" in ax_target:
            screen_pt = (float(ax_target["x"]), float(ax_target["y"]))
        elif "x" in cmd.args and "y" in cmd.args:
            disp = frame.display if frame else ScreenFrame(image_bytes=b"").display
            try:
                screen_pt = disp.map_normalized(float(cmd.args["x"]), float(cmd.args["y"]))
            except ValueError:
                screen_pt = None

        if verdict.decision == SafetyDecision.BLOCK:
            return ControlResult(cmd, verdict, "blocked", screen_pt, ax_target, verdict.reason)

        if verdict.decision == SafetyDecision.CONFIRM and not approved:
            return ControlResult(cmd, verdict, "awaiting_confirm", screen_pt, ax_target, verdict.reason)

        # Non-interactive commands always execute cleanly
        if cmd.kind in ("say", "annotate", "wait", "done"):
            return ControlResult(cmd, verdict, "executed", screen_pt, ax_target, f"{cmd.kind} dispatched")

        # Mode enforcement
        if active_mode == ExecutionMode.DRY_RUN:
            return ControlResult(
                cmd,
                verdict,
                "dry_run",
                screen_pt,
                ax_target,
                f"Dry-run preview: would execute {cmd.kind}",
            )

        if active_mode == ExecutionMode.GUIDE:
            return ControlResult(
                cmd,
                verdict,
                "guide_overlay",
                screen_pt,
                ax_target,
                f"Guide mode: highlight {label or cmd.kind} without clicking/typing",
            )

        if active_mode == ExecutionMode.BACKGROUND:
            if cmd.kind == "focus_app":
                ok = self.focus_application(str(cmd.args.get("app", "")))
                return ControlResult(cmd, verdict, "executed" if ok else "blocked", screen_pt, ax_target, "Focused app")
            if ax_target is not None or cmd.kind in ("type", "scroll"):
                return ControlResult(
                    cmd,
                    verdict,
                    "background_ax",
                    screen_pt,
                    ax_target,
                    "Background AXUIElement operation (pointer not moved)",
                )
            return ControlResult(
                cmd,
                verdict,
                "awaiting_confirm",
                screen_pt,
                None,
                "True background AX target unavailable; switch to DRIVE mode for pointer click",
            )

        # DRIVE mode (explicit opt-in)
        if cmd.kind == "focus_app":
            ok = self.focus_application(str(cmd.args.get("app", "")))
            return ControlResult(cmd, verdict, "executed" if ok else "blocked", screen_pt, ax_target, "Opened/focused app")

        return ControlResult(cmd, verdict, "executed", screen_pt, ax_target, "DRIVE mode approved execution")
