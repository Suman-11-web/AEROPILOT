"""Zero-latency instant desktop commands for AEROPILOT.

Handles common spoken or typed directives (scroll, tab navigation, copy/paste,
undo/redo, zoom, open app, click at pointer, stop) directly without waiting
for an LLM round-trip. Every emitted command still passes through SafetyEngine.
"""

from __future__ import annotations

from dataclasses import dataclass
import re


@dataclass(frozen=True)
class InstantIntent:
    kind: str
    commands: list[str]
    summary: str
    requires_pointer: bool = False


_PATTERNS: list[tuple[re.Pattern[str], str, list[str], str]] = [
    (re.compile(r"^(scroll|page)\s+down(\s+more)?$", re.I), "scroll_down", ["scroll down 6 500 500"], "Scrolled down"),
    (re.compile(r"^(scroll|page)\s+up(\s+more)?$", re.I), "scroll_up", ["scroll up 6 500 500"], "Scrolled up"),
    (re.compile(r"^scroll\s+left$", re.I), "scroll_left", ["scroll left 6 500 500"], "Scrolled left"),
    (re.compile(r"^scroll\s+right$", re.I), "scroll_right", ["scroll right 6 500 500"], "Scrolled right"),
    (re.compile(r"^next\s+tab$", re.I), "next_tab", ["hotkey cmd+shift+]"], "Switched to next tab"),
    (re.compile(r"^(previous|prev|last)\s+tab$", re.I), "prev_tab", ["hotkey cmd+shift+["], "Switched to previous tab"),
    (re.compile(r"^new\s+tab$", re.I), "new_tab", ["hotkey cmd+t"], "Opened new tab"),
    (re.compile(r"^(go\s+)?back$", re.I), "nav_back", ["hotkey cmd+["], "Navigated back"),
    (re.compile(r"^(go\s+)?forward$", re.I), "nav_forward", ["hotkey cmd+]"], "Navigated forward"),
    (re.compile(r"^(reload|refresh)(\s+page)?$", re.I), "reload", ["hotkey cmd+r"], "Reloaded page"),
    (re.compile(r"^copy(\s+that)?$", re.I), "copy", ["hotkey cmd+c"], "Copied selection"),
    (re.compile(r"^paste(\s+that)?$", re.I), "paste", ["hotkey cmd+v"], "Pasted clipboard"),
    (re.compile(r"^undo(\s+that)?$", re.I), "undo", ["hotkey cmd+z"], "Undid last action"),
    (re.compile(r"^redo(\s+that)?$", re.I), "redo", ["hotkey cmd+shift+z"], "Redid last action"),
    (re.compile(r"^select\s+all$", re.I), "select_all", ["hotkey cmd+a"], "Selected all"),
    (re.compile(r"^zoom\s+in$", re.I), "zoom_in", ["hotkey cmd+="], "Zoomed in"),
    (re.compile(r"^zoom\s+out$", re.I), "zoom_out", ["hotkey cmd+-"], "Zoomed out"),
    (re.compile(r"^(find|search\s+page)$", re.I), "find", ["hotkey cmd+f"], "Opened Find"),
    (re.compile(r"^press\s+(enter|return)$", re.I), "return", ["hotkey return"], "Pressed Return"),
    (re.compile(r"^press\s+escape$", re.I), "escape", ["hotkey escape"], "Pressed Escape"),
]

_OPEN_APP_RE = re.compile(r"^(?:open|switch\s+to|focus|launch)\s+([A-Za-z0-9][A-Za-z0-9 ._-]{1,60})$", re.I)
_STOP_RE = re.compile(r"^(stop|halt|cancel|abort|never\s*mind|freeze)$", re.I)
_CLICK_HERE_RE = re.compile(r"^(click|tap)(\s+here)?$", re.I)


def is_stop_utterance(text: str) -> bool:
    """Return True if spoken or typed text is an immediate stop directive."""
    cleaned = re.sub(r"[.!?,]+$", "", text.strip())
    return bool(_STOP_RE.match(cleaned))


def match_instant_command(
    text: str,
    pointer_norm: tuple[int, int] | None = None,
) -> InstantIntent | None:
    """Match a short command into zero-latency DSL lines, or None if planner is needed."""
    cleaned = re.sub(r"[.!?,]+$", "", " ".join(text.strip().split()))
    if not cleaned:
        return None

    if _CLICK_HERE_RE.match(cleaned):
        x, y = pointer_norm if pointer_norm is not None else (500, 500)
        return InstantIntent(
            kind="click_here",
            commands=[f"click {x} {y}"],
            summary=f"Clicked at ({x}, {y})",
            requires_pointer=True,
        )

    for pattern, kind, cmds, summary in _PATTERNS:
        if pattern.match(cleaned):
            resolved = list(cmds)
            if pointer_norm is not None and resolved and resolved[0].startswith("scroll "):
                parts = resolved[0].split()
                if len(parts) == 5:
                    resolved[0] = f"scroll {parts[1]} {parts[2]} {pointer_norm[0]} {pointer_norm[1]}"
            return InstantIntent(kind=kind, commands=resolved, summary=summary)

    m = _OPEN_APP_RE.match(cleaned)
    if m:
        app_name = m.group(1).strip()
        return InstantIntent(
            kind="open_app",
            commands=[f'focus_app "{app_name}"'],
            summary=f"Focused {app_name}",
        )

    return None
