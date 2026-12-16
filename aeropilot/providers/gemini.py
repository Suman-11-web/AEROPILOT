"""Google Gemini provider using the official google-genai Python SDK.

Uses `from google import genai` (v1/v1beta) with configurable documented model IDs
(default: `gemini-2.5-flash`; switchable to `gemini-3.5-flash` or any supported ID
without code changes). Falls back cleanly to stdlib REST streaming if `google-genai`
is not installed in the active Python environment.
"""

from __future__ import annotations

import json
import urllib.request
from typing import Iterator

from aeropilot.brain.schemas import ScreenAnalysis
from aeropilot.config import AeroPilotConfig
from aeropilot.providers.base import SYSTEM_PROMPT, PlannerProvider
from aeropilot.vision.capture import ScreenFrame

try:
    from google import genai
    from google.genai import types as genai_types

    HAS_GOOGLE_GENAI = True
except ImportError:
    genai = None  # type: ignore[assignment]
    genai_types = None  # type: ignore[assignment]
    HAS_GOOGLE_GENAI = False


class GeminiProvider(PlannerProvider):
    """Official Google Gemini multimodal provider for AEROPILOT."""

    def __init__(self, config: AeroPilotConfig) -> None:
        self.config = config

    def _build_sdk_client(self):
        api_key = self.config.resolved_api_key()
        if not api_key:
            raise RuntimeError("GEMINI_API_KEY is not configured. Add it in Settings (macOS Keychain) or .env.")
        return genai.Client(api_key=api_key)

    def analyze_screen(self, question: str, frame: ScreenFrame | None) -> ScreenAnalysis:
        """Answer a natural-language question about the current screen using Gemini Vision."""
        prompt = (
            "You are AEROPILOT analyzing a macOS desktop screenshot. "
            "Respond ONLY with valid JSON matching: "
            '{"summary": "...", "visible_apps": ["..."], "active_task_guess": "...", '
            '"confidence": 0.9, "needs_clarification": false, "clarification_question": ""}.\n'
            f"User question: {question}"
        )
        raw_text = ""
        if HAS_GOOGLE_GENAI:
            client = self._build_sdk_client()
            contents: list[object] = [prompt]
            if frame is not None and frame.image_bytes:
                contents.append(
                    genai_types.Part.from_bytes(data=frame.image_bytes, mime_type=frame.mime_type)
                )
            resp = client.models.generate_content(
                model=self.config.resolved_model(),
                contents=contents,
            )
            raw_text = getattr(resp, "text", "") or ""
        else:
            raw_text = "".join(self._rest_stream(prompt, frame))

        cleaned = raw_text.strip()
        if cleaned.startswith("```"):
            cleaned = cleaned.strip("`").replace("json\n", "", 1).strip()
        try:
            data = json.loads(cleaned)
            return ScreenAnalysis(
                summary=str(data.get("summary", raw_text)),
                visible_apps=[str(x) for x in data.get("visible_apps", [])],
                active_task_guess=str(data.get("active_task_guess", "")),
                confidence=float(data.get("confidence", 0.85)),
                needs_clarification=bool(data.get("needs_clarification", False)),
                clarification_question=str(data.get("clarification_question", "")),
            )
        except json.JSONDecodeError:
            return ScreenAnalysis(
                summary=raw_text or "No response returned from Gemini.",
                visible_apps=[frame.active_app] if frame and frame.active_app else [],
                confidence=0.7,
            )

    def stream_plan(
        self,
        goal: str,
        frame: ScreenFrame | None,
        mode: str = "dry_run",
        history: list[dict[str, str]] | None = None,
    ) -> Iterator[str]:
        prompt = f"{SYSTEM_PROMPT}\n\nExecution Mode: {mode}\nUser instruction: {goal}"
        if HAS_GOOGLE_GENAI:
            client = self._build_sdk_client()
            contents: list[object] = [prompt]
            if frame is not None and frame.image_bytes:
                contents.append(
                    genai_types.Part.from_bytes(data=frame.image_bytes, mime_type=frame.mime_type)
                )
            stream = client.models.generate_content_stream(
                model=self.config.resolved_model(),
                contents=contents,
            )
            for chunk in stream:
                text = getattr(chunk, "text", None)
                if text:
                    yield str(text)
            return

        yield from self._rest_stream(prompt, frame)

    def _rest_stream(self, prompt: str, frame: ScreenFrame | None) -> Iterator[str]:
        model = self.config.resolved_model()
        api_key = self.config.resolved_api_key()
        if not api_key:
            raise RuntimeError("GEMINI_API_KEY is not configured.")
        base = self.config.resolved_base_url().rstrip("/")
        url = f"{base}/models/{model}:streamGenerateContent?alt=sse&key={api_key}"

        parts: list[dict[str, object]] = [{"text": prompt}]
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
                    for cand in event.get("candidates", []):
                        for part in cand.get("content", {}).get("parts", []):
                            if "text" in part:
                                yield str(part["text"])
                except json.JSONDecodeError:
                    continue
