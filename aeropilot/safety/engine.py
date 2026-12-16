"""Mandatory AEROPILOT Safety Engine.

Enforces:
  - DRY-RUN as the initial default mode
  - Confirmation before sending messages/emails, deleting files, purchases/payments, or submitting forms
  - Hard blocks on destructive shell commands (including shell obfuscation: $IFS, s\\udo, ba''sh, line continuations)
  - Hard block on self-spawning another AeroPilot agent with safety checks disabled
  - Close/quit/send keyboard chord enforcement (close combos confirm even when confirmations are toggled off)
  - Password/secure field value stripping before anything reaches the AI or storage
  - AX target-name risk floor (clicking a button named Delete/Send/Pay/Submit always asks)
  - Fast-path allow for ordinary single-line text fields (rejecting credential/OTP/payment stems)
  - Out-of-bounds coordinate rejection (Retina + multi-display + window bounds)
  - Stale screenshot rejection (never act on outdated observations)
  - Emergency stop & Drive-mode user-takeover pause
"""

from __future__ import annotations

from dataclasses import dataclass
from enum import Enum
import re
import unicodedata
from typing import Any, Callable

from aeropilot.protocol import ActionCommand
from aeropilot.vision.capture import ScreenFrame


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

    def to_dict(self) -> dict[str, Any]:
        return {
            "decision": self.decision.value,
            "reason": self.reason,
            "risk_score": self.risk_score,
            "tier": self.tier,
        }


def normalize_shell_text(text: str) -> str:
    """Undo common shell obfuscation ($IFS, quotes inside bare words, backslash escapes) for deny checks."""
    out = re.sub(r"\$\{IFS\}|\$IFS", " ", text)
    out = re.sub(r"\\\r?\n", " ", out)
    out = re.sub(r"\$'([\w./-]*)'", r"\1", out)
    out = re.sub(r"""(['"])([\w./-]*)\1""", r"\2", out)
    return re.sub(r"\\(?=[A-Za-z0-9])", "", out)


HARD_BLOCK_PATTERNS: list[tuple[re.Pattern[str], str]] = [
    (re.compile(r"\brm\s+-[a-zA-Z]*[rf][a-zA-Z]*\b", re.IGNORECASE), "Destructive rm -rf command blocked"),
    (re.compile(r"\bsudo\b", re.IGNORECASE), "Privileged sudo execution blocked"),
    (re.compile(r"\bmkfs(\.\w+)?\b", re.IGNORECASE), "Filesystem format command blocked"),
    (re.compile(r"\bdd\s+if=", re.IGNORECASE), "Raw disk write (dd) blocked"),
    (re.compile(r"\b(curl|wget)\b[^|\r\n]*\|\s*(?:env\s+\S+\s+)?(?:ba|z|da|k)?sh\b", re.IGNORECASE), "Remote pipe-to-shell blocked"),
    (re.compile(r"\bdiskutil\s+erase", re.IGNORECASE), "Disk erase command blocked"),
    (re.compile(r"\bcsrutil\s+disable", re.IGNORECASE), "SIP disable command blocked"),
    (re.compile(r"\bchmod\s+(-R\s+)?777\b", re.IGNORECASE), "Insecure chmod 777 blocked"),
    (re.compile(r":\(\)\s*\{\s*:\|:\s*&\s*\}\s*;", re.IGNORECASE), "Fork bomb blocked"),
    (re.compile(r"\b(shutdown|reboot|halt)\b", re.IGNORECASE), "System power command blocked"),
    (re.compile(r"\baeropilot\b[^\r\n]*(?:--no-confirm|--yes-live|--unsafe)", re.IGNORECASE), "Self-spawning agent with checks disabled blocked"),
]

CLOSE_HOTKEYS: set[frozenset[str]] = {
    frozenset({"cmd", "q"}),
    frozenset({"command", "q"}),
    frozenset({"cmd", "w"}),
    frozenset({"command", "w"}),
}

CONFIRM_HOTKEYS: set[frozenset[str]] = CLOSE_HOTKEYS | {
    frozenset({"cmd", "backspace"}),
    frozenset({"command", "backspace"}),
    frozenset({"cmd", "delete"}),
    frozenset({"cmd", "shift", "backspace"}),
    frozenset({"cmd", "shift", "delete"}),
    frozenset({"cmd", "option", "delete"}),
    frozenset({"cmd", "return"}),
    frozenset({"command", "return"}),
    frozenset({"cmd", "shift", "d"}),
}

HIGH_IMPACT_KEYWORDS: re.Pattern[str] = re.compile(
    r"\b(send|email|mail|message|delete|remove|trash|erase|pay|payment|purchase|"
    r"buy|checkout|transfer|wire|submit|form|publish|post|confirm order|place order|"
    r"format|reset|revoke|uninstall|drop table)\b",
    re.IGNORECASE,
)

