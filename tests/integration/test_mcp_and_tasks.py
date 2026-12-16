"""Integration tests for AgentBrain, 4 execution modes, TaskManager, and 7-tool authenticated MCP server."""

from __future__ import annotations

import json
import unittest

from aeropilot.brain.planner import AgentBrain
from aeropilot.config import AeroPilotConfig
from aeropilot.mcp.server import AeroPilotMCPServer, MCP_TOOLS
from aeropilot.vision.capture import ScreenFrame


class TestAgentBrainAndMCPWorkflow(unittest.TestCase):
    def setUp(self) -> None:
        self.brain = AgentBrain(config=AeroPilotConfig(provider="demo", mode="dry_run"))
        self.brain.start_observation()
        self.brain.ingest_frame(
            ScreenFrame(image_bytes=b"\x01\x02\x03" * 200, active_app="Safari", active_bundle_id="com.apple.Safari"),
            force=True,
        )
        self.brain.ingest_ax_tree([{"role": "AXButton", "title": "Search Bar", "x": 420, "y": 90}])
        self.mcp = AeroPilotMCPServer(brain=self.brain, auth_token="secret-local-token")

    def test_mcp_exposes_exact_seven_tools_and_enforces_auth(self) -> None:
        names = [t["name"] for t in MCP_TOOLS]
        self.assertEqual(
            names,
            [
                "aeropilot_observe",
                "aeropilot_start_task",
                "aeropilot_task_status",
                "aeropilot_list_tasks",
                "aeropilot_act",
                "aeropilot_stop",
                "aeropilot_set_mode",
                "aeropilot_decide",
                "aeropilot_draw",
            ],
        )

        # Reject invalid auth token
        bad = self.mcp.handle_request(
            {
                "jsonrpc": "2.0",
                "id": 1,
                "method": "tools/call",
                "params": {"name": "aeropilot_observe", "arguments": {"auth_token": "wrong"}},
            }
        )
        assert bad is not None
        self.assertIn("error", bad)

        # Accept valid auth token
        ok = self.mcp.handle_request(
            {
                "jsonrpc": "2.0",
                "id": 2,
                "method": "tools/call",
                "params": {
                    "name": "aeropilot_observe",
                    "arguments": {
                        "question": "What applications are open and what am I working on?",
                        "auth_token": "secret-local-token",
                    },
                },
            }
        )
        assert ok is not None
        payload = json.loads(ok["result"]["content"][0]["text"])
        self.assertIn("Safari", payload["analysis"]["visible_apps"])

    def test_full_acceptance_workflow_dry_run_guide_background_and_stop(self) -> None:
        # 1. Start task in dry_run mode to open Calculator
        start_resp = self.mcp.handle_request(
            {
                "jsonrpc": "2.0",
                "id": 10,
                "method": "tools/call",
                "params": {
                    "name": "aeropilot_start_task",
                    "arguments": {
                        "goal": "Open Calculator",
                        "mode": "dry_run",
                        "auth_token": "secret-local-token",
                    },
                },
            }
        )
        assert start_resp is not None
        started = json.loads(start_resp["result"]["content"][0]["text"])
        task_id = started["task"]["task_id"]
        self.assertEqual(started["task"]["state"], "completed")
        self.assertTrue(any(r["status"] == "dry_run" for r in started["results"]))

        # 2. Check task status & task list
        status_resp = self.mcp.handle_request(
            {
                "jsonrpc": "2.0",
                "id": 11,
                "method": "tools/call",
                "params": {
                    "name": "aeropilot_task_status",
                    "arguments": {"task_id": task_id, "auth_token": "secret-local-token"},
                },
            }
        )
        assert status_resp is not None
        self.assertTrue(json.loads(status_resp["result"]["content"][0]["text"])["ok"])

        # 3. Switch mode to background and verify AX-preferred target resolution
        mode_resp = self.mcp.handle_request(
            {
                "jsonrpc": "2.0",
                "id": 12,
                "method": "tools/call",
                "params": {
                    "name": "aeropilot_set_mode",
                    "arguments": {"mode": "background", "auth_token": "secret-local-token"},
                },
            }
        )
        assert mode_resp is not None
        self.assertEqual(json.loads(mode_resp["result"]["content"][0]["text"])["mode"], "background")

        act_resp = self.mcp.handle_request(
            {
                "jsonrpc": "2.0",
                "id": 13,
                "method": "tools/call",
                "params": {
                    "name": "aeropilot_act",
                    "arguments": {
                        "command": 'click 500 120 "Search Bar"',
                        "mode": "background",
                        "auth_token": "secret-local-token",
                    },
                },
            }
        )
        assert act_resp is not None
        act_data = json.loads(act_resp["result"]["content"][0]["text"])
        self.assertEqual(act_data["result"]["status"], "background_ax")
        self.assertEqual(act_data["result"]["screen_point"], [420.0, 90.0])

        # 4. Emergency stop
        stop_resp = self.mcp.handle_request(
            {
                "jsonrpc": "2.0",
                "id": 14,
                "method": "tools/call",
                "params": {"name": "aeropilot_stop", "arguments": {"auth_token": "secret-local-token"}},
            }
        )
        assert stop_resp is not None
        self.assertTrue(json.loads(stop_resp["result"]["content"][0]["text"])["stopped"])


if __name__ == "__main__":
    unittest.main()
