"""Google Gemini provider using the official google-genai Python SDK.

Features:
  - Uses `from google import genai` with configurable model IDs (default: `gemini-2.5-flash`)
  - Automatic exponential-backoff retry + multi-model fallback chain (`gemini-2.5-flash` ->
    `gemini-2.5-flash-lite` -> `gemini-2.0-flash`) to eliminate transient 503/429 errors
  - Live multimodal vision (JPEG screenshot + macOS Accessibility element table)
  - Clean stdlib REST SSE fallback if `google-genai` is unavailable
"""

from __future__ import annotations

import json
import time
import urllib.error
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


FALLBACK_MODELS: tuple[str, ...] = (
    "gemini-2.5-flash",
    "gemini-2.5-flash-lite",
    "gemini-2.0-flash",
)

TRANSIENT_MARKERS: tuple[str, ...] = (
    "503",
    "429",
    "500",
    "502",
    "504",
    "unavailable",
    "overloaded",
    "resource_exhausted",
    "temporarily",
    "deadline",
    "timeout",
    "timed out",
    "connection reset",
)


def _is_transient_error(exc: Exception) -> bool:
    msg = str(exc).lower()
    if isinstance(exc, urllib.error.HTTPError) and exc.code in (429, 500, 502, 503, 504):
        return True
    return any(marker in msg for marker in TRANSIENT_MARKERS)


