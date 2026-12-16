"""Structured JSON logging with automatic secret and credential redaction."""

from __future__ import annotations

import json
import logging
import re
import time
from typing import Any


SECRET_PATTERNS: list[tuple[re.Pattern[str], str]] = [
    (re.compile(r"(AIza[0-9A-Za-z\-_]{20,})"), "[REDACTED_GEMINI_KEY]"),
    (re.compile(r"(sk-[A-Za-z0-9\-_]{20,})"), "[REDACTED_API_KEY]"),
    (re.compile(r"(Bearer\s+)[A-Za-z0-9\-._~+/]+=*", re.IGNORECASE), r"\1[REDACTED_TOKEN]"),
    (
        re.compile(r'((?:api[_-]?key|password|passwd|secret|token|authorization)["\']?\s*[:=]\s*["\']?)([^"\'\s,}]+)', re.IGNORECASE),
        r"\1[REDACTED]",
    ),
]


def redact_secrets(text: str) -> str:
    """Scrub API keys, bearer tokens, and password values from strings before logging or persistence."""
    cleaned = text
    for pattern, replacement in SECRET_PATTERNS:
        cleaned = pattern.sub(replacement, cleaned)
    return cleaned


def redact_mapping(data: dict[str, Any]) -> dict[str, Any]:
    """Recursively redact sensitive keys and secret patterns in dictionaries."""
    sensitive_keys = {"api_key", "password", "passwd", "secret", "token", "authorization", "credential"}
    out: dict[str, Any] = {}
    for k, v in data.items():
        if k.lower() in sensitive_keys:
            out[k] = "[REDACTED]"
        elif isinstance(v, str):
            out[k] = redact_secrets(v)
        elif isinstance(v, dict):
            out[k] = redact_mapping(v)
        elif isinstance(v, list):
            out[k] = [
                redact_mapping(i) if isinstance(i, dict) else (redact_secrets(i) if isinstance(i, str) else i)
                for i in v
            ]
        else:
            out[k] = v
    return out


class RedactingJsonFormatter(logging.Formatter):
    """Emits structured single-line JSON logs with automatic secret scrubbing."""

    def format(self, record: logging.LogRecord) -> str:
        payload: dict[str, Any] = {
            "ts": round(time.time(), 3),
            "level": record.levelname,
            "logger": record.name,
            "msg": redact_secrets(record.getMessage()),
        }
        if record.exc_info:
            payload["exc"] = redact_secrets(self.formatException(record.exc_info))
        return json.dumps(payload, ensure_ascii=False)


def configure_logging(level: str = "INFO") -> logging.Logger:
    logger = logging.getLogger("aeropilot")
    logger.setLevel(getattr(logging, level.upper(), logging.INFO))
    if not logger.handlers:
        handler = logging.StreamHandler()
        handler.setFormatter(RedactingJsonFormatter())
        logger.addHandler(handler)
    logger.propagate = False
    return logger
