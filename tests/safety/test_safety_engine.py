"""Mandatory safety, privacy, bounds, staleness, and secret-redaction tests."""

from __future__ import annotations

import time
import unittest

from aeropilot.diagnostics.logging_config import redact_mapping, redact_secrets
from aeropilot.protocol import parse_command_line
from aeropilot.safety.engine import SafetyDecision, SafetyEngine, strip_password_elements
from aeropilot.storage.sqlite_store import SQLiteStore
from aeropilot.vision.capture import ScreenFrame


class TestSafetyAndPrivacyEngine(unittest.TestCase):
    def setUp(self) -> None:
        self.safety = SafetyEngine(confirmations_enabled=True, max_frame_age_seconds=5.0)

    def test_out_of_bounds_coordinates_blocked(self) -> None:
        cmd = parse_command_line("click 1250 500")
        assert cmd is not None
        verdict = self.safety.evaluate(cmd)
        self.assertEqual(verdict.decision, SafetyDecision.BLOCK)
        self.assertIn("Out-of-bounds", verdict.reason)

    def test_stale_screenshot_blocks_pointer_action(self) -> None:
        stale_frame = ScreenFrame(image_bytes=b"abc", timestamp=time.time() - 30.0)
        cmd = parse_command_line("click 500 500")
        assert cmd is not None
        verdict = self.safety.evaluate(cmd, frame=stale_frame)
        self.assertEqual(verdict.decision, SafetyDecision.BLOCK)
        self.assertIn("Stale screenshot", verdict.reason)

    def test_user_takeover_pauses_drive_actions(self) -> None:
        self.safety.pause_for_user_takeover()
        cmd = parse_command_line('click 300 300 "Safe Button"')
        assert cmd is not None
        verdict = self.safety.evaluate(cmd)
        self.assertEqual(verdict.decision, SafetyDecision.BLOCK)
        self.assertIn("user took control", verdict.reason)
        self.safety.resume_after_takeover()

    def test_password_fields_and_secrets_redacted(self) -> None:
        raw_ax = [
            {"role": "AXTextField", "title": "Username", "value": "suman"},
            {"role": "AXSecureTextField", "title": "Password", "value": "SuperSecret123!"},
        ]
        sanitized = strip_password_elements(raw_ax)
        self.assertEqual(sanitized[0]["value"], "suman")
        self.assertEqual(sanitized[1]["value"], "[REDACTED_PASSWORD_FIELD]")

        scrubbed = redact_secrets("Using key AIzaSyD1234567890abcdefghijklmno and Bearer tok_secret99")
        self.assertNotIn("AIzaSyD1234567890", scrubbed)
        self.assertNotIn("tok_secret99", scrubbed)

        mapped = redact_mapping({"api_key": "secret123", "nested": {"password": "pw"}})
        self.assertEqual(mapped["api_key"], "[REDACTED]")
        self.assertEqual(mapped["nested"]["password"], "[REDACTED]")

    def test_sqlite_redacts_secrets_and_clears_history(self) -> None:
        store = SQLiteStore(":memory:")
        store.upsert_task("t1", "Use AIzaSyD1234567890abcdefghijklmno", "dry_run", "completed", "gemini", "gemini-2.5-flash")
        store.log_action("t1", 1, "type", "Input", {"password": "hidden"}, "allow", "dry_run")
        rec = store.get_task("t1")
        assert rec is not None
        self.assertNotIn("AIzaSyD1234567890", rec["goal"])
        self.assertEqual(rec["actions"][0]["payload"]["password"], "[REDACTED]")
        deleted = store.clear_history()
        self.assertGreaterEqual(deleted, 2)
        self.assertEqual(store.list_tasks(), [])
        store.close()


if __name__ == "__main__":
    unittest.main()
