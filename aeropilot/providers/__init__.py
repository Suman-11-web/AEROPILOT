"""Provider package factory and exports."""

from __future__ import annotations

import json
import urllib.request
from typing import Iterator

from aeropilot.config import AeroPilotConfig
from aeropilot.providers.base import SYSTEM_PROMPT, PlannerProvider
from aeropilot.providers.demo import DemoProvider
from aeropilot.providers.gemini import GeminiProvider, HAS_GOOGLE_GENAI
from aeropilot.vision.capture import ScreenFrame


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
            {"type": "text", "text": f"Mode: {mode}\nUser instruction: {goal}"}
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


def create_provider(config: AeroPilotConfig) -> PlannerProvider:
    p = config.provider.lower()
    if p == "demo":
        return DemoProvider()
    if p == "gemini":
        return GeminiProvider(config)
    return OpenAICompatibleProvider(config)


__all__ = [
    "DemoProvider",
    "GeminiProvider",
    "HAS_GOOGLE_GENAI",
    "OpenAICompatibleProvider",
    "PlannerProvider",
    "SYSTEM_PROMPT",
    "create_provider",
]
