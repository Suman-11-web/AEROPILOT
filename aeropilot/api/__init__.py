"""API package exports."""

from aeropilot.api.app import HAS_FASTAPI, create_fastapi_app

__all__ = ["HAS_FASTAPI", "create_fastapi_app"]
