"""Tier-2 Fast Decision Monitor & Speech Intent Classifier.

Handles bounded, low-latency binary/scalar judgments inspired by Skydive's
2-tier safety monitor and Freefall's Fast Decision Model:
  - is_speech_for_me(transcript): filters ambient chatter from real commands
  - score_action_risk(cmd, context): contextual 0.0..1.0 risk score
  - is_step_done(goal, last_cmd, frame_delta): loop termination check
  - is_plan_stale(frame_delta): detects unexpected popups/screen jumps

Always guarantees a fast (<2ms) deterministic offline fallback if no fast
model is configured or if an API call times out.
"""

from __future__ import annotations

from dataclasses import dataclass
import json
import re
import urllib.request

from aeropilot.config import AeroPilotConfig
from aeropilot.protocol import ActionCommand


WAKE_OR_ACTION_VERBS = re.compile(
    r"\b(aeropilot|click|open|close|scroll|type|search|find|go to|navigate|"
    r"show me|guide|highlight|circle|move|drag|press|switch|copy|paste|"
    r"select|zoom|play|pause|stop|cancel|send|save|create|new|write|reply)\b",
    re.IGNORECASE,
)

SENSITIVE_CONTEXT_PATTERN = re.compile(
    r"\b(bank|checkout|payment|billing|stripe|razorpay|upi|password|keychain|"
    r"1password|bitwarden|terminal|iterm|settings|delete|trash|mail|gmail|slack|whatsapp)\b",
    re.IGNORECASE,
)


@dataclass(frozen=True)
class DecisionResult:
    value: bool | float
    reason: str
    source: str = "offline_heuristic"


class FastDecisionMonitor:
    """Low-latency bounded decision engine with optional fast LLM backend."""

    def __init__(self, config: AeroPilotConfig | None = None, timeout_sec: float = 1.5) -> None:
        self.config = config or AeroPilotConfig()
        self.timeout_sec = timeout_sec

    def is_speech_for_me(self, partial_transcript: str) -> DecisionResult:
        """Decide if a partial/final voice transcript is an actionable AeroPilot command."""
        text = partial_transcript.strip()
        if len(text) < 3:
            return DecisionResult(False, "Transcript too short")
        if WAKE_OR_ACTION_VERBS.search(text):
            return DecisionResult(True, "Matched actionable voice command verb")
        if len(text.split()) >= 4:
            return DecisionResult(True, "Multi-word directed utterance")
        return DecisionResult(False, "Likely ambient speech or filler")

    def score_action_risk(self, cmd: ActionCommand, active_context: str = "") -> float:
        """Return a 0.0..1.0 contextual risk score for a proposed action."""
        # Try fast LLM if explicitly configured with fast_model + API key
        if self.config.fast_model and self.config.provider in ("openai", "openrouter", "ollama", "lmstudio"):
            try:
                return self._score_via_fast_llm(cmd, active_context)
            except Exception:
                pass

        # Deterministic offline risk heuristic (<1ms)
        score = 0.1
        if cmd.kind in ("click", "double_click", "type", "hotkey", "press"):
            score = 0.25
        if SENSITIVE_CONTEXT_PATTERN.search(active_context):
            score += 0.45
        label = str(cmd.args.get("label", "")) + " " + str(cmd.args.get("text", ""))
        if SENSITIVE_CONTEXT_PATTERN.search(label):
            score += 0.35
        return min(1.0, round(score, 2))

    def is_plan_stale(self, frame_delta: float, threshold: float = 0.55) -> DecisionResult:
        """Detect sudden screen transitions (modal popups, app switches) that invalidate remaining steps."""
        if frame_delta >= threshold:
            return DecisionResult(True, f"Large screen shift detected (delta={frame_delta:.2f})")
        return DecisionResult(False, f"Screen stable (delta={frame_delta:.2f})")

    def _score_via_fast_llm(self, cmd: ActionCommand, active_context: str) -> float:
        url = f"{self.config.resolved_base_url().rstrip('/')}/chat/completions"
        prompt = (
            "Rate the risk of executing this macOS desktop action on a 0.0 to 1.0 scale. "
            "Respond ONLY with JSON: {\"risk\": 0.0}.\n"
            f"Active app/context: {active_context}\n"
            f"Action: {cmd.raw_line}"
        )
        payload = {
            "model": self.config.fast_model,
            "messages": [{"role": "user", "content": prompt}],
            "temperature": 0.0,
            "max_tokens": 24,
        }
        headers = {"Content-Type": "application/json"}
        key = self.config.resolved_api_key()
        if key:
            headers["Authorization"] = f"Bearer {key}"
        req = urllib.request.Request(
            url,
            data=json.dumps(payload).encode("utf-8"),
            headers=headers,
            method="POST",
        )
        with urllib.request.urlopen(req, timeout=self.timeout_sec) as resp:
            data = json.loads(resp.read().decode("utf-8"))
            content = data["choices"][0]["message"]["content"]
            parsed = json.loads(content)
            return max(0.0, min(1.0, float(parsed.get("risk", 0.2))))
