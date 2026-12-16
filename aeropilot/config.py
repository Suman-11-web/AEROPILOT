"""Configuration management for AeroPilot.

Supports ~/.config/aeropilot/config.toml (TOML via stdlib tomllib) with
clean defaults, multi-provider endpoints (including separate Ollama and
LM Studio endpoints), privacy controls, and execution speed settings.
"""

from __future__ import annotations

from dataclasses import dataclass, field
from pathlib import Path
import os
import tomllib
from typing import Any


DEFAULT_CONFIG_PATH = Path.home() / ".config" / "aeropilot" / "config.toml"

PROVIDER_ENDPOINTS: dict[str, tuple[str, str, str]] = {
    "openai": ("https", "api.openai.com", "/v1"),
    "anthropic": ("https", "api.anthropic.com", "/v1"),
    "gemini": ("https", "generativelanguage.googleapis.com", "/v1beta"),
    "openrouter": ("https", "openrouter.ai", "/api/v1"),
    "ollama": ("http", "127.0.0.1:11434", "/v1"),
    "lmstudio": ("http", "127.0.0.1:1234", "/v1"),
}


def build_default_base_urls() -> dict[str, str]:
    return {
        name: f"{scheme}://{host}{path}"
        for name, (scheme, host, path) in PROVIDER_ENDPOINTS.items()
    }


DEFAULT_MODELS: dict[str, str] = {
    "demo": "demo-scripted-v1",
    "openai": "gpt-4o",
    "anthropic": "claude-sonnet-4-20250514",
    "gemini": "gemini-2.5-flash",
    "openrouter": "openai/gpt-4o",
    "ollama": "qwen2.5vl:7b",
    "lmstudio": "qwen/qwen2.5-vl-7b",
}

DEFAULT_EXCLUDED_APPS: list[str] = [
    "com.1password.1password",
    "com.agilebits.onepassword7",
    "com.bitwarden.desktop",
    "com.apple.keychainaccess",
    "com.apple.Passwords",
]


@dataclass
class AeroPilotConfig:
    """Runtime configuration for the AeroPilot brain and desktop bridge."""

    provider: str = "demo"
    model: str = ""
    fast_model: str = ""
    api_key: str = ""
    base_urls: dict[str, str] = field(default_factory=build_default_base_urls)

    # Operating mode: "live" | "guide" | "dry_run"
    mode: str = "dry_run"
    # Execution strategy: "foreground" | "background"
    execution_mode: str = "foreground"
    # Cursor animation speed: "slow" | "normal" | "fast" | "instant"
    mouse_speed: str = "normal"

    # Safety & Privacy
    confirmations: bool = True
    private_mode: bool = False
    private_app_bundle_id: str = ""
    hide_aeropilot_window: bool = True
    excluded_apps: list[str] = field(default_factory=lambda: list(DEFAULT_EXCLUDED_APPS))

    # Screen stream tuning
    max_image_width: int = 1280
    frame_diff_threshold: float = 0.015
    target_fps: float = 2.0

    # Local bridge server
    host: str = "127.0.0.1"
    port: int = 8765

    def resolved_model(self) -> str:
        return self.model or DEFAULT_MODELS.get(self.provider, "gpt-4o")

    def resolved_base_url(self) -> str:
        defaults = build_default_base_urls()
        return self.base_urls.get(self.provider, defaults.get(self.provider, ""))

    def resolved_api_key(self) -> str:
        if self.api_key:
            return self.api_key
        env_map = {
            "openai": "OPENAI_API_KEY",
            "anthropic": "ANTHROPIC_API_KEY",
            "gemini": "GEMINI_API_KEY",
            "openrouter": "OPENROUTER_API_KEY",
        }
        env_var = env_map.get(self.provider)
        return os.environ.get(env_var, "") if env_var else ""

    def to_dict(self) -> dict[str, Any]:
        return {
            "provider": self.provider,
            "model": self.resolved_model(),
            "fast_model": self.fast_model,
            "base_url": self.resolved_base_url(),
            "mode": self.mode,
            "execution_mode": self.execution_mode,
            "mouse_speed": self.mouse_speed,
            "confirmations": self.confirmations,
            "private_mode": self.private_mode,
            "private_app_bundle_id": self.private_app_bundle_id,
            "hide_aeropilot_window": self.hide_aeropilot_window,
            "excluded_apps": list(self.excluded_apps),
            "max_image_width": self.max_image_width,
            "frame_diff_threshold": self.frame_diff_threshold,
            "target_fps": self.target_fps,
            "host": self.host,
            "port": self.port,
        }


def load_config(path: Path | None = None) -> AeroPilotConfig:
    """Load configuration from TOML file and apply environment (.env) overrides."""
    cfg_path = path or DEFAULT_CONFIG_PATH
    cfg = AeroPilotConfig()
    if cfg_path.exists():
        with cfg_path.open("rb") as fh:
            raw = tomllib.load(fh)

        core = raw.get("aeropilot", raw)
        for key in (
            "provider",
            "model",
            "fast_model",
            "api_key",
            "mode",
            "execution_mode",
            "mouse_speed",
            "confirmations",
            "private_mode",
            "private_app_bundle_id",
            "hide_aeropilot_window",
            "max_image_width",
            "frame_diff_threshold",
            "target_fps",
            "host",
            "port",
        ):
            if key in core:
                setattr(cfg, key, core[key])

        if "excluded_apps" in core and isinstance(core["excluded_apps"], list):
            cfg.excluded_apps = [str(x) for x in core["excluded_apps"]]

        if "base_urls" in raw and isinstance(raw["base_urls"], dict):
            for k, v in raw["base_urls"].items():
                cfg.base_urls[str(k)] = str(v)

    # Apply environment overrides (.env / shell) even when config.toml does not exist
    env_provider = os.environ.get("AEROPILOT_PROVIDER", "").strip().lower()
    if env_provider:
        cfg.provider = env_provider
    elif os.environ.get("GEMINI_API_KEY", "").strip() and cfg.provider == "demo":
        cfg.provider = "gemini"

    if os.environ.get("AEROPILOT_GEMINI_MODEL", "").strip():
        cfg.model = os.environ["AEROPILOT_GEMINI_MODEL"].strip()
    if os.environ.get("AEROPILOT_MODE", "").strip():
        cfg.mode = os.environ["AEROPILOT_MODE"].strip()
    if os.environ.get("AEROPILOT_HOST", "").strip():
        cfg.host = os.environ["AEROPILOT_HOST"].strip()
    if os.environ.get("AEROPILOT_PORT", "").strip().isdigit():
        cfg.port = int(os.environ["AEROPILOT_PORT"].strip())

    return cfg
