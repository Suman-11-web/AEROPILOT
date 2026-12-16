"""Screen stream frame manager with change detection and metadata tracking.

Avoids flooding the VLM with identical frames by computing fast byte-level
and sampled-histogram deltas before forwarding frames to the planner.
"""

from __future__ import annotations

from dataclasses import dataclass, field
import base64
import hashlib
import time


@dataclass
class ScreenFrame:
    """A timestamped screenshot frame captured from ScreenCaptureKit or CLI."""

    image_bytes: bytes
    mime_type: str = "image/jpeg"
    width: int = 1280
    height: int = 800
    logical_width: float = 1440.0
    logical_height: float = 900.0
    scale_factor: float = 2.0
    timestamp: float = field(default_factory=time.time)
    active_app: str = ""
    active_bundle_id: str = ""
    sha256: str = ""

    def __post_init__(self) -> None:
        if not self.sha256:
            self.sha256 = hashlib.sha256(self.image_bytes).hexdigest()

    def to_base64(self) -> str:
        return base64.b64encode(self.image_bytes).decode("ascii")

    def to_summary(self) -> dict[str, object]:
        return {
            "mime_type": self.mime_type,
            "width": self.width,
            "height": self.height,
            "logical_width": self.logical_width,
            "logical_height": self.logical_height,
            "scale_factor": self.scale_factor,
            "timestamp": self.timestamp,
            "active_app": self.active_app,
            "active_bundle_id": self.active_bundle_id,
            "bytes": len(self.image_bytes),
            "sha256_prefix": self.sha256[:12],
        }


class FrameChangeDetector:
    """Filters out unchanged frames to minimize latency and token spend."""

    def __init__(self, diff_threshold: float = 0.015) -> None:
        self.diff_threshold = diff_threshold
        self._last_hash: str | None = None
        self._last_sample: bytes | None = None

    @staticmethod
    def _sample_bytes(data: bytes, buckets: int = 256) -> bytes:
        if not data:
            return b""
        step = max(1, len(data) // buckets)
        return data[::step][:buckets]

    def estimate_delta(self, frame: ScreenFrame) -> float:
        """Return a normalized 0.0..1.0 change ratio relative to the previous frame."""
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
        delta = self.estimate_delta(frame)
        if force or delta >= self.diff_threshold:
            self._last_hash = frame.sha256
            self._last_sample = self._sample_bytes(frame.image_bytes)
            return True
        return False

    def reset(self) -> None:
        self._last_hash = None
        self._last_sample = None
