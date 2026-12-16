"""Streaming action DSL parser & Retina display coordinate mapper.

Inspired by OpenAI Skydive's low-latency action streaming and Freefall's
LineParser: the planner emits one command per line, and AeroPilot parses,
validates, and dispatches each completed line immediately while the LLM is
still streaming subsequent lines.
"""

from __future__ import annotations

from dataclasses import dataclass, field
import shlex
from typing import Any


@dataclass(frozen=True)
class DisplayGeometry:
    """Maps between model image coordinates, normalized 0..1000 coords, and macOS points."""

    logical_width: float = 1440.0
    logical_height: float = 900.0
    image_width: int = 1280
    image_height: int = 800
    scale_factor: float = 2.0  # Retina 2x default
    origin_x: float = 0.0
    origin_y: float = 0.0
    normalized_coords: bool = True  # True => model emits 0..1000 grid

    def to_screen_point(self, x: float, y: float) -> tuple[float, float]:
        """Convert model coordinates to macOS global logical screen points."""
        if self.normalized_coords:
            nx = max(0.0, min(1000.0, x)) / 1000.0
            ny = max(0.0, min(1000.0, y)) / 1000.0
            return (
                round(self.origin_x + nx * self.logical_width, 2),
                round(self.origin_y + ny * self.logical_height, 2),
            )
        # Image pixel space -> logical screen points
        sx = self.logical_width / max(1, self.image_width)
        sy = self.logical_height / max(1, self.image_height)
        return (
            round(self.origin_x + x * sx, 2),
            round(self.origin_y + y * sy, 2),
        )


@dataclass
class ActionCommand:
    """A single parsed computer-use or overlay annotation command."""

    kind: str
    args: dict[str, Any] = field(default_factory=dict)
    raw_line: str = ""

    def to_dict(self) -> dict[str, Any]:
        return {"kind": self.kind, "args": dict(self.args), "raw_line": self.raw_line}


VALID_SCROLL_DIRS = {"up", "down", "left", "right"}
VALID_ANNOTATE_SHAPES = {"circle", "arrow", "box", "text", "clear", "sketch", "highlight"}
VALID_WINDOW_OPS = {"minimize", "maximize", "restore", "close"}
VALID_WINDOW_POSITIONS = {
    "top_left", "top_right", "bottom_left", "bottom_right",
    "left", "right", "top", "bottom", "maximize", "center",
}
VALID_SYSINFO_METRICS = {"battery", "time", "date", "running_apps", "wifi", "bluetooth", "volume", "brightness"}
VALID_SYSCTRL_TARGETS = {"wifi", "bluetooth", "volume", "brightness"}
VALID_WORKSPACE_PRESETS = {"coding", "focus", "split", "browser"}
VALID_CLIPBOARD_OPS = {"fix_grammar", "summarize", "read"}
VALID_FINDER_OPS = {"convert_png", "zip", "reveal"}
VALID_ROUTINE_OPS = {"start", "stop", "run", "list"}


