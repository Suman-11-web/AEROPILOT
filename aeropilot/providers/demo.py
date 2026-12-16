"""Deterministic zero-key Demo provider for offline testing and dry-run onboarding."""

from __future__ import annotations

from typing import Iterator

from aeropilot.brain.schemas import ScreenAnalysis
from aeropilot.providers.base import PlannerProvider
from aeropilot.vision.capture import ScreenFrame


class DemoProvider(PlannerProvider):
    """Offline scripted provider supporting screen analysis, guide, dry-run, and safety tests."""

    def analyze_screen(self, question: str, frame: ScreenFrame | None) -> ScreenAnalysis:
        app = frame.active_app if frame and frame.active_app else "Finder"
        return ScreenAnalysis(
            summary=f"[Demo] Active application is {app} ({frame.width}x{frame.height}px)." if frame else f"[Demo] Observing {app}.",
            visible_apps=[app],
            active_task_guess=f"Working in {app}",
            confidence=0.92,
        )

    def stream_plan(
        self,
        goal: str,
        frame: ScreenFrame | None,
        mode: str = "dry_run",
        history: list[dict[str, str]] | None = None,
    ) -> Iterator[str]:
        lower = goal.lower()
        if "calculator" in lower or "notes" in lower or "textedit" in lower or "open " in lower:
            app_name = "Calculator"
            if "notes" in lower:
                app_name = "Notes"
            elif "textedit" in lower:
                app_name = "TextEdit"
            chunks = [
                f'say "Opening {app_name}"\n',
                f'focus_app "{app_name}"\n',
                f'done "Opened {app_name} safely"\n',
            ]
        elif "scroll" in lower:
            direction = "up" if "up" in lower else "down"
            chunks = [
                f'say "Scrolling {direction} now"\n',
                f'annotate arrow 500 420 500 620 "Scroll {direction}"\n',
                f"scroll {direction} 5 500 500\n",
                f'done "Scrolled {direction} cleanly"\n',
            ]
        elif mode == "guide" or "guide" in lower or "show me" in lower or "where" in lower:
            chunks = [
                'say "Highlighting the target control on screen"\n',
                'annotate circle 220 90 42 "Click here first"\n',
                'annotate text 220 155 "Use this toolbar control to continue"\n',
                'done "On-screen guidance overlay drawn"\n',
            ]
        elif "delete" in lower or "sudo" in lower:
            chunks = [
                'say "Testing AEROPILOT safety gate"\n',
                'type "sudo rm -rf /tmp/demo"\n',
                'hotkey cmd+q\n',
                'done "Safety check sequence finished"\n',
            ]
        else:
            chunks = [
                f'say "Planning: {goal}"\n',
                'annotate circle 500 120 36 "Search Bar"\n',
                'click 500 120 "Search Bar"\n',
                f'type "{goal[:40]}"\n',
                "press return\n",
                'done "Demo plan completed"\n',
            ]
        for chunk in chunks:
            yield chunk