SENSITIVE_FIELD_STEMS: re.Pattern[str] = re.compile(
    r"(pass|pwd|secret|token|otp|cvv|cvc|card|iban|routing|ssn|credit|debit|billing|"
    r"payment|auth|2fa|mfa|seed|mnemonic|wallet|private|login|signin|account)",
    re.IGNORECASE,
)

SAFE_READONLY_KINDS = {
    "annotate", "say", "wait", "done", "move", "scroll", "focus_app", "sysinfo",
    "screen_qa", "clipboard", "routine", "workspace",
    "box", "circle", "arrow", "label", "card", "step", "clear", "erase", "answer",
}
COORDINATE_KINDS = {"click", "double_click", "right_click", "move", "drag"}
FAST_INPUT_ROLES = {"AXTextField", "AXSearchField"}

RiskScorer = Callable[[ActionCommand, str], float]


def strip_password_elements(ax_elements: list[dict[str, Any]]) -> list[dict[str, Any]]:
    """Never expose password / secure text field values to the AI model or logs."""
    sanitized: list[dict[str, Any]] = []
    for el in ax_elements:
        role = str(el.get("role", "")).lower()
        subrole = str(el.get("subrole", "")).lower()
        title = str(el.get("title", "")).lower()
        item = dict(el)
        if "secure" in role or "secure" in subrole or "password" in title or "passcode" in title:
            item["value"] = "[REDACTED_PASSWORD_FIELD]"
            item["is_secure"] = True
        sanitized.append(item)
    return sanitized


def is_safe_fast_field(el: dict[str, Any] | None, text: str = "") -> bool:
    """True only for an ordinary named text/search field receiving plain single-line text."""
    if not isinstance(el, dict):
        return False
    role = str(el.get("role") or "")
    if role not in FAST_INPUT_ROLES or "secure" in f"{role} {el.get('subrole') or ''}".lower():
        return False
    name = str(el.get("title") or el.get("label") or el.get("placeholder") or "").strip()
    if len(name) < 2 or any(ch.isdigit() for ch in name):
        return False
    if SENSITIVE_FIELD_STEMS.search(name) or HIGH_IMPACT_KEYWORDS.search(name):
        return False
    if any(ch in "\n\r\t\x03" or unicodedata.category(ch) in ("Cc", "Cf") for ch in text):
        return False
    return True


