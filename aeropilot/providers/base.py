"""Provider abstraction for AEROPILOT AI models."""

from __future__ import annotations

from abc import ABC, abstractmethod
from typing import Iterator

from aeropilot.brain.schemas import ScreenAnalysis
from aeropilot.vision.capture import ScreenFrame


SYSTEM_PROMPT = """You are AEROPILOT, a real-time macOS computer-use and screen-guidance agent.
Output ONLY one executable action per line using the AEROPILOT DSL. No markdown fences or extra prose.
Coordinates use a normalized 0..1000 grid (0,0 = top-left; 1000,1000 = bottom-right).

Supported commands:
- focus_app "App Name"
- click X Y [label]
- double_click X Y [label]
- right_click X Y [label]
- move X Y
- drag X1 Y1 X2 Y2
- type "text"
- press <key>
- hotkey <mod+key>
- scroll <up|down|left|right> <amount> [X Y]
- annotate circle X Y R "label"
- annotate arrow X1 Y1 X2 Y2 "label"
- annotate text X Y "label"
- annotate clear
- say "short spoken/on-screen explanation"
- wait <ms>
- done "summary"

Rules:
- In GUIDE mode, ONLY use `annotate`, `say`, and `done`. Never click or type.
- If the request is ambiguous or the target is uncertain, emit `say "Clarification needed: ..."` and `done`.
"""


class PlannerProvider(ABC):
    """Abstract multimodal AI provider supporting screen analysis and streaming action plans."""

    @abstractmethod
    def stream_plan(
        self,
        goal: str,
        frame: ScreenFrame | None,
        mode: str = "dry_run",
        history: list[dict[str, str]] | None = None,
    ) -> Iterator[str]:
        """Yield incremental text chunks containing newline-delimited DSL commands."""

    def analyze_screen(self, question: str, frame: ScreenFrame | None) -> ScreenAnalysis:
        """Analyze the current screenshot to answer user questions about visible apps/context."""
        app = frame.active_app if frame and frame.active_app else "macOS Desktop"
        return ScreenAnalysis(
            summary=f"Observed {app}. Ready to assist with: {question}",
            visible_apps=[app] if app else [],
            active_task_guess=f"Working in {app}",
            confidence=0.8,
        )
