"""Screen drawing & visual annotation budget manager for AEROPILOT.

Allows Guide, Dry-Run, Background, and Drive modes to draw non-destructive
shapes, numbered steps, arrows, glass cards, and written answers on screen
while enforcing per-turn, rate, and kept-drawing caps.
"""

from __future__ import annotations

from collections import deque
from dataclasses import dataclass, field
import re
from typing import Any

ALL_DRAW_VERBS = frozenset({
    "box", "highlight", "circle", "ellipse", "line", "arrow",
    "stroke", "step", "label", "card", "text", "pen", "marker",
    "erase", "clear", "answer", "annotate",
})

EVENT_KINDS = frozenset({"cleared", "dismissed", "moved", "paused", "resumed"})
DRAW_ID_RE = re.compile(r"^[A-Za-z0-9_-]{1,24}$")

MAX_DRAWS_PER_TURN = 12
MAX_DRAWS_PER_10S = 24
MAX_KEPT_DRAWS = 8
MAX_ANSWERS_PER_TURN = 2


@dataclass
class DrawBudget:
    """Enforces drawing rate limits and kept-annotation slots per session."""

    turn_draws: int = 0
    turn_answers: int = 0
    kept_ids: set[str] = field(default_factory=set)
    recent_timestamps: deque[float] = field(default_factory=deque)

    def new_turn(self) -> None:
        self.turn_draws = 0
        self.turn_answers = 0

    def check_and_record(
        self,
        verb: str,
        now_s: float,
        *,
        draw_id: str | None = None,
        keep: bool = False,
    ) -> str | None:
        """Return refusal reason string if over budget, or None if permitted."""
        if verb in ("clear", "erase"):
            if verb == "clear":
                self.kept_ids.clear()
            elif draw_id:
                self.kept_ids.discard(draw_id)
            return None

        while self.recent_timestamps and (now_s - self.recent_timestamps[0]) > 10.0:
            self.recent_timestamps.popleft()

        if self.turn_draws >= MAX_DRAWS_PER_TURN:
            return f"draw limit: max {MAX_DRAWS_PER_TURN} draw commands per turn"
        if len(self.recent_timestamps) >= MAX_DRAWS_PER_10S:
            return f"draw rate limit: max {MAX_DRAWS_PER_10S} draw commands per 10s"
        if verb == "answer" and self.turn_answers >= MAX_ANSWERS_PER_TURN:
            return f"answer limit: max {MAX_ANSWERS_PER_TURN} answer cards per turn"

        if keep:
            slot = draw_id or f"anon_{len(self.kept_ids) + 1}"
            if slot not in self.kept_ids and len(self.kept_ids) >= MAX_KEPT_DRAWS:
                return f"kept draw limit: max {MAX_KEPT_DRAWS} persistent drawings on screen"
            self.kept_ids.add(slot)

        self.turn_draws += 1
        if verb == "answer":
            self.turn_answers += 1
        self.recent_timestamps.append(now_s)
        return None

    def cleared(self) -> None:
        self.kept_ids.clear()

    def dismissed(self, ids: list[str]) -> None:
        for item in ids:
            self.kept_ids.discard(item)


def feedback_line(kind: str, ids: list[str] | None = None, by: str = "user") -> str:
    """Format a client draw.event into a single concise planner feedback line."""
    id_part = f" ({', '.join(ids)})" if ids else ""
    if kind == "cleared":
        return f"All on-screen drawings were cleared by {by}."
    if kind == "dismissed":
        return f"On-screen drawing{id_part} was dismissed by {by}."
    if kind == "moved":
        return f"Anchored drawing{id_part} moved with its window; re-check coordinates before acting."
    if kind == "paused":
        return "User paused on-screen drawing."
    if kind == "resumed":
        return "User resumed on-screen drawing."
    return f"Draw event: {kind}{id_part}"
