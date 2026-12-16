"""Six-clock session and action latency profiler for AEROPILOT.

Tracks every step across six measurable phases (in milliseconds):
  - obs:   screen observation age before planning
  - net:   network transport / first-byte time
  - inf:   AI model inference latency
  - line:  command line parsing + safety gate time
  - disp:  local OS event dispatch time
  - app:   visible application reaction time
  - fb:    feedback loop round-trip
"""

from __future__ import annotations

from dataclasses import dataclass, field
import time
from typing import Any


class SessionClock:
    """Monotonic session clock anchored at session creation."""

    def __init__(self) -> None:
        self._start = time.monotonic()

    def now(self) -> float:
        return time.monotonic() - self._start

    def from_mono(self, mono_ts: float | None) -> float | None:
        if mono_ts is None:
            return None
        return max(0.0, mono_ts - self._start)


@dataclass
class ActionTiming:
    cmd_id: str
    turn: int
    index: int
    command: str
    frame_t: float
    request_t: float
    headers_t: float | None = None
    line_start_t: float | None = None
    line_done_t: float | None = None
    dispatched_t: float | None = None
    app_response_t: float | None = None
    feedback_t: float | None = None
    waited_user_ms: float = 0.0
    extra: dict[str, Any] = field(default_factory=dict)

    def clocks_ms(self) -> dict[str, float | None]:
        obs = max(0.0, (self.request_t - self.frame_t) * 1000.0)
        net = (
            max(0.0, (self.headers_t - self.request_t) * 1000.0)
            if self.headers_t is not None
            else None
        )
        inf_base = self.headers_t if self.headers_t is not None else self.request_t
        inf = (
            max(0.0, (self.line_start_t - inf_base) * 1000.0)
            if self.line_start_t is not None
            else None
        )
        line = (
            max(0.0, (self.line_done_t - self.line_start_t) * 1000.0)
            if self.line_done_t is not None and self.line_start_t is not None
            else None
        )
        disp = (
            max(0.0, (self.dispatched_t - self.line_done_t) * 1000.0)
            if self.dispatched_t is not None and self.line_done_t is not None
            else None
        )
        app = (
            max(0.0, (self.app_response_t - self.dispatched_t) * 1000.0)
            if self.app_response_t is not None and self.dispatched_t is not None
            else None
        )
        fb = (
            max(0.0, (self.feedback_t - self.app_response_t) * 1000.0)
            if self.feedback_t is not None and self.app_response_t is not None
            else None
        )
        end_t = self.app_response_t or self.dispatched_t or self.line_done_t or self.request_t
        total = max(0.0, (end_t - self.frame_t) * 1000.0)
        return {
            "obs": round(obs, 1),
            "net": round(net, 1) if net is not None else None,
            "inf": round(inf, 1) if inf is not None else None,
            "line": round(line, 1) if line is not None else None,
            "disp": round(disp, 1) if disp is not None else None,
            "app": round(app, 1) if app is not None else None,
            "fb": round(fb, 1) if fb is not None else None,
            "total": round(total, 1),
            "waited_user_ms": round(self.waited_user_ms, 1),
        }

    def to_clock_report(self) -> dict[str, Any]:
        c = self.clocks_ms()
        return {
            "cmd_id": self.cmd_id,
            "command": self.command,
            "turn": self.turn,
            "index": self.index,
            **c,
        }
