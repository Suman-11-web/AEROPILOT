"""Model-agnostic streaming planner providers for AeroPilot.

Supports:
  - DemoProvider (zero-key, offline, instant dry-run & guide testing)
  - OpenAICompatibleProvider (OpenAI, OpenRouter, Ollama, LM Studio via SSE)
  - AnthropicProvider (Claude Messages SSE streaming)
  - GeminiProvider (Google Gemini streamGenerateContent)

Uses Python stdlib urllib so AeroPilot works out of the box with zero third-party
dependencies required.
"""

from __future__ import annotations

from abc import ABC, abstractmethod
import json
import urllib.request
from typing import Iterator

from aeropilot.config import AeroPilotConfig
from aeropilot.vision import ScreenFrame


SYSTEM_PROMPT = """You are AeroPilot, a real-time macOS computer-use and screen-guidance agent.
Output ONLY one executable action per line using the AeroPilot DSL. No markdown fences or prose.
Coordinates use a normalized 0..1000 grid (0,0 = top-left; 1000,1000 = bottom-right).

Available commands:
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
- say "short status message"
- wait <ms>
- done "summary"

In Guide mode, prefer `annotate` and `say` commands instead of clicking.
"""


class PlannerProvider(ABC):
    """Streams DSL lines from a multimodal planner model."""

    @abstractmethod
    def stream_plan(
        self,
        goal: str,
        frame: ScreenFrame | None,
        mode: str = "dry_run",
        history: list[dict[str, str]] | None = None,
    ) -> Iterator[str]:
        """Yield incremental text chunks containing newline-delimited DSL commands."""


class DemoProvider(PlannerProvider):
    """Zero-key scripted provider for instant offline verification and dry runs."""

    def stream_plan(
        self,
        goal: str,
        frame: ScreenFrame | None,
        mode: str = "dry_run",
        history: list[dict[str, str]] | None = None,
    ) -> Iterator[str]:
        lower = goal.lower()
        if "scroll" in lower:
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
                'say "Testing AeroPilot safety gate"\n',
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


class OpenAICompatibleProvider(PlannerProvider):
    """Streams Vision Chat Completions from OpenAI, OpenRouter, Ollama, or LM Studio."""

    def __init__(self, config: AeroPilotConfig) -> None:
        self.config = config

    def stream_plan(
        self,
        goal: str,
        frame: ScreenFrame | None,
        mode: str = "dry_run",
        history: list[dict[str, str]] | None = None,
    ) -> Iterator[str]:
        url = f"{self.config.resolved_base_url().rstrip('/')}/chat/completions"
        user_content: list[dict[str, object]] = [
            {"type": "text", "text": f"Mode: {mode}\nUser request: {goal}"}
        ]
        if frame is not None and frame.image_bytes:
            data_uri = f"data:{frame.mime_type};base64,{frame.to_base64()}"
            user_content.append({"type": "image_url", "image_url": {"url": data_uri}})

        messages: list[dict[str, object]] = [{"role": "system", "content": SYSTEM_PROMPT}]
        if history:
            messages.extend(history[-6:])
        messages.append({"role": "user", "content": user_content})

        payload = {
            "model": self.config.resolved_model(),
            "messages": messages,
            "stream": True,
            "temperature": 0.1,
        }
        headers = {"Content-Type": "application/json"}
        api_key = self.config.resolved_api_key()
        if api_key:
            headers["Authorization"] = f"Bearer {api_key}"

        req = urllib.request.Request(
            url,
            data=json.dumps(payload).encode("utf-8"),
            headers=headers,
            method="POST",
        )
        with urllib.request.urlopen(req, timeout=60) as resp:
            for raw_line in resp:
                line = raw_line.decode("utf-8", errors="ignore").strip()
                if not line.startswith("data:"):
                    continue
                data = line[5:].strip()
                if data == "[DONE]":
                    break
                try:
                    event = json.loads(data)
                    delta = event["choices"][0]["delta"].get("content", "")
                    if delta:
                        yield delta
                except (KeyError, IndexError, json.JSONDecodeError):
                    continue


