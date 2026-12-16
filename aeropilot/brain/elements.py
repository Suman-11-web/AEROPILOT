"""Accessibility element table store for AEROPILOT.

Maintains numbered (#N) interactive UI elements for the bound target app or
frontmost app, strictly strips password/secure fields, supports smallest-box
hit-testing for coordinate clicks, and formats compact element tables for
Gemini planning and SafetyEngine target-name verification.
"""

from __future__ import annotations

from dataclasses import dataclass, field
import time
from typing import Any


SECURE_HINTS = ("secure", "password", "passcode", "pin", "secret")


def is_secure_element(el: dict[str, Any]) -> bool:
    role = str(el.get("role", "")).lower()
    subrole = str(el.get("subrole", "")).lower()
    if "secure" in role or "secure" in subrole:
        return True
    title = str(el.get("title", "")).lower()
    label = str(el.get("label", "")).lower()
    placeholder = str(el.get("placeholder", "")).lower()
    combined = f"{title} {label} {placeholder}"
    return any(h in combined for h in ("password", "passcode"))


def element_display_name(el: dict[str, Any]) -> str:
    for key in ("title", "label", "placeholder", "help", "ancestor", "id"):
        val = str(el.get(key) or "").strip()
        if val:
            return val[:120]
    return ""


def element_describe(el: dict[str, Any]) -> str:
    role = str(el.get("role") or "element").replace("AX", "").lower()
    name = element_display_name(el)
    return f'{role} "{name}"' if name else role


@dataclass
class ElementTable:
    table_id: str
    frame_seq: int
    frame_width: int
    frame_height: int
    app_name: str = ""
    elements: dict[int, dict[str, Any]] = field(default_factory=dict)
    truncated: bool = False
    received_at: float = field(default_factory=time.monotonic)

    def __len__(self) -> int:
        return len(self.elements)

    def get(self, n: int) -> dict[str, Any] | None:
        return self.elements.get(n)

    def hit_test(self, x: int, y: int) -> dict[str, Any] | None:
        """Return the smallest element bounding box containing (x, y), or None."""
        hits: list[tuple[int, int, dict[str, Any]]] = []
        for n, el in self.elements.items():
            ex = int(el.get("x", 0))
            ey = int(el.get("y", 0))
            ew = int(el.get("w", 0))
            eh = int(el.get("h", 0))
            if ew > 0 and eh > 0 and ex <= x < ex + ew and ey <= y < ey + eh:
                hits.append((ew * eh, n, el))
        if not hits:
            return None
        return min(hits, key=lambda item: (item[0], item[1]))[2]

    def format_for_prompt(self, max_items: int = 80) -> list[str]:
        lines: list[str] = []
        for n in sorted(self.elements)[:max_items]:
            el = self.elements[n]
            desc = element_describe(el)
            cx = int(el.get("x", 0)) + int(el.get("w", 0)) // 2
            cy = int(el.get("y", 0)) + int(el.get("h", 0)) // 2
            flags = []
            if el.get("enabled") is False:
                flags.append("disabled")
            if el.get("layer"):
                flags.append(str(el["layer"]))
            if el.get("dialog"):
                flags.append(f'dialog="{str(el["dialog"])[:40]}"')
            suffix = f" [{', '.join(flags)}]" if flags else ""
            lines.append(f"#{n} {desc} @({cx},{cy}){suffix}")
        return lines

    def to_list(self) -> list[dict[str, Any]]:
        return [self.elements[n] for n in sorted(self.elements)]


class ElementStore:
    """Stores the newest accessibility element table per session."""

    def __init__(self) -> None:
        self.latest: ElementTable | None = None

    @property
    def current(self) -> ElementTable | None:
        """Backwards-compatible alias for `latest`."""
        return self.latest

    def receive(self, payload: dict[str, Any]) -> ElementTable:
        """Ingest an ax.elements payload, strictly excluding password/secure fields."""
        table_id = str(payload.get("table", f"t_{int(time.time() * 1000)}"))
        frame_seq = int(payload.get("frame_seq", 0))
        frame_size = payload.get("frame") or [1280, 800]
        fw = int(frame_size[0]) if len(frame_size) >= 2 else 1280
        fh = int(frame_size[1]) if len(frame_size) >= 2 else 800
        app_name = str(payload.get("app", ""))
        truncated = bool(payload.get("truncated", False))

        if payload.get("unchanged") and self.latest is not None:
            self.latest.frame_seq = frame_seq
            self.latest.received_at = time.monotonic()
            return self.latest

        cleaned: dict[int, dict[str, Any]] = {}
        raw_elements = payload.get("elements") or []
        next_n = 1
        for raw in raw_elements[:150]:
            if not isinstance(raw, dict):
                continue
            if is_secure_element(raw):
                continue
            n = int(raw.get("n") or next_n)
            next_n = max(next_n, n) + 1
            item = dict(raw)
            item["n"] = n
            cleaned[n] = item

        self.latest = ElementTable(
            table_id=table_id,
            frame_seq=frame_seq,
            frame_width=fw,
            frame_height=fh,
            app_name=app_name,
            elements=cleaned,
            truncated=truncated,
        )
        return self.latest
