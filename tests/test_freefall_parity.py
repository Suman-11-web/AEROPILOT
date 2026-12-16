"""Verification tests for AEROPILOT Freefall-parity & Skydive-grade features."""

from __future__ import annotations

import unittest

from aeropilot.brain.clock import ActionTiming, SessionClock
from aeropilot.brain.draw import DrawBudget, feedback_line
from aeropilot.brain.elements import ElementStore
from aeropilot.brain.instant import is_stop_utterance, match_instant_command
from aeropilot.brain.planner import AgentBrain
from aeropilot.config import AeroPilotConfig
from aeropilot.mcp.server import AeroPilotMCPServer
from aeropilot.protocol import parse_command_line
from aeropilot.safety.engine import SafetyDecision, SafetyGate, is_safe_fast_field, normalize_shell_text
from aeropilot.storage.sqlite_store import SQLiteStore
from aeropilot.tasks.routines import RoutineCatalog, RoutinePlan, RoutineStep


class TestFreefallParity(unittest.TestCase):
    def test_instant_commands_and_stop(self) -> None:
        self.assertTrue(is_stop_utterance("Stop!"))
        self.assertTrue(is_stop_utterance("abort"))
        self.assertFalse(is_stop_utterance("open Safari"))

        intent = match_instant_command("scroll down", pointer_norm=(420, 610))
        self.assertIsNotNone(intent)
        assert intent is not None
        self.assertEqual(intent.kind, "scroll_down")
        self.assertEqual(intent.commands, ["scroll down 6 420 610"])

        open_intent = match_instant_command("open Calculator")
        self.assertIsNotNone(open_intent)
        assert open_intent is not None
        self.assertEqual(open_intent.commands, ['focus_app "Calculator"'])

    def test_six_clock_timing(self) -> None:
        clock = SessionClock()
        t0 = clock.now()
        timing = ActionTiming(
            cmd_id="c1",
            turn=1,
            index=1,
            command="click 500 500",
            frame_t=t0,
            request_t=t0 + 0.02,
            headers_t=t0 + 0.05,
            line_start_t=t0 + 0.25,
            line_done_t=t0 + 0.27,
            dispatched_t=t0 + 0.28,
            app_response_t=t0 + 0.38,
            feedback_t=t0 + 0.40,
        )
        rep = timing.to_clock_report()
        self.assertAlmostEqual(rep["obs"], 20.0, delta=1.0)
        self.assertAlmostEqual(rep["net"], 30.0, delta=1.0)
        self.assertAlmostEqual(rep["inf"], 200.0, delta=1.0)
        self.assertAlmostEqual(rep["disp"], 10.0, delta=1.0)
        self.assertAlmostEqual(rep["app"], 100.0, delta=1.0)
        self.assertAlmostEqual(rep["fb"], 20.0, delta=1.0)

    def test_draw_budget_and_events(self) -> None:
        budget = DrawBudget()
        for i in range(12):
            self.assertIsNone(budget.check_and_record("box", float(i) * 0.1, draw_id=f"b{i}"))
        refusal = budget.check_and_record("box", 2.0, draw_id="b13")
        self.assertIsNotNone(refusal)
        self.assertIn("draw limit", refusal or "")
        budget.new_turn()
        self.assertIsNone(budget.check_and_record("clear", 3.0))
        self.assertIn("cleared", feedback_line("cleared", by="user"))

    def test_ax_element_table_excludes_passwords_and_hit_tests(self) -> None:
        store = ElementStore()
        table = store.receive(
            {
                "table": "t1",
                "frame_seq": 4,
                "frame": [1280, 800],
                "app": "Notes",
                "elements": [
                    {"n": 1, "role": "AXButton", "title": "Save", "x": 100, "y": 100, "w": 80, "h": 30},
                    {"n": 2, "role": "AXSecureTextField", "title": "Password", "x": 100, "y": 200, "w": 200, "h": 30},
                    {"n": 3, "role": "AXTextField", "title": "Search notes", "x": 50, "y": 50, "w": 300, "h": 200},
                ],
            }
        )
        self.assertEqual(len(table), 2)
        self.assertIsNone(table.get(2))
        hit = table.hit_test(110, 110)
        self.assertIsNotNone(hit)
        assert hit is not None
        self.assertEqual(hit["title"], "Save")

    def test_safety_obfuscation_close_chord_ax_floor_and_fast_path(self) -> None:
        gate = SafetyGate(confirmations_enabled=True)
        self.assertEqual(normalize_shell_text("s\\udo rm -rf /"), "sudo rm -rf /")

        obf_cmd = parse_command_line('type "s\\udo rm -rf /tmp/x"')
        assert obf_cmd is not None
        self.assertEqual(gate.evaluate(obf_cmd).decision, SafetyDecision.BLOCK)

        self_spawn = parse_command_line('type "aeropilot run --no-confirm"')
        assert self_spawn is not None
        self.assertEqual(gate.evaluate(self_spawn).decision, SafetyDecision.BLOCK)

        # Close hotkey confirms even when confirmations are toggled off
        gate_off = SafetyGate(confirmations_enabled=False)
        quit_cmd = parse_command_line("hotkey cmd+q")
        assert quit_cmd is not None
        self.assertEqual(gate_off.evaluate(quit_cmd).decision, SafetyDecision.CONFIRM)

        # AX target-name risk floor
        click_cmd = parse_command_line("click 200 200")
        assert click_cmd is not None
        verdict = gate.evaluate(click_cmd, target_element={"role": "AXButton", "title": "Delete permanently"})
        self.assertEqual(verdict.decision, SafetyDecision.CONFIRM)

        # Fast-path field checks
        self.assertTrue(is_safe_fast_field({"role": "AXTextField", "title": "Search notes"}, "quarterly plan"))
        self.assertFalse(is_safe_fast_field({"role": "AXTextField", "title": "Card Number"}, "4111"))
        self.assertFalse(is_safe_fast_field({"role": "AXTextField", "title": "Search notes"}, "line1\nline2"))

    def test_routines_app_notes_and_brain_instant(self) -> None:
        db = SQLiteStore(":memory:")
        db.save_routine("weekly export", "Export weekly report", "Numbers", [{"action": "press", "role": "AXButton", "label": "Export"}])
        db.add_app_note("Mail", "Always sign off with Best regards, Suman")
        self.assertEqual(len(db.list_routines()), 1)
        self.assertEqual(db.get_app_notes("Mail")["Mail"], ["Always sign off with Best regards, Suman"])

        cat = RoutineCatalog()
        cat.upsert(RoutinePlan(name="weekly export", request="Export weekly report", target_app="Numbers", steps=[RoutineStep("press", "AXButton", "Export")]))
        self.assertIsNotNone(cat.match("run weekly export"))

        brain = AgentBrain(config=AeroPilotConfig(provider="demo", mode="dry_run"), store=db)
        task, stream = brain.stream_task("scroll down")
        results = list(stream)
        self.assertEqual(len(results), 1)
        saved = brain.tasks.get_task(task.task_id)
        self.assertIsNotNone(saved)
        assert saved is not None
        self.assertIn("Instant:", saved["summary"])
        self.assertTrue(len(saved["actions"][0]["timings"]) > 0)

    def test_mcp_nine_tools(self) -> None:
        mcp = AeroPilotMCPServer()
        resp = mcp.handle_request({"jsonrpc": "2.0", "id": 1, "method": "tools/list"})
        assert resp is not None
        names = [t["name"] for t in resp["result"]["tools"]]
        self.assertEqual(len(names), 9)
        self.assertIn("aeropilot_decide", names)
        self.assertIn("aeropilot_draw", names)


if __name__ == "__main__":
    unittest.main()
