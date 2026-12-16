"""Health checks and diagnostics for AEROPILOT."""

from __future__ import annotations

import importlib.util
import platform
import shutil
import sys
import time
from typing import Any

from aeropilot import __version__


def collect_health_report(
    provider: str = "gemini",
    model: str = "gemini-2.5-flash",
    mode: str = "dry_run",
    db_ok: bool = True,
) -> dict[str, Any]:
    """Return a structured health and dependency report for /health and CLI diagnostics."""
    optional_pkgs = ("fastapi", "uvicorn", "pydantic", "websockets", "google.genai", "pytest")
    packages = {pkg: (importlib.util.find_spec(pkg.split(".")[0]) is not None) for pkg in optional_pkgs}

    return {
        "status": "ok" if db_ok else "degraded",
        "version": __version__,
        "timestamp": round(time.time(), 3),
        "provider": provider,
        "model": model,
        "mode": mode,
        "database_ok": db_ok,
        "runtime": {
            "os": platform.platform(),
            "machine": platform.machine(),
            "python": sys.version.split()[0],
            "swift": shutil.which("swift") is not None,
        },
        "packages": packages,
    }
