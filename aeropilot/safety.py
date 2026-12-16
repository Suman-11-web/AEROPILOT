"""2-Tier Safety Gate enforced locally in code.

Tier 1 (Deterministic hard rules — <1 ms):
  - Hard-blocks dangerous shell/system destructive text (rm -rf, sudo, mkfs, curl|sh, etc.).
  - Requires explicit user confirmation for destructive hotkeys (cmd+q, cmd+backspace, etc.)
    and high-impact action labels (send, delete, pay, buy, transfer, submit, publish).

Tier 2 (Fast Decision Model hook with automatic offline fallback):
  - Evaluates contextual risk score (0.0 - 1.0) on state-changing clicks/typing.
  - Escalates to user confirmation when risk_score >= threshold.
"""

from __future__ import annotations

from dataclasses import dataclass
from enum import Enum
import re
from typing import Callable

from aeropilot.protocol import ActionCommand


class SafetyDecision(str, Enum):
    ALLOW = "allow"
    CONFIRM = "confirm"
    BLOCK = "block"


@dataclass(frozen=True)
class SafetyVerdict:
    decision: SafetyDecision
    reason: str
    risk_score: float = 0.0
    tier: str = "tier1_deterministic"

    def to_dict(self) -> dict[str, object]:
        return {
            "decision": self.decision.value,
            "reason": self.reason,
            "risk_score": self.risk_score,
            "tier": self.tier,
        }


# Hard-blocked text patterns (never allowed to be typed automatically)
HARD_BLOCK_PATTERNS: list[tuple[re.Pattern[str], str]] = [
    (re.compile(r"\brm\s+-[a-zA-Z]*[rf][a-zA-Z]*\b", re.IGNORECASE), "Destructive rm -rf command blocked"),
    (re.compile(r"\bsudo\b", re.IGNORECASE), "Privileged sudo execution blocked"),
    (re.compile(r"\bmkfs(\.\w+)?\b", re.IGNORECASE), "Filesystem format command blocked"),
    (re.compile(r"\bdd\s+if=", re.IGNORECASE), "Raw disk write (dd) blocked"),
    (re.compile(r"\b(curl|wget)\b[^|]*\|\s*(ba)?sh\b", re.IGNORECASE), "Remote pipe-to-shell blocked"),
    (re.compile(r"\bchmod\s+(-R\s+)?777\b", re.IGNORECASE), "Insecure chmod 777 blocked"),
    (re.compile(r":\(\)\s*\{\s*:\|:\s*&\s*\}\s*;", re.IGNORECASE), "Fork bomb blocked"),
    (re.compile(r"\b(shutdown|reboot|halt)\b", re.IGNORECASE), "System power command blocked"),
]

# Hotkeys that always require user confirmation
CONFIRM_HOTKEYS: set[frozenset[str]] = {
    frozenset({"cmd", "q"}),
    frozenset({"command", "q"}),
    frozenset({"cmd", "backspace"}),
    frozenset({"command", "backspace"}),
    frozenset({"cmd", "shift", "backspace"}),
    frozenset({"cmd", "shift", "delete"}),
    frozenset({"cmd", "return"}),  # Often triggers "Send" in Mail / Messages / Slack
    frozenset({"command", "return"}),
}

# Action labels or context keywords that trigger confirmation
HIGH_IMPACT_KEYWORDS: re.Pattern[str] = re.compile(
    r"\b(send|delete|remove|trash|erase|pay|purchase|buy|checkout|transfer|"
    r"wire|submit|publish|post|confirm order|place order|format|reset|"
    r"revoke|uninstall|drop table)\b",
    re.IGNORECASE,
)

SAFE_READONLY_KINDS = {"annotate", "say", "wait", "done", "move", "scroll"}


RiskScorer = Callable[[ActionCommand, str], float]


class SafetyGate:
    """Evaluates every parsed ActionCommand before it reaches the OS executor."""

    def __init__(
        self,
        confirmations_enabled: bool = True,
        risk_threshold: float = 0.65,
        fast_risk_scorer: RiskScorer | None = None,
    ) -> None:
        self.confirmations_enabled = confirmations_enabled
        self.risk_threshold = risk_threshold
        self._fast_risk_scorer = fast_risk_scorer

    def evaluate(self, cmd: ActionCommand, active_context: str = "") -> SafetyVerdict:
        # 1. Read-only / visual overlay commands are always safe
        if cmd.kind in SAFE_READONLY_KINDS:
            return SafetyVerdict(
                decision=SafetyDecision.ALLOW,
                reason=f"Non-destructive {cmd.kind} command",
                risk_score=0.0,
            )

        # 2. Tier-1 hard blocks on typed text
        if cmd.kind == "type":
            text = str(cmd.args.get("text", ""))
            for pattern, message in HARD_BLOCK_PATTERNS:
                if pattern.search(text):
                    return SafetyVerdict(
                        decision=SafetyDecision.BLOCK,
                        reason=message,
                        risk_score=1.0,
                        tier="tier1_hard_block",
                    )

        # 3. Tier-1 confirmation on dangerous hotkeys
        if cmd.kind == "hotkey":
            keys = frozenset(str(k).lower() for k in cmd.args.get("keys", []))
            if keys in CONFIRM_HOTKEYS:
                return SafetyVerdict(
                    decision=SafetyDecision.CONFIRM,
                    reason=f"High-impact hotkey ({cmd.args.get('combo', '')}) requires confirmation",
                    risk_score=0.85,
                    tier="tier1_hotkey_gate",
                )

        # 4. Tier-1 confirmation on high-impact labels/context
        inspect_text = " ".join(
            [
                str(cmd.args.get("label", "")),
                str(cmd.args.get("text", "")),
                active_context,
            ]
        )
        match = HIGH_IMPACT_KEYWORDS.search(inspect_text)
        if match and self.confirmations_enabled:
            return SafetyVerdict(
                decision=SafetyDecision.CONFIRM,
                reason=f"Detected high-impact intent '{match.group(0)}' — confirmation required",
                risk_score=0.8,
                tier="tier1_keyword_gate",
            )

        # 5. Tier-2 fast decision model (if attached) with offline fallback
        if self._fast_risk_scorer is not None:
            try:
                score = float(self._fast_risk_scorer(cmd, active_context))
                if score >= self.risk_threshold and self.confirmations_enabled:
                    return SafetyVerdict(
                        decision=SafetyDecision.CONFIRM,
                        reason=f"Fast decision monitor flagged risk score {score:.2f}",
                        risk_score=score,
                        tier="tier2_decision_model",
                    )
                return SafetyVerdict(
                    decision=SafetyDecision.ALLOW,
                    reason="Approved by fast decision monitor",
                    risk_score=score,
                    tier="tier2_decision_model",
                )
            except Exception:
                # Automatic offline fallback if fast model times out or errors
                pass

        return SafetyVerdict(
            decision=SafetyDecision.ALLOW,
            reason="Passed deterministic safety checks",
            risk_score=0.1,
            tier="tier1_deterministic",
        )
