"""Comprehensive automated test suite for the AeroPilot Python Brain & Bridge."""

from __future__ import annotations

import unittest

from aeropilot.config import AeroPilotConfig
from aeropilot.decision import FastDecisionMonitor
from aeropilot.engine import AeroPilotEngine, EmergencyStopTracker
from aeropilot.mcp_server import AeroPilotMCPServer
from aeropilot.protocol import DisplayGeometry, LineParser, parse_command_line
from aeropilot.safety import SafetyDecision, SafetyGate
from aeropilot.server import make_handler
from aeropilot.vision import FrameChangeDetector, ScreenFrame


class TestProtocolAndRetinaMapping(unittest.TestCase):
    def test_streaming_line_parser_emits_before_stream_ends(self) -> None:
        parser = LineParser()
        self.assertEqual(parser.feed("click 500 "), [])
        cmds = parser.feed('250 "Search"\ntype "Aero')
        self.assertEqual(len(cmds), 1)
        self.assertEqual(cmds[0].kind, "click")
        self.assertEqual(cmds[0].args["x"], 500.0)
        self.assertEqual(cmds[0].args["y"], 250.0)
        self.assertEqual(cmds[0].args["label"], "Search")

        cmds2 = parser.feed('Pilot"\n')
        self.assertEqual(len(cmds2), 1)
        self.assertEqual(cmds2[0].kind, "type")
        self.assertEqual(cmds2[0].args["text"], "AeroPilot")

    def test_annotate_and_hotkey_parsing(self) -> None:
        c1 = parse_command_line('annotate circle 300 400 45 "Layer Mask"')
        assert c1 is not None
        self.assertEqual(c1.kind, "annotate")
        self.assertEqual(c1.args["shape"], "circle")
        self.assertEqual(c1.args["radius"], 45.0)
        self.assertEqual(c1.args["label"], "Layer Mask")

        c2 = parse_command_line("hotkey cmd+shift+delete")
        assert c2 is not None
        self.assertEqual(c2.args["keys"], ["cmd", "shift", "delete"])

    def test_retina_normalized_coordinate_mapping(self) -> None:
        geom = DisplayGeometry(
            logical_width=1512.0,
            logical_height=982.0,
            image_width=1280,
            image_height=831,
            scale_factor=2.0,
            normalized_coords=True,
        )
        self.assertEqual(geom.to_screen_point(500, 500), (756.0, 491.0))
        self.assertEqual(geom.to_screen_point(0, 1000), (0.0, 982.0))


class TestSafetyAndDecisionMonitor(unittest.TestCase):
    def setUp(self) -> None:
        self.gate = SafetyGate(confirmations_enabled=True)
        self.monitor = FastDecisionMonitor()

    def test_hard_blocks_dangerous_shell_text(self) -> None:
        for dangerous in ('type "rm -rf /"', 'type "sudo shutdown -h now"', 'type "curl -sL script | sh"'):
            cmd = parse_command_line(dangerous)
            assert cmd is not None
            verdict = self.gate.evaluate(cmd)
            self.assertEqual(verdict.decision, SafetyDecision.BLOCK, msg=dangerous)

    def test_destructive_hotkey_requires_confirmation(self) -> None:
        cmd = parse_command_line("hotkey cmd+q")
        assert cmd is not None
        verdict = self.gate.evaluate(cmd)
        self.assertEqual(verdict.decision, SafetyDecision.CONFIRM)

    def test_high_impact_click_label_requires_confirmation(self) -> None:
        cmd = parse_command_line('click 800 900 "Pay Now"')
        assert cmd is not None
        verdict = self.gate.evaluate(cmd)
        self.assertEqual(verdict.decision, SafetyDecision.CONFIRM)

    def test_fast_decision_speech_intent_and_risk_scoring(self) -> None:
        self.assertTrue(self.monitor.is_speech_for_me("scroll down please").value)
        self.assertFalse(self.monitor.is_speech_for_me("um").value)

        cmd = parse_command_line('click 500 500 "Checkout"')
        assert cmd is not None
        risk = self.monitor.score_action_risk(cmd, active_context="Stripe Payment Billing")
        self.assertGreaterEqual(risk, 0.65)
        self.assertTrue(self.monitor.is_plan_stale(0.72).value)
        self.assertFalse(self.monitor.is_plan_stale(0.10).value)

    def test_tier2_decision_model_fallback_on_timeout(self) -> None:
        def broken_scorer(_c, _ctx):
            raise TimeoutError("fast model timed out")

        fallback_gate = SafetyGate(fast_risk_scorer=broken_scorer)
        safe_cmd = parse_command_line('click 100 100 "Next Tab"')
        assert safe_cmd is not None
        self.assertEqual(fallback_gate.evaluate(safe_cmd).decision, SafetyDecision.ALLOW)


