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
        self.assertIn('focus_app "Calculator"', open_intent.commands)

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

    def test_user_voice_commands_instant_and_protocol(self) -> None:
        hi = match_instant_command("Hello")
        self.assertIsNotNone(hi)
        assert hi is not None
        self.assertEqual(hi.kind, "greeting")
        self.assertTrue(any(c.startswith("say ") for c in hi.commands))

        ig = match_instant_command("open google chrome search Instagram")
        self.assertIsNotNone(ig)
        assert ig is not None
        self.assertEqual(ig.kind, "open_and_search")
        self.assertTrue(any('open_url' in c and 'Google Chrome' in c and 'instagram' in c.lower() for c in ig.commands))

        # Desktop app MUST win over web URLs (WhatsApp -> focus_app "WhatsApp", NOT Chrome tab!)
        wa = match_instant_command("open WhatsApp")
        self.assertIsNotNone(wa)
        assert wa is not None
        self.assertEqual(wa.kind, "open_app")
        self.assertIn('focus_app "WhatsApp"', wa.commands)

        # Browser search in Safari -> real Google search URL inside Safari
        safari_ig = match_instant_command("search Instagram in Safari")
        self.assertIsNotNone(safari_ig)
        assert safari_ig is not None
        self.assertEqual(safari_ig.kind, "search_web")
        self.assertTrue(any('open_url "https://www.google.com/search?q=Instagram" "Safari"' in c for c in safari_ig.commands))

        open_as = match_instant_command("open android studio")
        self.assertIsNotNone(open_as)
        assert open_as is not None
        self.assertIn('focus_app "Android Studio"', open_as.commands)

        quit_as = match_instant_command("quit android studio")
        self.assertIsNotNone(quit_as)
        assert quit_as is not None
        self.assertIn('quit_app "Android Studio"', quit_as.commands)

        draw_el = match_instant_command("draw elephant")
        self.assertIsNotNone(draw_el)
        assert draw_el is not None
        self.assertIn('annotate sketch "elephant"', draw_el.commands)

        clr = match_instant_command("clear drawings")
        self.assertIsNotNone(clr)
        assert clr is not None
        self.assertIn("annotate clear", clr.commands)

        dl = match_instant_command("open downloads")
        self.assertIsNotNone(dl)
        assert dl is not None
        self.assertIn('open_path "~/Downloads"', dl.commands)

        win = match_instant_command("minimize window")
        self.assertIsNotNone(win)
        assert win is not None
        self.assertIn("window minimize", win.commands)

        hk = match_instant_command("press command t")
        self.assertIsNotNone(hk)
        assert hk is not None
        self.assertIn("hotkey cmd+t", hk.commands)

        for raw in [
            'quit_app "Android Studio"',
            'quit_app "WhatsApp" force',
            "quit_self",
            "sysinfo battery",
            "sysinfo running_apps",
            "sysinfo time",
            "sysctrl wifi on",
            "sysctrl bluetooth off",
            "sysctrl volume 60",
            "sysctrl brightness up",
            'run_terminal "ls"',
            'open_url "https://www.google.com/search?q=Instagram" "Safari"',
            'open_path "~/Downloads"',
            "window minimize",
            'annotate sketch "elephant"',
            'annotate highlight 400 400 600 460 "Focus"',
        ]:
            parsed = parse_command_line(raw)
            self.assertIsNotNone(parsed, f"Failed to parse: {raw}")

        # Verify SafetyGate blocks destructive run_terminal commands while allowing safe ls
        gate = SafetyGate(confirmations_enabled=True)
        safe_term = parse_command_line('run_terminal "ls -la"')
        assert safe_term is not None
        self.assertEqual(gate.evaluate(safe_term).decision, SafetyDecision.ALLOW)
        bad_term = parse_command_line('run_terminal "sudo rm -rf /"')
        assert bad_term is not None
        self.assertEqual(gate.evaluate(bad_term).decision, SafetyDecision.BLOCK)

        # Verify instant commands for all user-requested system controls
        for phrase, expected_cmd in [
            ("quit yourself", "quit_self"),
            ("check battery percentage", "sysinfo battery"),
            ("what time is it", "sysinfo time"),
            ("check background running apps", "sysinfo running_apps"),
            ("turn on wifi", "sysctrl wifi on"),
            ("turn off bluetooth", "sysctrl bluetooth off"),
            ("volume up", "sysctrl volume up"),
            ("set volume to 50", "sysctrl volume 50"),
            ("increase brightness", "sysctrl brightness up"),
            ("run ls command in terminal", 'run_terminal "ls"'),
        ]:
            matched = match_instant_command(phrase)
            self.assertIsNotNone(matched, f"Did not match: {phrase}")
            assert matched is not None
            self.assertIn(expected_cmd, matched.commands, f"Mismatch for {phrase}: {matched.commands}")

    def test_fastapi_tasks_endpoint_http_200(self) -> None:
        try:
            from fastapi.testclient import TestClient
            from aeropilot.api.app import create_fastapi_app
        except ImportError:
            self.skipTest("fastapi/httpx not installed in this Python environment")

        brain = AgentBrain(config=AeroPilotConfig(provider="demo", mode="dry_run"), store=SQLiteStore(":memory:"))
        app = create_fastapi_app(brain=brain, auth_token="")
        client = TestClient(app)

        for goal in [
            "Hello",
            "open google chrome search Instagram",
            "open android studio",
            "quit android studio",
            "draw elephant",
            "open downloads",
            "minimize window",
            "clear drawings",
        ]:
            resp = client.post("/api/tasks", json={"goal": goal, "mode": "dry_run", "approved": True})
            self.assertEqual(resp.status_code, 200, f"Failed for {goal}: {resp.text}")
            data = resp.json()
            self.assertTrue(data.get("ok"), f"Not ok for {goal}: {data}")
            self.assertTrue(len(data.get("results", [])) >= 1, f"No results for {goal}")
            self.assertTrue(bool(data.get("task", {}).get("summary")), f"Empty summary for {goal}")

        # Landing page with Light/Dark theme switcher
        home = client.get("/")
        self.assertEqual(home.status_code, 200)
        self.assertIn("AEROPILOT", home.text)
        self.assertIn("data-theme", home.text)
        self.assertIn("themeToggle", home.text)

    def test_skydive_v23_bugs_and_features(self) -> None:
        from aeropilot.providers.gemini import GeminiProvider, _is_transient_error

        # Bug #1: singular & natural phrasings for background running applications + time
        for phrase in [
            "check the background running application",
            "check background running apps",
            "check bg running applications",
            "what apps are running",
            "list running applications",
        ]:
            m = match_instant_command(phrase)
            self.assertIsNotNone(m, f"Failed to match: {phrase}")
            assert m is not None
            self.assertEqual(m.commands, ["sysinfo running_apps"])

        for time_phrase in ["what is time now", "what's the time", "time now", "tell me the time now"]:
            mt = match_instant_command(time_phrase)
            self.assertIsNotNone(mt, f"Failed to match time: {time_phrase}")
            assert mt is not None
            self.assertEqual(mt.commands, ["sysinfo time"])

        # Bug #2: Chrome email + click compose/send
        m_email = match_instant_command("open email in chrome")
        self.assertIsNotNone(m_email)
        assert m_email is not None
        self.assertTrue(any("mail.google.com" in c and "Google Chrome" in c for c in m_email.commands))

        for phrase, expected in [
            ("click compose", 'click_element "compose"'),
            ("click the send button", 'click_element "send"'),
            ("what's on my screen", 'screen_qa "what\'s on my screen"'),
            ("explain this error", 'screen_qa "explain this error"'),
            ("coding mode", "workspace coding"),
            ("focus mode", "workspace focus"),
            ("split screen", "workspace split"),
            ("fix grammar in my clipboard", "clipboard fix_grammar"),
            ("summarize my clipboard", "clipboard summarize"),
            ("convert selected image to png", "finder_action convert_png"),
            ("zip selected files", "finder_action zip"),
            ("learn this routine: Morning setup", 'routine start "Morning setup"'),
            ("stop learning", 'routine stop ""'),
            ("run routine Morning setup", 'routine run "Morning setup"'),
        ]:
            m = match_instant_command(phrase)
            self.assertIsNotNone(m, f"Failed to match: {phrase}")
            assert m is not None
            self.assertIn(expected, m.commands, f"Got {m.commands} for {phrase}")

        # Multi-step chain
        chain = match_instant_command("open vs code, then run ls command in terminal")
        self.assertIsNotNone(chain)
        assert chain is not None
        self.assertEqual(chain.kind, "multi_step_chain")
        self.assertIn('focus_app "Visual Studio Code"', chain.commands)
        self.assertIn('run_terminal "ls"', chain.commands)

        # Bug #3: 503 transient error detection & multi-model fallback chain
        self.assertTrue(_is_transient_error(RuntimeError("503 UNAVAILABLE: model overloaded")))
        self.assertTrue(_is_transient_error(RuntimeError("429 RESOURCE_EXHAUSTED")))
        self.assertFalse(_is_transient_error(RuntimeError("401 INVALID_API_KEY")))
        prov = GeminiProvider(AeroPilotConfig(provider="gemini", model="gemini-2.5-flash"))
        models = prov._candidate_models()
        self.assertEqual(models[0], "gemini-2.5-flash")
        self.assertIn("gemini-2.5-flash-lite", models)
        self.assertIn("gemini-2.0-flash", models)

    def test_v25_precision_and_window_controls(self) -> None:
        for phrase, expected in [
            ("disable your cursor", "cursor off"),
            ("hide cursor", "cursor off"),
            ("enable your cursor", "cursor on"),
            ("show cursor", "cursor on"),
            ("take screenshot", "screenshot"),
            ("take a screenshot", "screenshot"),
            ("start screen recording", "screen_record start"),
            ("stop screen recording", "screen_record stop"),
            ("arrange whatsapp in top left", 'window_arrange top_left "WhatsApp"'),
            ("move chrome to bottom right", 'window_arrange bottom_right "Google Chrome"'),
            ("snap safari to top right", 'window_arrange top_right "Safari"'),
            ("open minimized whatsapp", 'window_restore "WhatsApp"'),
            ("restore minimized chrome", 'window_restore "Google Chrome"'),
            ("minimize whatsapp", 'window minimize "WhatsApp"'),
            ("close window", "window close"),
        ]:
            m = match_instant_command(phrase)
            self.assertIsNotNone(m, f"Failed to match v2.5 phrase: {phrase}")
            assert m is not None
            self.assertIn(expected, m.commands, f"Got {m.commands} for {phrase}")

        for raw in [
            "cursor off",
            "cursor on",
            "screenshot",
            "screen_record start",
            "screen_record stop",
            'window_arrange top_left "WhatsApp"',
            "window_arrange bottom_right",
            'window_restore "WhatsApp"',
            'window minimize "WhatsApp"',
            'search_in_app "python"',
            'fill_field "Subject" "Project Update"',
        ]:
            parsed = parse_command_line(raw)
            self.assertIsNotNone(parsed, f"Failed to parse DSL: {raw}")

        # Regression test: non-instant task with populated ElementStore must not raise AttributeError
        brain = AgentBrain(config=AeroPilotConfig(provider="demo", mode="dry_run"), store=SQLiteStore(":memory:"))
        brain.ingest_ax_tree(
            [{"role": "AXButton", "title": "Compose", "x": 100, "y": 140, "w": 80, "h": 32}],
            app_name="Google Chrome",
            frame_seq=1,
        )
        self.assertIsNotNone(brain.elements.latest)
        self.assertIs(brain.elements.current, brain.elements.latest)
        task, stream = brain.stream_task("summarize the open document and save it", mode="dry_run")
        _ = list(stream)
        saved = brain.tasks.get_task(task.task_id)
        self.assertIsNotNone(saved)
        assert saved is not None
        self.assertNotEqual(saved.get("status"), "failed")
        self.assertNotIn("has no attribute 'current'", str(saved.get("error", "")))

        try:
            from fastapi.testclient import TestClient
            from aeropilot.api.app import create_fastapi_app
        except ImportError:
            return

        app = create_fastapi_app(brain=brain, auth_token="")
        client = TestClient(app)
        resp = client.post(
            "/api/vision/locate",
            json={
                "label": "Compose",
                "active_app": "Google Chrome",
                "logical_width": 1440,
                "logical_height": 900,
                "image_base64": "ZmFrZS1qcGVnLWJ5dGVzLWZvci10ZXN0",
            },
        )
        self.assertEqual(resp.status_code, 200)
        body = resp.json()
        self.assertIn("found", body)

    def test_v303_in_app_search_window_align_copy_paste_fill_and_email(self) -> None:
        # 1. Plain "search python" must search inside the active app (e.g. YouTube), NOT hijack to Safari!
        m_yt = match_instant_command("search python")
        self.assertIsNotNone(m_yt)
        assert m_yt is not None
        self.assertEqual(m_yt.kind, "search_in_app")
        self.assertEqual(m_yt.commands, ['search_in_app "python"'])

        m_yt2 = match_instant_command("search python on youtube")
        self.assertIsNotNone(m_yt2)
        assert m_yt2 is not None
        self.assertEqual(m_yt2.commands, ['search_in_app "python"'])

        # Explicit "google <q>" still opens web search
        m_goog = match_instant_command("google python")
        self.assertIsNotNone(m_goog)
        assert m_goog is not None
        self.assertEqual(m_goog.kind, "search_web")

        # 2. Short & natural window alignment + minimize
        for phrase, expected in [
            ("align left", 'window_arrange left ""'),
            ("align right", 'window_arrange right ""'),
            ("move top", 'window_arrange top ""'),
            ("snap bottom", 'window_arrange bottom ""'),
            ("top left", 'window_arrange top_left ""'),
            ("bottom right", 'window_arrange bottom_right ""'),
            ("align chrome left", 'window_arrange left "Google Chrome"'),
            ("minimize this app", "window minimize"),
            ("minimize this window", "window minimize"),
        ]:
            m = match_instant_command(phrase)
            self.assertIsNotNone(m, f"Failed to match window phrase: {phrase}")
            assert m is not None
            self.assertIn(expected, m.commands, f"Got {m.commands} for {phrase}")

        # 3. Copy / paste / fill details / compose & send email
        for phrase, expected in [
            ("copy this text", "hotkey cmd+c"),
            ("copy the text", "hotkey cmd+c"),
            ("copy all text", "hotkey cmd+c"),
            ("paste here", "hotkey cmd+v"),
            ("paste text", "hotkey cmd+v"),
            ("fill subject with Project Update", 'fill_field "subject" "Project Update"'),
            ("enter alice@example.com in to", 'fill_field "to" "alice@example.com"'),
            ("compose email", 'click_element "Compose"'),
            ("send email", 'click_element "Send"'),
        ]:
            m = match_instant_command(phrase)
            self.assertIsNotNone(m, f"Failed to match edit/email phrase: {phrase}")
            assert m is not None
            self.assertIn(expected, m.commands, f"Got {m.commands} for {phrase}")

        m_comp = match_instant_command("compose email to alice@example.com subject Hello body Meeting at 5")
        self.assertIsNotNone(m_comp)
        assert m_comp is not None
        self.assertIn('click_element "Compose"', m_comp.commands)
        self.assertIn('fill_field "To" "alice@example.com"', m_comp.commands)
        self.assertIn('fill_field "Subject" "Hello"', m_comp.commands)
        self.assertIn('fill_field "Message Body" "Meeting at 5"', m_comp.commands)

        # 4. Spotlight-first app launch (even for Instagram/YouTube) + YouTube direct search
        m_ig_app = match_instant_command("open instagram")
        self.assertIsNotNone(m_ig_app)
        assert m_ig_app is not None
        self.assertEqual(m_ig_app.kind, "open_app")
        self.assertIn('focus_app "instagram"', [c.lower() for c in m_ig_app.commands])

        m_yt_open_search = match_instant_command("open youtube and search python")
        self.assertIsNotNone(m_yt_open_search)
        assert m_yt_open_search is not None
        self.assertTrue(any("youtube.com/results?search_query=python" in c for c in m_yt_open_search.commands))

        # 5. Exact user voice phrases: "In YouTube search Python", "minimise window", friendly smalltalk
        m_in_yt = match_instant_command("In YouTube search Python")
        self.assertIsNotNone(m_in_yt)
        assert m_in_yt is not None
        self.assertEqual(m_in_yt.commands, ['search_in_app "Python"'])

        m_min_uk = match_instant_command("minimise window")
        self.assertIsNotNone(m_min_uk)
        assert m_min_uk is not None
        self.assertEqual(m_min_uk.commands, ["window minimize"])

        m_how = match_instant_command("how are you")
        self.assertIsNotNone(m_how)
        assert m_how is not None
        self.assertTrue(any(c.startswith("say ") for c in m_how.commands))

        # SafetyGate allows safe search/fill and blocks destructive shell payloads
        gate = SafetyGate(confirmations_enabled=True)
        safe_s = parse_command_line('search_in_app "python"')
        assert safe_s is not None
        self.assertEqual(gate.evaluate(safe_s).decision, SafetyDecision.ALLOW)
        bad_f = parse_command_line('fill_field "Command" "sudo rm -rf /"')
        assert bad_f is not None
        self.assertEqual(gate.evaluate(bad_f).decision, SafetyDecision.BLOCK)


if __name__ == "__main__":
    unittest.main()