class GeminiProvider(PlannerProvider):
    """Official Google Gemini multimodal provider for AEROPILOT with 503 retry & model fallback."""

    def __init__(self, config: AeroPilotConfig) -> None:
        self.config = config

    def _candidate_models(self) -> list[str]:
        primary = self.config.resolved_model()
        chain: list[str] = [primary]
        for m in FALLBACK_MODELS:
            if m not in chain:
                chain.append(m)
        return chain

    def _build_sdk_client(self):
        api_key = self.config.resolved_api_key()
        if not api_key:
            raise RuntimeError("GEMINI_API_KEY is not configured. Add it in Settings or .env (server-side).")
        return genai.Client(api_key=api_key)

    def _generate_with_retry(self, prompt: str, frame: ScreenFrame | None) -> str:
        """Call Gemini generate_content with automatic 503/429 retry + fallback model chain."""
        last_err: Exception | None = None
        for model in self._candidate_models():
            for attempt in range(2):
                try:
                    if HAS_GOOGLE_GENAI:
                        client = self._build_sdk_client()
                        contents: list[object] = [prompt]
                        if frame is not None and frame.image_bytes:
                            contents.append(
                                genai_types.Part.from_bytes(data=frame.image_bytes, mime_type=frame.mime_type)
                            )
                        resp = client.models.generate_content(model=model, contents=contents)
                        text = getattr(resp, "text", "") or ""
                        if text.strip():
                            return text
                    else:
                        text = "".join(self._rest_stream(prompt, frame, model=model))
                        if text.strip():
                            return text
                except Exception as exc:
                    last_err = exc
                    if not _is_transient_error(exc):
                        break
                    time.sleep(0.55 * (attempt + 1))
        if last_err is not None:
            raise last_err
        return ""

    def analyze_screen(self, question: str, frame: ScreenFrame | None) -> ScreenAnalysis:
        """Answer a natural-language question about the current screen using Gemini Vision."""
        prompt = (
            "You are AEROPILOT analyzing a macOS desktop screenshot. "
            "Give a direct, concise, accurate spoken-friendly answer in `summary` (1-3 clear sentences). "
            "Respond ONLY with valid JSON matching: "
            '{"summary": "...", "visible_apps": ["..."], "active_task_guess": "...", '
            '"confidence": 0.9, "needs_clarification": false, "clarification_question": ""}.\n'
            f"User question: {question}"
        )
        raw_text = self._generate_with_retry(prompt, frame)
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

    def transform_text(self, instruction: str, text: str) -> str:
        """Transform clipboard text (fix grammar, summarize, etc.) with 503 retry + fallback."""
        prompt = (
            f"{instruction}\n"
            "Return ONLY the transformed text with no markdown fences, quotes, or preamble.\n\n"
            f"Input text:\n{text}"
        )
        result = self._generate_with_retry(prompt, frame=None).strip()
        return result or text

    def locate_element(
        self,
        label: str,
        frame: ScreenFrame | None,
        context_hint: str = "",
    ) -> dict[str, object]:
        """Locate a UI button, icon, or Dock item using Gemini Vision structured JSON (0..1000 grid)."""
        prompt = (
            "You are a precision macOS UI element locator. Look at the attached screenshot.\n"
            f"Target to find: {label}\n"
            f"Context: {context_hint or 'Active macOS screen'}\n"
            "Return ONLY valid JSON with normalized 0..1000 coordinates (x=0 left, x=1000 right, y=0 top, y=1000 bottom):\n"
            '{"found": true, "x": 123, "y": 456, "label": "exact visible label"}\n'
            'If the target is NOT visible anywhere in the screenshot, return: {"found": false, "x": 0, "y": 0, "label": ""}'
        )
        raw = self._generate_with_retry(prompt, frame).strip()
        if raw.startswith("```"):
            raw = raw.strip("`").replace("json\n", "", 1).strip()
        try:
            start = raw.find("{")
            end = raw.rfind("}")
            if start != -1 and end != -1:
                raw = raw[start : end + 1]
            data = json.loads(raw)
            return {
                "found": bool(data.get("found", False)),
                "x": float(data.get("x", 0.0)),
                "y": float(data.get("y", 0.0)),
                "label": str(data.get("label", label)),
            }
        except (json.JSONDecodeError, ValueError, TypeError):
            return {"found": False, "x": 0.0, "y": 0.0, "label": label}

    def stream_plan(
        self,
        goal: str,
        frame: ScreenFrame | None,
        mode: str = "dry_run",
        history: list[dict[str, str]] | None = None,
        ax_summary: str = "",
    ) -> Iterator[str]:
        parts = [SYSTEM_PROMPT, f"\nExecution Mode: {mode}"]
        if frame is not None and frame.active_app:
            parts.append(f"Active macOS App: {frame.active_app}")
        if ax_summary.strip():
            parts.append(f"Visible Accessibility UI Elements (normalized 0..1000 coords):\n{ax_summary}")
        if history:
            recent = "\n".join(f"- {h.get('role', 'user')}: {h.get('content', '')}" for h in history[-4:])
            parts.append(f"Recent Conversation Context:\n{recent}")
        parts.append(f"User instruction: {goal}")
        prompt = "\n\n".join(parts)

        last_err: Exception | None = None
        for model in self._candidate_models():
            for attempt in range(2):
                emitted = False
                try:
                    if HAS_GOOGLE_GENAI:
                        client = self._build_sdk_client()
                        contents: list[object] = [prompt]
                        if frame is not None and frame.image_bytes:
                            contents.append(
                                genai_types.Part.from_bytes(data=frame.image_bytes, mime_type=frame.mime_type)
                            )
                        stream = client.models.generate_content_stream(model=model, contents=contents)
                        for chunk in stream:
                            text = getattr(chunk, "text", None)
                            if text:
                                emitted = True
                                yield str(text)
                        if emitted:
                            return
                    else:
                        for chunk in self._rest_stream(prompt, frame, model=model):
                            emitted = True
                            yield chunk
                        if emitted:
                            return
                except Exception as exc:
                    last_err = exc
                    if emitted:
                        # Partial stream already emitted; don't duplicate commands
                        return
                    if not _is_transient_error(exc):
                        break
                    time.sleep(0.55 * (attempt + 1))

        if last_err is not None:
            raise last_err

    def _rest_stream(self, prompt: str, frame: ScreenFrame | None, model: str | None = None) -> Iterator[str]:
        active_model = model or self.config.resolved_model()
        api_key = self.config.resolved_api_key()
        if not api_key:
            raise RuntimeError("GEMINI_API_KEY is not configured.")
        base = self.config.resolved_base_url().rstrip("/")
        url = f"{base}/models/{active_model}:streamGenerateContent?alt=sse&key={api_key}"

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
        with urllib.request.urlopen(req, timeout=45) as resp:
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
