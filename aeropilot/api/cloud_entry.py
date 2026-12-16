"""AWS EC2 ASGI entry point for Uvicorn behind Nginx TLS/WSS reverse proxy.

Reads GEMINI_API_KEY, AEROPILOT_GEMINI_MODEL, AEROPILOT_AUTH_TOKEN, and
AEROPILOT_DB_PATH from /etc/aeropilot/aeropilot.env (never bundled in Mac app).
"""

from __future__ import annotations

import os
from pathlib import Path

from aeropilot.api.app import create_fastapi_app
from aeropilot.brain.planner import AgentBrain
from aeropilot.config import AeroPilotConfig
from aeropilot.storage.sqlite_store import SQLiteStore


def build_cloud_app():
    cfg = AeroPilotConfig(
        provider=os.environ.get("AEROPILOT_PROVIDER", "gemini"),
        model=os.environ.get("AEROPILOT_GEMINI_MODEL", "gemini-2.5-flash"),
        api_key=os.environ.get("GEMINI_API_KEY", ""),
        mode=os.environ.get("AEROPILOT_MODE", "dry_run"),
    )
    db_path = Path(os.environ.get("AEROPILOT_DB_PATH", "/var/lib/aeropilot/aeropilot.db"))
    store = SQLiteStore(db_path=db_path)
    brain = AgentBrain(config=cfg, store=store)
    auth_token = os.environ.get("AEROPILOT_AUTH_TOKEN", "")
    return create_fastapi_app(brain=brain, auth_token=auth_token)


app = build_cloud_app()
