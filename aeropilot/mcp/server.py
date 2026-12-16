"""Local & Cloud-compatible Model Context Protocol (MCP) server for AEROPILOT.

Exposes 9 tools enforcing the same SafetyEngine, permission checks, and
execution modes as the native macOS desktop app:
  1. aeropilot_observe
  2. aeropilot_start_task
  3. aeropilot_task_status
  4. aeropilot_list_tasks
  5. aeropilot_act
  6. aeropilot_stop
  7. aeropilot_set_mode
  8. aeropilot_decide
  9. aeropilot_draw
"""

from __future__ import annotations

import hmac
import json
import sys
from typing import Any

from aeropilot import __version__
from aeropilot.brain.planner import AgentBrain
from aeropilot.config import AeroPilotConfig


MCP_TOOLS: list[dict[str, Any]] = [
    {
        "name": "aeropilot_observe",
        "description": "Analyze the latest captured macOS screen observation and visible applications.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "question": {
                    "type": "string",
                    "description": "Question about the current screen.",
                },
                "auth_token": {"type": "string"},
            },
        },
    },
    {
        "name": "aeropilot_start_task",
        "description": "Plan and execute (or dry-run/guide) a multi-step desktop task through AEROPILOT's SafetyEngine.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "goal": {"type": "string", "description": "Natural-language task instruction."},
                "mode": {"type": "string", "enum": ["dry_run", "background", "drive", "guide"]},
                "approved": {"type": "boolean"},
                "auth_token": {"type": "string"},
            },
            "required": ["goal"],
        },
    },
    {
        "name": "aeropilot_task_status",
        "description": "Retrieve current state, progress, 6-clock timings, and action log for a specific task ID.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "task_id": {"type": "string"},
                "auth_token": {"type": "string"},
            },
            "required": ["task_id"],
        },
    },
    {
        "name": "aeropilot_list_tasks",
        "description": "List recent AEROPILOT tasks and their lifecycle states from local SQLite storage.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "limit": {"type": "integer", "default": 20},
                "auth_token": {"type": "string"},
            },
        },
    },
    {
        "name": "aeropilot_act",
        "description": "Validate and execute (or preview) a single DSL action through the SafetyEngine.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "command": {"type": "string", "description": "Single DSL command (e.g. 'focus_app \"Calculator\"')."},
                "mode": {"type": "string", "enum": ["dry_run", "background", "drive", "guide"]},
                "approved": {"type": "boolean", "default": False},
                "auth_token": {"type": "string"},
            },
            "required": ["command"],
        },
    },
    {
        "name": "aeropilot_stop",
        "description": "Immediately cancel active tasks (or a specific task_id), release held inputs, and stop voice.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "task_id": {"type": "string"},
                "auth_token": {"type": "string"},
            },
        },
    },
    {
        "name": "aeropilot_set_mode",
        "description": "Switch AEROPILOT execution mode between dry_run, background, drive, and guide.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "mode": {"type": "string", "enum": ["dry_run", "background", "drive", "guide"]},
                "auth_token": {"type": "string"},
            },
            "required": ["mode"],
        },
    },
    {
        "name": "aeropilot_decide",
        "description": "Evaluate risk or predicate questions about the current screen without injecting input.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "question": {"type": "string"},
                "auth_token": {"type": "string"},
            },
            "required": ["question"],
        },
    },
    {
        "name": "aeropilot_draw",
        "description": "Emit a non-destructive screen overlay annotation (highlight/circle/arrow/card/clear) through the draw budget.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "command": {"type": "string", "description": "Overlay annotation DSL command."},
                "auth_token": {"type": "string"},
            },
            "required": ["command"],
        },
    },
]


class AeroPilotMCPServer:
    """JSON-RPC 2.0 MCP server sharing the exact same AgentBrain & SafetyEngine as the desktop app."""

    def __init__(self, brain: AgentBrain | None = None, auth_token: str = "") -> None:
        self.brain = brain or AgentBrain(config=AeroPilotConfig(provider="demo", mode="dry_run"))
        self.auth_token = auth_token

    def _check_auth(self, args: dict[str, Any]) -> bool:
        if not self.auth_token:
            return True
        provided = str(args.get("auth_token", ""))
        return hmac.compare_digest(provided, self.auth_token)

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
            name = str(params.get("name", ""))
            args = params.get("arguments") or {}
            if not self._check_auth(args):
                return {
                    "jsonrpc": "2.0",
                    "id": req_id,
                    "error": {"code": -32001, "message": "Unauthorized: invalid auth_token"},
                }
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
        if name == "aeropilot_observe":
            question = str(args.get("question", "What applications are open and what am I working on?"))
            return self.brain.observe(question=question)

        if name == "aeropilot_start_task":
            goal = str(args.get("goal", "")).strip()
            mode = args.get("mode")
            approved = bool(args.get("approved", False))
            task, stream = self.brain.stream_task(
                goal,
                mode=str(mode) if mode else None,
                approved=approved,
            )
            results = [r.to_dict() for r in stream]
            return {
                "task": self.brain.tasks.get_task(task.task_id),
                "results": results,
            }

        if name == "aeropilot_task_status":
            task_id = str(args.get("task_id", ""))
            task = self.brain.tasks.get_task(task_id)
            if task is None:
                return {"ok": False, "error": f"Task not found: {task_id}"}
            return {"ok": True, "task": task}

        if name == "aeropilot_list_tasks":
            limit = int(args.get("limit", 20))
            return {"ok": True, "tasks": self.brain.tasks.list_tasks(limit=limit)}

        if name == "aeropilot_act":
            cmd = str(args.get("command", ""))
            mode = args.get("mode")
            approved = bool(args.get("approved", False))
            return self.brain.execute_single_action(
                cmd,
                mode=str(mode) if mode else None,
                approved=approved,
            )

        if name == "aeropilot_stop":
            task_id = args.get("task_id")
            if task_id:
                ok = self.brain.tasks.cancel_task(str(task_id))
                return {"ok": ok, "cancelled_task_id": str(task_id)}
            return self.brain.emergency_stop()

        if name == "aeropilot_set_mode":
            mode = str(args.get("mode", "dry_run"))
            try:
                active = self.brain.set_mode(mode)
                return {"ok": True, "mode": active}
            except ValueError:
                return {"ok": False, "error": f"Invalid mode: {mode}"}

        if name == "aeropilot_decide":
            question = str(args.get("question", ""))
            obs = self.brain.observe(question=question)
            return {"ok": True, "question": question, "observation": obs}

        if name == "aeropilot_draw":
            cmd = str(args.get("command", "annotate 500 500 \"Highlight\""))
            return self.brain.execute_single_action(cmd, mode="guide", approved=True)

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
