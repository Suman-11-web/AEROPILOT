"""Multi-display Retina vision observation, staleness validation, and frame throttling."""

from __future__ import annotations

import base64
from dataclasses import dataclass, field
import hashlib
import time
from typing import Any


@dataclass(frozen=True)
class WindowBounds:
    x: float
    y: float
    width: float
    height: float

    def contains(self, px: float, py: float) -> bool:
        return self.x <= px <= (self.x + self.width) and self.y <= py <= (self.y + self.height)


@dataclass(frozen=True)
class DisplayInfo:
    """Represents a single physical/logical macOS display (primary or secondary)."""

    display_id: int = 1
    origin_x: float = 0.0
    origin_y: float = 0.0
    logical_width: float = 1440.0
    logical_height: float = 900.0
    scale_factor: float = 2.0
    is_primary: bool = True

    def contains_point(self, x: float, y: float) -> bool:
        return (
            self.origin_x <= x <= (self.origin_x + self.logical_width)
            and self.origin_y <= y <= (self.origin_y + self.logical_height)
        )

    def map_normalized(self, nx: float, ny: float) -> tuple[float, float]:
        """Map 0..1000 normalized coordinates to logical macOS points on this display."""
        if not (0.0 <= nx <= 1000.0 and 0.0 <= ny <= 1000.0):
            raise ValueError(f"Normalized coordinate ({nx}, {ny}) out of bounds [0, 1000]")
        return (
            round(self.origin_x + (nx / 1000.0) * self.logical_width, 2),
            round(self.origin_y + (ny / 1000.0) * self.logical_height, 2),
        )


@dataclass
class ScreenFrame:
    """A timestamped screenshot observation with multi-display and window metadata."""

    image_bytes: bytes
    mime_type: str = "image/jpeg"
    width: int = 1280
    height: int = 800
    logical_width: float = 1440.0
    logical_height: float = 900.0
    origin_x: float = 0.0
    origin_y: float = 0.0
    scale_factor: float = 2.0
    display_id: int = 1
    timestamp: float = field(default_factory=time.time)
    active_app: str = ""
    active_bundle_id: str = ""
    window_bounds: WindowBounds | None = None
    sha256: str = ""

    def __post_init__(self) -> None:
        if not self.sha256:
            self.sha256 = hashlib.sha256(self.image_bytes).hexdigest()

    @property
    def display(self) -> DisplayInfo:
        return DisplayInfo(
            display_id=self.display_id,
            origin_x=self.origin_x,
            origin_y=self.origin_y,
            logical_width=self.logical_width,
            logical_height=self.logical_height,
            scale_factor=self.scale_factor,
        )

    def age_seconds(self, now: float | None = None) -> float:
        ref = time.time() if now is None else now
        return max(0.0, ref - self.timestamp)

    def is_stale(self, max_age_seconds: float = 10.0, now: float | None = None) -> bool:
        return self.age_seconds(now=now) > max_age_seconds

    def to_base64(self) -> str:
        return base64.b64encode(self.image_bytes).decode("ascii")

    def to_summary(self) -> dict[str, Any]:
        return {
            "mime_type": self.mime_type,
            "width": self.width,
            "height": self.height,
            "logical_width": self.logical_width,
            "logical_height": self.logical_height,
            "origin_x": self.origin_x,
            "origin_y": self.origin_y,
            "scale_factor": self.scale_factor,
            "display_id": self.display_id,
            "timestamp": self.timestamp,
            "age_seconds": round(self.age_seconds(), 2),
            "active_app": self.active_app,
            "active_bundle_id": self.active_bundle_id,
            "bytes": len(self.image_bytes),
            "sha256_prefix": self.sha256[:12],
        }


class FrameChangeDetector:
    """Throttles frames and suppresses unchanged observations."""

    def __init__(self, diff_threshold: float = 0.015, min_interval_sec: float = 0.0) -> None:
        self.diff_threshold = diff_threshold
        self.min_interval_sec = min_interval_sec
        self._last_hash: str | None = None
        self._last_sample: bytes | None = None
        self._last_emit_ts: float = 0.0

    @staticmethod
    def _sample_bytes(data: bytes, buckets: int = 256) -> bytes:
        if not data:
            return b""
        step = max(1, len(data) // buckets)
        return data[::step][:buckets]

    def estimate_delta(self, frame: ScreenFrame) -> float:
        if self._last_hash is None:
            return 1.0
        if frame.sha256 == self._last_hash:
            return 0.0
        cur_sample = self._sample_bytes(frame.image_bytes)
        prev_sample = self._last_sample or b""
        if not cur_sample or not prev_sample:
            return 1.0
        n = min(len(cur_sample), len(prev_sample))
        diffs = sum(1 for i in range(n) if cur_sample[i] != prev_sample[i])
        size_penalty = abs(len(cur_sample) - len(prev_sample)) / max(len(cur_sample), len(prev_sample))
        return min(1.0, (diffs / max(1, n)) + size_penalty)

    def should_emit(self, frame: ScreenFrame, force: bool = False) -> bool:
        now = time.monotonic()
        if not force and self.min_interval_sec > 0 and (now - self._last_emit_ts) < self.min_interval_sec:
            return False
        delta = self.estimate_delta(frame)
        if force or delta >= self.diff_threshold:
            self._last_hash = frame.sha256
            self._last_sample = self._sample_bytes(frame.image_bytes)
            self._last_emit_ts = now
            return True
        return False

    def reset(self) -> None:
        self._last_hash = None
        self._last_sample = None
        self._last_emit_ts = 0.0