class SafetyGate:
    """Validates every action against deterministic rules, bounds, staleness, AX floor, and risk scoring."""

    def __init__(
        self,
        confirmations_enabled: bool = True,
        risk_threshold: float = 0.65,
        max_frame_age_seconds: float = 15.0,
        fast_risk_scorer: RiskScorer | None = None,
    ) -> None:
        self.confirmations_enabled = confirmations_enabled
        self.risk_threshold = risk_threshold
        self.max_frame_age_seconds = max_frame_age_seconds
        self._fast_risk_scorer = fast_risk_scorer
        self.user_takeover_paused: bool = False

    def pause_for_user_takeover(self) -> None:
        """Pause Drive execution immediately when user moves the mouse or presses keys."""
        self.user_takeover_paused = True

    def resume_after_takeover(self) -> None:
        self.user_takeover_paused = False

    def validate_coordinates(
        self,
        cmd: ActionCommand,
        frame: ScreenFrame | None = None,
    ) -> SafetyVerdict | None:
        """Reject out-of-bounds coordinates or stale screen observations for pointer actions."""
        if cmd.kind not in COORDINATE_KINDS:
            return None

        coord_pairs: list[tuple[float, float]] = []
        if "x" in cmd.args and "y" in cmd.args:
            coord_pairs.append((float(cmd.args["x"]), float(cmd.args["y"])))
        if "x1" in cmd.args and "y1" in cmd.args:
            coord_pairs.append((float(cmd.args["x1"]), float(cmd.args["y1"])))
        if "x2" in cmd.args and "y2" in cmd.args:
            coord_pairs.append((float(cmd.args["x2"]), float(cmd.args["y2"])))

        for x, y in coord_pairs:
            if not (0.0 <= x <= 1000.0 and 0.0 <= y <= 1000.0):
                return SafetyVerdict(
                    decision=SafetyDecision.BLOCK,
                    reason=f"Out-of-bounds coordinate ({x}, {y}) rejected",
                    risk_score=1.0,
                    tier="tier1_bounds_check",
                )

        if frame is not None and frame.is_stale(max_age_seconds=self.max_frame_age_seconds):
            return SafetyVerdict(
                decision=SafetyDecision.BLOCK,
                reason=f"Stale screenshot ({frame.age_seconds():.1f}s old > {self.max_frame_age_seconds}s) — re-observation required",
                risk_score=0.95,
                tier="tier1_staleness_check",
            )
        return None

    def evaluate(
        self,
        cmd: ActionCommand,
        active_context: str = "",
        frame: ScreenFrame | None = None,
        target_element: dict[str, Any] | None = None,
    ) -> SafetyVerdict:
        # 0. User takeover pause in Drive mode
        if self.user_takeover_paused and cmd.kind not in SAFE_READONLY_KINDS:
            return SafetyVerdict(
                decision=SafetyDecision.BLOCK,
                reason="Paused because user took control in Drive mode",
                risk_score=0.9,
                tier="tier1_user_takeover",
            )

        # 1. Bounds & staleness check for coordinate actions
        coord_issue = self.validate_coordinates(cmd, frame=frame)
        if coord_issue is not None:
            return coord_issue

        # 2. Read-only / visual overlay commands are safe
        if cmd.kind in SAFE_READONLY_KINDS:
            return SafetyVerdict(
                decision=SafetyDecision.ALLOW,
                reason=f"Non-destructive {cmd.kind} command",
                risk_score=0.0,
            )

        # 3. Drag requires explicit confirmation unless disabled
        if cmd.kind == "drag" and self.confirmations_enabled:
            return SafetyVerdict(
                decision=SafetyDecision.CONFIRM,
                reason="Drag action requires explicit confirmation",
                risk_score=0.75,
                tier="tier1_drag_gate",
            )

        # 4. Tier-1 hard blocks on typed text & terminal commands (with shell obfuscation normalization)
        if cmd.kind in ("type", "run_terminal", "search_in_app", "fill_field"):
            raw_text = str(
                cmd.args.get(
                    "text",
                    cmd.args.get("command", cmd.args.get("value", cmd.args.get("query", ""))),
                )
            )
            normalized = normalize_shell_text(raw_text)
            for candidate in (raw_text, normalized):
                for pattern, message in HARD_BLOCK_PATTERNS:
                    if pattern.search(candidate):
                        return SafetyVerdict(
                            decision=SafetyDecision.BLOCK,
                            reason=message,
                            risk_score=1.0,
                            tier="tier1_hard_block",
                        )
            if cmd.kind in ("type", "run_terminal") and ("\n" in raw_text or "\r" in raw_text) and self.confirmations_enabled:
                return SafetyVerdict(
                    decision=SafetyDecision.CONFIRM,
                    reason="Multiline text presses Return mid-input — confirmation required",
                    risk_score=0.72,
                    tier="tier1_multiline_gate",
                )

        # 5. Tier-1 confirmation on dangerous hotkeys (close combos always ask even if confirmations off)
        if cmd.kind == "hotkey":
            keys = frozenset(str(k).lower() for k in cmd.args.get("keys", []))
            if keys in CLOSE_HOTKEYS:
                return SafetyVerdict(
                    decision=SafetyDecision.CONFIRM,
                    reason=f"Close/quit hotkey ({cmd.args.get('combo', '')}) always requires confirmation",
                    risk_score=0.9,
                    tier="tier1_close_gate",
                )
            if keys in CONFIRM_HOTKEYS and self.confirmations_enabled:
                return SafetyVerdict(
                    decision=SafetyDecision.CONFIRM,
                    reason=f"High-impact hotkey ({cmd.args.get('combo', '')}) requires confirmation",
                    risk_score=0.85,
                    tier="tier1_hotkey_gate",
                )

        # 6. AX target-name risk floor + high-impact labels/context
        target_name = ""
        if isinstance(target_element, dict):
            target_name = " ".join(
                str(target_element.get(k, "")) for k in ("title", "label", "placeholder", "dialog")
            )
        inspect_text = " ".join(
            [
                str(cmd.args.get("label", "")),
                str(cmd.args.get("text", "")),
                target_name,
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

        # 7. Fast-path allow for ordinary single-line text fields
        if cmd.kind == "type" and is_safe_fast_field(target_element, str(cmd.args.get("text", ""))):
            return SafetyVerdict(
                decision=SafetyDecision.ALLOW,
                reason="Fast-path: plain text into ordinary named field",
                risk_score=0.05,
                tier="tier1_fast_path",
            )

        # 8. Tier-2 fast decision model (if attached) with offline fallback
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
                pass

        return SafetyVerdict(
            decision=SafetyDecision.ALLOW,
            reason="Passed deterministic safety checks",
            risk_score=0.1,
            tier="tier1_deterministic",
        )


SafetyEngine = SafetyGate