def parse_command_line(line: str) -> ActionCommand | None:
    """Parse a single DSL line into an ActionCommand, or None if comment/blank/non-command."""
    cleaned = line.strip()
    if not cleaned or cleaned.startswith("#") or cleaned.startswith("//") or cleaned.startswith("```"):
        return None

    # Strip optional markdown bullet prefixes like "- click 500 300"
    if cleaned.startswith("- "):
        cleaned = cleaned[2:].strip()

    try:
        tokens = shlex.split(cleaned)
    except ValueError:
        # Fallback if model emitted an unclosed quote
        tokens = cleaned.split()

    if not tokens:
        return None

    verb = tokens[0].lower()

    if verb == "focus_app":
        if len(tokens) < 2:
            return None
        app_name = tokens[1] if len(tokens) == 2 else " ".join(tokens[1:])
        return ActionCommand(kind="focus_app", args={"app": app_name}, raw_line=cleaned)

    if verb == "quit_self":
        return ActionCommand(kind="quit_self", args={}, raw_line=cleaned)

    if verb == "quit_app":
        if len(tokens) < 2:
            return None
        force = len(tokens) >= 3 and tokens[-1].lower() == "force"
        name_tokens = tokens[1:-1] if force else tokens[1:]
        app_name = name_tokens[0] if len(name_tokens) == 1 else " ".join(name_tokens)
        return ActionCommand(kind="quit_app", args={"app": app_name, "force": force}, raw_line=cleaned)

    if verb == "sysinfo":
        if len(tokens) < 2:
            return None
        metric = tokens[1].lower()
        if metric not in VALID_SYSINFO_METRICS:
            return None
        return ActionCommand(kind="sysinfo", args={"metric": metric}, raw_line=cleaned)

    if verb == "sysctrl":
        if len(tokens) < 3:
            return None
        target = tokens[1].lower()
        value = tokens[2].lower()
        if target not in VALID_SYSCTRL_TARGETS:
            return None
        return ActionCommand(kind="sysctrl", args={"target": target, "value": value}, raw_line=cleaned)

    if verb == "run_terminal":
        if len(tokens) < 2:
            return None
        shell_cmd = tokens[1] if len(tokens) == 2 else " ".join(tokens[1:])
        return ActionCommand(kind="run_terminal", args={"command": shell_cmd}, raw_line=cleaned)

    if verb == "click_element":
        if len(tokens) < 2:
            return None
        label = tokens[1] if len(tokens) == 2 else " ".join(tokens[1:])
        return ActionCommand(kind="click_element", args={"label": label}, raw_line=cleaned)

    if verb == "search_in_app":
        if len(tokens) < 2:
            return None
        query = tokens[1] if len(tokens) == 2 else " ".join(tokens[1:])
        return ActionCommand(kind="search_in_app", args={"query": query}, raw_line=cleaned)

    if verb == "fill_field":
        if len(tokens) < 3:
            return None
        field_name = tokens[1]
        value = tokens[2] if len(tokens) == 3 else " ".join(tokens[2:])
        return ActionCommand(kind="fill_field", args={"field": field_name, "value": value}, raw_line=cleaned)

    if verb == "workspace":
        if len(tokens) < 2:
            return None
        preset = tokens[1].lower()
        if preset not in VALID_WORKSPACE_PRESETS:
            return None
        return ActionCommand(kind="workspace", args={"preset": preset}, raw_line=cleaned)

    if verb == "clipboard":
        if len(tokens) < 2:
            return None
        op = tokens[1].lower()
        if op not in VALID_CLIPBOARD_OPS:
            return None
        return ActionCommand(kind="clipboard", args={"op": op}, raw_line=cleaned)

    if verb == "finder_action":
        if len(tokens) < 2:
            return None
        op = tokens[1].lower()
        if op not in VALID_FINDER_OPS:
            return None
        return ActionCommand(kind="finder_action", args={"op": op}, raw_line=cleaned)

    if verb == "routine":
        if len(tokens) < 2:
            return None
        op = tokens[1].lower()
        if op not in VALID_ROUTINE_OPS:
            return None
        name = " ".join(tokens[2:]).strip() if len(tokens) > 2 else ""
        return ActionCommand(kind="routine", args={"op": op, "name": name}, raw_line=cleaned)

    if verb == "screen_qa":
        if len(tokens) < 2:
            return None
        question = tokens[1] if len(tokens) == 2 else " ".join(tokens[1:])
        return ActionCommand(kind="screen_qa", args={"question": question}, raw_line=cleaned)

    if verb == "open_url":
        if len(tokens) < 2:
            return None
        url = tokens[1]
        app_name = " ".join(tokens[2:]) if len(tokens) > 2 else ""
        return ActionCommand(kind="open_url", args={"url": url, "app": app_name}, raw_line=cleaned)

    if verb == "open_path":
        if len(tokens) < 2:
            return None
        path_str = tokens[1] if len(tokens) == 2 else " ".join(tokens[1:])
        return ActionCommand(kind="open_path", args={"path": path_str}, raw_line=cleaned)

    if verb == "cursor":
        if len(tokens) < 2:
            return None
        state = tokens[1].lower()
        if state not in ("on", "off"):
            return None
        return ActionCommand(kind="cursor", args={"enabled": state == "on"}, raw_line=cleaned)

    if verb == "screenshot":
        return ActionCommand(kind="screenshot", args={}, raw_line=cleaned)

    if verb == "screen_record":
        if len(tokens) < 2:
            return None
        op = tokens[1].lower()
        if op not in ("start", "stop"):
            return None
        return ActionCommand(kind="screen_record", args={"op": op}, raw_line=cleaned)

    if verb == "window_arrange":
        if len(tokens) < 2:
            return None
        pos = tokens[1].lower()
        if pos not in VALID_WINDOW_POSITIONS:
            return None
        app_name = " ".join(tokens[2:]).strip() if len(tokens) > 2 else ""
        return ActionCommand(kind="window_arrange", args={"position": pos, "app": app_name}, raw_line=cleaned)

    if verb == "window_restore":
        app_name = " ".join(tokens[1:]).strip() if len(tokens) > 1 else ""
        return ActionCommand(kind="window_restore", args={"app": app_name}, raw_line=cleaned)

    if verb == "window":
        if len(tokens) < 2:
            return None
        op = tokens[1].lower()
        if op not in VALID_WINDOW_OPS:
            return None
        app_name = " ".join(tokens[2:]).strip() if len(tokens) > 2 else ""
        return ActionCommand(kind="window", args={"op": op, "app": app_name}, raw_line=cleaned)

    if verb in ("click", "double_click", "right_click", "move"):
        if len(tokens) < 3:
            return None
        try:
            x, y = float(tokens[1]), float(tokens[2])
        except ValueError:
            return None
        label = " ".join(tokens[3:]) if len(tokens) > 3 else ""
        return ActionCommand(kind=verb, args={"x": x, "y": y, "label": label}, raw_line=cleaned)

    if verb == "drag":
        if len(tokens) < 5:
            return None
        try:
            x1, y1, x2, y2 = float(tokens[1]), float(tokens[2]), float(tokens[3]), float(tokens[4])
        except ValueError:
            return None
        return ActionCommand(
            kind="drag",
            args={"x1": x1, "y1": y1, "x2": x2, "y2": y2},
            raw_line=cleaned,
        )

    if verb == "type":
        if len(tokens) < 2:
            return None
        text = tokens[1] if len(tokens) == 2 else " ".join(tokens[1:])
        return ActionCommand(kind="type", args={"text": text}, raw_line=cleaned)

    if verb == "press":
        if len(tokens) < 2:
            return None
        return ActionCommand(kind="press", args={"key": tokens[1].lower()}, raw_line=cleaned)

    if verb == "hotkey":
        if len(tokens) < 2:
            return None
        combo = "+".join(t.lower() for t in tokens[1:]) if len(tokens) > 2 else tokens[1].lower()
        keys = [k.strip() for k in combo.split("+") if k.strip()]
        return ActionCommand(kind="hotkey", args={"keys": keys, "combo": "+".join(keys)}, raw_line=cleaned)

    if verb == "scroll":
        if len(tokens) < 2:
            return None
        direction = tokens[1].lower()
        if direction not in VALID_SCROLL_DIRS:
            return None
        amount = 3
        if len(tokens) >= 3:
            try:
                amount = int(float(tokens[2]))
            except ValueError:
                amount = 3
        args: dict[str, Any] = {"direction": direction, "amount": amount}
        if len(tokens) >= 5:
            try:
                args["x"] = float(tokens[3])
                args["y"] = float(tokens[4])
            except ValueError:
                pass
        return ActionCommand(kind="scroll", args=args, raw_line=cleaned)

    if verb == "annotate":
        if len(tokens) < 2:
            return None
        shape = tokens[1].lower()
        if shape not in VALID_ANNOTATE_SHAPES:
            return None
        if shape == "clear":
            return ActionCommand(kind="annotate", args={"shape": "clear"}, raw_line=cleaned)
        if shape == "circle" and len(tokens) >= 5:
            try:
                x, y, r = float(tokens[2]), float(tokens[3]), float(tokens[4])
            except ValueError:
                return None
            label = " ".join(tokens[5:]) if len(tokens) > 5 else ""
            return ActionCommand(
                kind="annotate",
                args={"shape": "circle", "x": x, "y": y, "radius": r, "label": label},
                raw_line=cleaned,
            )
        if shape == "sketch" and len(tokens) >= 3:
            subject = " ".join(tokens[2:])
            return ActionCommand(
                kind="annotate",
                args={"shape": "sketch", "subject": subject, "label": subject},
                raw_line=cleaned,
            )
        if shape in ("arrow", "box", "highlight") and len(tokens) >= 6:
            try:
                x1, y1, x2, y2 = float(tokens[2]), float(tokens[3]), float(tokens[4]), float(tokens[5])
            except ValueError:
                return None
            label = " ".join(tokens[6:]) if len(tokens) > 6 else ""
            return ActionCommand(
                kind="annotate",
                args={"shape": shape, "x1": x1, "y1": y1, "x2": x2, "y2": y2, "label": label},
                raw_line=cleaned,
            )
        if shape == "text" and len(tokens) >= 5:
            try:
                x, y = float(tokens[2]), float(tokens[3])
            except ValueError:
                return None
            label = " ".join(tokens[4:])
            return ActionCommand(
                kind="annotate",
                args={"shape": "text", "x": x, "y": y, "label": label},
                raw_line=cleaned,
            )
        return None

    if verb == "say":
        if len(tokens) < 2:
            return None
        message = tokens[1] if len(tokens) == 2 else " ".join(tokens[1:])
        return ActionCommand(kind="say", args={"message": message}, raw_line=cleaned)

    if verb == "wait":
        ms = 500
        if len(tokens) >= 2:
            try:
                ms = max(0, int(float(tokens[1])))
            except ValueError:
                ms = 500
        return ActionCommand(kind="wait", args={"ms": ms}, raw_line=cleaned)

    if verb == "done":
        summary = tokens[1] if len(tokens) == 2 else " ".join(tokens[1:])
        return ActionCommand(kind="done", args={"summary": summary}, raw_line=cleaned)

    return None


class LineParser:
    """Incremental chunk-to-command streaming parser.

    Feed arbitrary token chunks from an LLM stream via `feed(chunk)`. Every
    completed newline emits parsed ActionCommands immediately—zero buffering
    until the full response finishes.
    """

    def __init__(self) -> None:
        self._buffer = ""

    def feed(self, chunk: str) -> list[ActionCommand]:
        """Ingest a streamed text chunk and return any completed ActionCommands."""
        if not chunk:
            return []
        self._buffer += chunk
        commands: list[ActionCommand] = []
        while "\n" in self._buffer:
            line, self._buffer = self._buffer.split("\n", 1)
            cmd = parse_command_line(line)
            if cmd is not None:
                commands.append(cmd)
        return commands

    def flush(self) -> list[ActionCommand]:
        """Parse any trailing buffered text when the stream terminates."""
        if not self._buffer.strip():
            self._buffer = ""
            return []
        cmd = parse_command_line(self._buffer)
        self._buffer = ""
        return [cmd] if cmd is not None else []
