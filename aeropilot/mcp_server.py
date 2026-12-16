"""Model Context Protocol (MCP) stdio server for AeroPilot.

Allows external agents (Claude Code, Cursor, Windsurf, Codex, Gemini CLI)
to drive AeroPilot using standard JSON-RPC 2.0 over stdin/stdout.
"""

from __future__ import annotations

import json
import sys
from typing import Any

from aeropilot import __version__
from aeropilot.config import AeroPilotConfig
from aeropilot.engine import AeroPilotEngine
from aeropilot.protocol import parse_command_line


MCP_TOOLS: list[dict[str, Any]] = [
    {
        "name": "aeropilot_run_task",
        "description": "Plan and execute (or dry-run/guide) a desktop goal through AeroPilot's streaming brain and 2-tier safety gate.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "goal": {"type": "string", "description": "Natural language task to perform on macOS."},
                "mode": {
                    "type": "string",
                    "enum": ["dry_run", "guide", "live"],
                    "description": "Execution mode (defaults to config mode).",
                },
            },
            "required": ["goal"],
        },
    },
    {
        "name": "aeropilot_check_command",
        "description": "Parse a single AeroPilot DSL command and run it through the 2-tier safety gate without executing.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "command": {"type": "string", "description": "Single DSL line, e.g. 'click 500 200' or 'type \"hello\"'."},
                "context": {"type": "string", "description": "Optional active app or window title context."},
            },
            "required": ["command"],
        },
    },
    {
        "name": "aeropilot_status",
        "description": "Return current AeroPilot provider, model, mode, privacy rules, and audit count.",
        "inputSchema": {"type": "object", "properties": {}},
    },
]


class AeroPilotMCPServer:
    """Zero-dependency JSON-RPC 2.0 MCP server over stdio."""

    def __init__(self, engine: AeroPilotEngine | None = None) -> None:
        self.engine = engine or AeroPilotEngine(config=AeroPilotConfig())

    def handle_request(self, req: dict[str, Any]) -> dict[str, Any] | None:
        method = req.get("method", "")
        req_id = req.get("id")
        params = req.get("params") or {}

        if method == "notifications/initialized":
            return None

        if method == "initialize":
            return {
                "jsonrpc": "2.0",
                "id": req_id,
                "result": {
                    "protocolVersion": "2024-11-05",
                    "capabilities": {"tools": {}},
                    "serverInfo": {"name": "aeropilot", "version": __version__},
                },
            }

        if method == "tools/list":
            return {"jsonrpc": "2.0", "id": req_id, "result": {"tools": MCP_TOOLS}}

        if method == "tools/call":
            name = params.get("name", "")
            args = params.get("arguments") or {}
            payload = self._dispatch_tool(name, args)
            return {
                "jsonrpc": "2.0",
                "id": req_id,
                "result": {"content": [{"type": "text", "text": json.dumps(payload, indent=2)}]},
            }

        return {
            "jsonrpc": "2.0",
            "id": req_id,
            "error": {"code": -32601, "message": f"Method not found: {method}"},
        }

    def _dispatch_tool(self, name: str, args: dict[str, Any]) -> dict[str, Any]:
        if name == "aeropilot_run_task":
            goal = str(args.get("goal", "")).strip()
            mode = args.get("mode")
            events = self.engine.run_goal(goal, mode=str(mode) if mode else None)
            return {"goal": goal, "events": [e.to_dict() for e in events]}

        if name == "aeropilot_check_command":
            raw = str(args.get("command", ""))
            ctx = str(args.get("context", ""))
            cmd = parse_command_line(raw)
            if cmd is None:
                return {"ok": False, "error": f"Could not parse DSL command: {raw}"}
            verdict = self.engine.safety_gate.evaluate(cmd, active_context=ctx)
            return {"ok": True, "command": cmd.to_dict(), "verdict": verdict.to_dict()}

        if name == "aeropilot_status":
            return {
                "ok": True,
                "config": self.engine.config.to_dict(),
                "audit_count": len(self.engine.audit_log),
            }

        return {"ok": False, "error": f"Unknown tool: {name}"}

    def run_stdio(self) -> None:
        for line in sys.stdin:
            line = line.strip()
            if not line:
                continue
            try:
                req = json.loads(line)
            except json.JSONDecodeError:
                continue
            resp = self.handle_request(req)
            if resp is not None:
                sys.stdout.write(json.dumps(resp) + "\n")
                sys.stdout.flush()