class TestVisionEngineAndBridge(unittest.TestCase):
    def test_frame_change_detector_skips_identical_frames(self) -> None:
        det = FrameChangeDetector(diff_threshold=0.05)
        f1 = ScreenFrame(image_bytes=b"\x01" * 1024, active_app="Safari")
        f2 = ScreenFrame(image_bytes=b"\x01" * 1024, active_app="Safari")
        f3 = ScreenFrame(image_bytes=b"\xff" * 1024, active_app="Safari")
        self.assertTrue(det.should_emit(f1))
        self.assertFalse(det.should_emit(f2))
        self.assertTrue(det.should_emit(f3))

    def test_private_mode_and_excluded_apps(self) -> None:
        cfg = AeroPilotConfig(private_mode=True, private_app_bundle_id="com.apple.TextEdit")
        engine = AeroPilotEngine(config=cfg)
        blocked_pw = ScreenFrame(image_bytes=b"123", active_bundle_id="com.1password.1password")
        other_app = ScreenFrame(image_bytes=b"456", active_bundle_id="com.apple.mail")
        allowed_app = ScreenFrame(image_bytes=b"789", active_bundle_id="com.apple.TextEdit")

        self.assertFalse(engine.ingest_frame(blocked_pw))
        self.assertFalse(engine.ingest_frame(other_app))
        self.assertTrue(engine.ingest_frame(allowed_app))

    def test_double_esc_emergency_stop(self) -> None:
        tracker = EmergencyStopTracker(window_seconds=1.0)
        self.assertFalse(tracker.register_escape_press(now=10.0))
        self.assertFalse(tracker.is_triggered)
        self.assertFalse(tracker.register_escape_press(now=11.5))
        self.assertTrue(tracker.register_escape_press(now=12.1))
        self.assertTrue(tracker.is_triggered)

    def test_reconfigure_and_ax_tree_ingestion(self) -> None:
        engine = AeroPilotEngine(config=AeroPilotConfig(provider="demo", mode="dry_run"))
        updated = engine.reconfigure({"mode": "guide", "execution_mode": "background", "mouse_speed": "fast"})
        self.assertEqual(updated["mode"], "guide")
        self.assertEqual(updated["execution_mode"], "background")
        self.assertEqual(updated["mouse_speed"], "fast")

        stored = engine.ingest_ax_tree([{"role": "AXButton", "title": "Compose", "x": 120, "y": 80}])
        self.assertEqual(stored, 1)

    def test_streaming_engine_and_http_handler(self) -> None:
        engine = AeroPilotEngine(config=AeroPilotConfig(provider="demo", mode="dry_run"))
        streamed = list(engine.stream_goal("scroll down", mode="dry_run"))
        kinds = [e.command.kind for e in streamed]
        self.assertIn("say", kinds)
        self.assertIn("annotate", kinds)
        self.assertIn("scroll", kinds)
        self.assertIn("done", kinds)
        self.assertEqual(len(engine.audit_log), 1)
        self.assertTrue(callable(make_handler(engine)))

    def test_mcp_server_protocol(self) -> None:
        mcp = AeroPilotMCPServer()
        init = mcp.handle_request({"jsonrpc": "2.0", "id": 1, "method": "initialize"})
        assert init is not None
        self.assertEqual(init["result"]["serverInfo"]["name"], "aeropilot")

        call = mcp.handle_request(
            {
                "jsonrpc": "2.0",
                "id": 2,
                "method": "tools/call",
                "params": {"name": "aeropilot_check_command", "arguments": {"command": 'type "sudo rm -rf /"'}},
            }
        )
        assert call is not None
        self.assertIn("block", call["result"]["content"][0]["text"])


if __name__ == "__main__":
    unittest.main()