class AnthropicProvider(PlannerProvider):
    """Streams Claude Vision Messages via Anthropic SSE."""

    def __init__(self, config: AeroPilotConfig) -> None:
        self.config = config

    def stream_plan(
        self,
        goal: str,
        frame: ScreenFrame | None,
        mode: str = "dry_run",
        history: list[dict[str, str]] | None = None,
    ) -> Iterator[str]:
        url = f"{self.config.resolved_base_url().rstrip('/')}/messages"
        content: list[dict[str, object]] = []
        if frame is not None and frame.image_bytes:
            content.append(
                {
                    "type": "image",
                    "source": {
                        "type": "base64",
                        "media_type": frame.mime_type,
                        "data": frame.to_base64(),
                    },
                }
            )
        content.append({"type": "text", "text": f"Mode: {mode}\nUser request: {goal}"})

        payload = {
            "model": self.config.resolved_model(),
            "max_tokens": 1024,
            "system": SYSTEM_PROMPT,
            "messages": [{"role": "user", "content": content}],
            "stream": True,
        }
        headers = {
            "Content-Type": "application/json",
            "x-api-key": self.config.resolved_api_key(),
            "anthropic-version": "2023-06-01",
        }
        req = urllib.request.Request(
            url,
            data=json.dumps(payload).encode("utf-8"),
            headers=headers,
            method="POST",
        )
        with urllib.request.urlopen(req, timeout=60) as resp:
            for raw_line in resp:
                line = raw_line.decode("utf-8", errors="ignore").strip()
                if not line.startswith("data:"):
                    continue
                try:
                    event = json.loads(line[5:].strip())
                    if event.get("type") == "content_block_delta":
                        delta = event.get("delta", {}).get("text", "")
                        if delta:
                            yield delta
                except json.JSONDecodeError:
                    continue


class GeminiProvider(PlannerProvider):
    """Streams multimodal responses from Google Gemini API."""

    def __init__(self, config: AeroPilotConfig) -> None:
        self.config = config

    def stream_plan(
        self,
        goal: str,
        frame: ScreenFrame | None,
        mode: str = "dry_run",
        history: list[dict[str, str]] | None = None,
    ) -> Iterator[str]:
        model = self.config.resolved_model()
        api_key = self.config.resolved_api_key()
        base = self.config.resolved_base_url().rstrip("/")
        url = f"{base}/models/{model}:streamGenerateContent?alt=sse&key={api_key}"

        parts: list[dict[str, object]] = [
            {"text": f"{SYSTEM_PROMPT}\n\nMode: {mode}\nUser request: {goal}"}
        ]
        if frame is not None and frame.image_bytes:
            parts.append(
                {
                    "inline_data": {
                        "mime_type": frame.mime_type,
                        "data": frame.to_base64(),
                    }
                }
            )
        payload = {"contents": [{"role": "user", "parts": parts}]}
        req = urllib.request.Request(
            url,
            data=json.dumps(payload).encode("utf-8"),
            headers={"Content-Type": "application/json"},
            method="POST",
        )
        with urllib.request.urlopen(req, timeout=60) as resp:
            for raw_line in resp:
                line = raw_line.decode("utf-8", errors="ignore").strip()
                if not line.startswith("data:"):
                    continue
                try:
                    event = json.loads(line[5:].strip())
                    candidates = event.get("candidates", [])
                    for cand in candidates:
                        for part in cand.get("content", {}).get("parts", []):
                            if "text" in part:
                                yield str(part["text"])
                except json.JSONDecodeError:
                    continue


def create_provider(config: AeroPilotConfig) -> PlannerProvider:
    """Factory returning the configured model provider."""
    p = config.provider.lower()
    if p == "demo":
        return DemoProvider()
    if p == "anthropic":
        return AnthropicProvider(config)
    if p == "gemini":
        return GeminiProvider(config)
    return OpenAICompatibleProvider(config)
