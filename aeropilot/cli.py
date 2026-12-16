"""AeroPilot command-line interface."""

from __future__ import annotations

import argparse
import json
import platform
import shutil
import sys

from aeropilot import __version__
from aeropilot.config import AeroPilotConfig, load_config
from aeropilot.engine import AeroPilotEngine
from aeropilot.mcp_server import AeroPilotMCPServer
from aeropilot.server import serve_forever


def cmd_doctor() -> int:
    info = {
        "aeropilot_version": __version__,
        "os": platform.platform(),
        "python": sys.version.split()[0],
        "swift": shutil.which("swift") or "missing",
        "git": shutil.which("git") or "missing",
    }
    print(json.dumps(info, indent=2))
    return 0


def cmd_demo(goal: str, mode: str) -> int:
    cfg = AeroPilotConfig(provider="demo", mode=mode)
    engine = AeroPilotEngine(config=cfg)
    events = engine.run_goal(goal)
    print(f"AeroPilot Demo ({mode}) -> goal: {goal!r}\n")
    for idx, ev in enumerate(events, 1):
        pt = f" @ {ev.screen_point}" if ev.screen_point else ""
        print(
            f"  {idx}. [{ev.status.upper():16s}] {ev.command.kind:12s}{pt} "
            f"| safety={ev.verdict.decision.value} ({ev.verdict.reason})"
        )
    return 0


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(prog="aeropilot", description="AeroPilot — Real-time macOS voice & screen agent")
    sub = parser.add_subparsers(dest="command", required=True)

    p_serve = sub.add_parser("serve", help="Start the local AeroPilot Brain HTTP bridge & Inspector")
    p_serve.add_argument("--provider", default=None, help="Model provider (demo, openai, anthropic, gemini, openrouter, ollama, lmstudio)")
    p_serve.add_argument("--mode", default=None, choices=["dry_run", "guide", "live"])
    p_serve.add_argument("--port", type=int, default=None)

    p_demo = sub.add_parser("demo", help="Run a zero-key offline demo plan")
    p_demo.add_argument("goal", nargs="?", default="scroll down and highlight search")
    p_demo.add_argument("--mode", default="dry_run", choices=["dry_run", "guide", "live"])

    p_run = sub.add_parser("run", help="Run a single goal from the CLI")
    p_run.add_argument("goal", help="Goal description")
    p_run.add_argument("--provider", default=None)
    p_run.add_argument("--mode", default="dry_run", choices=["dry_run", "guide", "live"])

    sub.add_parser("mcp", help="Run the AeroPilot MCP server over stdio")
    sub.add_parser("doctor", help="Check local macOS, Python, and Swift environment")

    args = parser.parse_args(argv)

    if args.command == "doctor":
        return cmd_doctor()
    if args.command == "demo":
        return cmd_demo(args.goal, args.mode)
    if args.command == "mcp":
        AeroPilotMCPServer().run_stdio()
        return 0

    cfg = load_config()
    if getattr(args, "provider", None):
        cfg.provider = args.provider
    if getattr(args, "mode", None):
        cfg.mode = args.mode
    if getattr(args, "port", None):
        cfg.port = args.port

    if args.command == "serve":
        import os
        from pathlib import Path
        # Auto-load .env from current working directory or repo root if present
        for env_candidate in (Path.cwd() / ".env", Path(__file__).resolve().parent.parent / ".env"):
            if env_candidate.is_file():
                for raw_line in env_candidate.read_text(encoding="utf-8").splitlines():
                    line = raw_line.strip()
                    if not line or line.startswith("#") or "=" not in line:
                        continue
                    k, v = line.split("=", 1)
                    k, v = k.strip(), v.strip().strip('"').strip("'")
                    if k and v and k not in os.environ:
                        os.environ[k] = v
                break
        # Reload config after .env so GEMINI_API_KEY and provider take effect
        cfg = load_config()
        if getattr(args, "provider", None):
            cfg.provider = args.provider
        if getattr(args, "mode", None):
            cfg.mode = args.mode
        if getattr(args, "port", None):
            cfg.port = args.port
        try:
            import uvicorn
            from aeropilot.api.app import create_fastapi_app
            from aeropilot.brain.planner import AgentBrain
            from aeropilot.storage.sqlite_store import SQLiteStore

            db_path = os.path.expanduser(os.environ.get("AEROPILOT_DB_PATH", "~/.local/share/aeropilot/aeropilot.db"))
            Path(db_path).parent.mkdir(parents=True, exist_ok=True)
            brain = AgentBrain(config=cfg, store=SQLiteStore(db_path))
            token = os.environ.get("AEROPILOT_AUTH_TOKEN", "")
            fastapi_app = create_fastapi_app(brain=brain, auth_token=token)
            uvicorn.run(fastapi_app, host=os.environ.get("AEROPILOT_HOST", "127.0.0.1"), port=cfg.port)
        except ImportError:
            serve_forever(cfg)
        return 0
    if args.command == "run":
        engine = AeroPilotEngine(config=cfg)
        events = engine.run_goal(args.goal)
        print(json.dumps([e.to_dict() for e in events], indent=2))
        return 0
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
