"""Local HTTP + SSE JSON bridge between AeroPilot.app (Swift) and Python Brain.

Endpoints:
  GET  /                  -> Live AeroPilot Brain Inspector UI
  GET  /api/status        -> Current config, latest frame summary, step count
  GET  /api/audit         -> Recent execution & safety audit entries
  POST /api/config        -> Hot-reload provider, model, key, mode, mouse_speed, privacy
  POST /api/frame         -> Ingest ScreenCaptureKit JPEG frame with change detection
  POST /api/ax_tree       -> Ingest macOS AXUIElement semantic tree for background mode
  POST /api/voice/check   -> Check if partial voice transcript is directed at AeroPilot
  POST /api/plan          -> Run goal and return full JSON event list
  POST /api/plan/stream   -> Stream ExecutionEvents via Server-Sent Events (SSE) line-by-line
  POST /api/abort         -> Trigger universal emergency stop
"""

from __future__ import annotations

import base64
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from typing import Any

from aeropilot.config import AeroPilotConfig
from aeropilot.engine import AeroPilotEngine
from aeropilot.vision import ScreenFrame


INSPECTOR_HTML = """<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8" />
  <meta name="viewport" content="width=device-width,initial-scale=1" />
  <title>AeroPilot Brain Inspector</title>
  <style>
    :root { --bg:#070b14; --panel:#111827; --border:#1f2937; --text:#f3f4f6; --muted:#9ca3af; --accent:#38bdf8; --ok:#22c55e; --warn:#f59e0b; --err:#ef4444; }
    * { box-sizing: border-box; font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", sans-serif; }
    body { margin:0; background:var(--bg); color:var(--text); padding:24px; }
    .wrap { max-width:1040px; margin:0 auto; }
    header { display:flex; justify-content:space-between; align-items:center; margin-bottom:20px; }
    h1 { margin:0; font-size:22px; letter-spacing:-0.02em; }
    .pill { background:#0c4a6e; color:#7dd3fc; padding:5px 12px; border-radius:999px; font-size:12px; font-weight:600; }
    .grid { display:grid; grid-template-columns: 1.4fr 1fr; gap:16px; }
    .card { background:var(--panel); border:1px solid var(--border); border-radius:12px; padding:16px; margin-bottom:16px; }
    .row { display:flex; gap:10px; flex-wrap:wrap; }
    input, select { background:#030712; border:1px solid var(--border); color:var(--text); padding:10px 12px; border-radius:8px; font-size:14px; }
    input { flex:1; min-width:220px; }
    button { background:var(--accent); color:#030712; border:0; padding:10px 16px; border-radius:8px; font-weight:700; cursor:pointer; }
    button.stop { background:var(--err); color:#fff; }
    pre { background:#030712; padding:12px; border-radius:8px; overflow:auto; font-size:12px; color:#cbd5e1; max-height:380px; }
    .muted { color:var(--muted); font-size:13px; }
    .preview { width:100%; border-radius:8px; border:1px solid var(--border); background:#030712; min-height:160px; display:flex; align-items:center; justify-content:center; color:var(--muted); font-size:13px; }
  </style>
</head>
<body>
  <div class="wrap">
    <header>
      <div>
        <h1>AeroPilot Brain Inspector</h1>
        <div class="muted">Local-only bridge (127.0.0.1) &middot; Live SSE Action Streaming &middot; Double-Esc aborts.</div>
      </div>
      <span class="pill" id="status">Loading...</span>
    </header>
    <div class="card">
      <div class="row">
        <input id="goal" placeholder="Try: 'scroll down', 'guide me to search', or 'test sudo safety'" />
        <select id="mode">
          <option value="dry_run">Dry Run</option>
          <option value="guide">Guide (Overlay)</option>
          <option value="live">Live</option>
        </select>
        <button onclick="runGoal()">Stream Plan</button>
        <button class="stop" onclick="abortNow()">Emergency Stop</button>
      </div>
    </div>
    <div class="grid">
      <div class="card">
        <strong>Streaming Execution &amp; Safety Audit</strong>
        <pre id="output">Waiting for command...</pre>
      </div>
      <div class="card">
        <strong>Latest Captured Screen Frame</strong>
        <div class="preview" id="frameInfo">No ScreenCaptureKit frame ingested yet</div>
      </div>
    </div>
  </div>
  <script>
    async function refreshStatus() {
      const r = await fetch('/api/status');
      const d = await r.json();
      document.getElementById('status').textContent = `${d.config.provider} · ${d.config.model} · ${d.config.mode} · ${d.total_steps} steps`;
      if (d.latest_frame) {
        document.getElementById('frameInfo').textContent =
          `${d.latest_frame.active_app || 'Desktop'} (${d.latest_frame.width}x${d.latest_frame.height}, ${(d.latest_frame.bytes/1024).toFixed(1)} KB)`;
      }
    }
    async function runGoal() {
      const goal = document.getElementById('goal').value.trim();
      if (!goal) return;
      const mode = document.getElementById('mode').value;
      const r = await fetch('/api/plan', {
        method: 'POST',
        headers: {'Content-Type':'application/json'},
        body: JSON.stringify({ goal, mode })
      });
      const d = await r.json();
      document.getElementById('output').textContent = JSON.stringify(d, null, 2);
      refreshStatus();
    }
    async function abortNow() {
      const r = await fetch('/api/abort', { method: 'POST' });
      const d = await r.json();
      document.getElementById('output').textContent = JSON.stringify(d, null, 2);
    }
    refreshStatus();
    setInterval(refreshStatus, 4000);
  </script>
</body>
</html>
"""


def make_handler(engine: AeroPilotEngine) -> type[BaseHTTPRequestHandler]:
    class AeroPilotHandler(BaseHTTPRequestHandler):
        def log_message(self, format: str, *args: Any) -> None:  # noqa: A002
            return

        def _send_json(self, payload: dict[str, Any], status: int = 200) -> None:
            raw = json.dumps(payload).encode("utf-8")
            self.send_response(status)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(raw)))
            self.end_headers()
            self.wfile.write(raw)

        def _read_json(self) -> dict[str, Any]:
            length = int(self.headers.get("Content-Length", "0"))
            if length <= 0:
                return {}
            body = self.rfile.read(length)
            return json.loads(body.decode("utf-8"))

        def do_GET(self) -> None:  # noqa: N802
            if self.path == "/" or self.path == "/index.html":
                raw = INSPECTOR_HTML.encode("utf-8")
                self.send_response(200)
                self.send_header("Content-Type", "text/html; charset=utf-8")
                self.send_header("Content-Length", str(len(raw)))
                self.end_headers()
                self.wfile.write(raw)
                return

            if self.path == "/api/status":
                self._send_json(
                    {
                        "ok": True,
                        "config": engine.config.to_dict(),
                        "emergency_stop": engine.emergency_stop.is_triggered,
                        "latest_frame": engine.latest_frame.to_summary() if engine.latest_frame else None,
                        "ax_elements": len(engine.latest_ax_tree),
                        "total_steps": engine.total_steps_executed,
                        "audit_count": len(engine.audit_log),
                    }
                )
                return

            if self.path == "/api/audit":
                self._send_json({"ok": True, "audit": engine.audit_log[-25:]})
                return

            self._send_json({"ok": False, "error": "Not found"}, status=404)

        def do_POST(self) -> None:  # noqa: N802
            try:
                data = self._read_json()
            except json.JSONDecodeError:
                self._send_json({"ok": False, "error": "Invalid JSON"}, status=400)
                return

            if self.path == "/api/config":
                updated = engine.reconfigure(data)
                self._send_json({"ok": True, "config": updated})
                return

            if self.path == "/api/frame":
                b64 = str(data.get("image_base64", ""))
                img_bytes = base64.b64decode(b64) if b64 else b""
                frame = ScreenFrame(
                    image_bytes=img_bytes,
                    mime_type=str(data.get("mime_type", "image/jpeg")),
                    width=int(data.get("width", 1280)),
                    height=int(data.get("height", 800)),
                    logical_width=float(data.get("logical_width", 1440.0)),
                    logical_height=float(data.get("logical_height", 900.0)),
                    scale_factor=float(data.get("scale_factor", 2.0)),
                    active_app=str(data.get("active_app", "")),
                    active_bundle_id=str(data.get("active_bundle_id", "")),
                )
                accepted = engine.ingest_frame(frame, force=bool(data.get("force", False)))
                self._send_json({"ok": True, "accepted": accepted, "frame": frame.to_summary()})
                return

            if self.path == "/api/ax_tree":
                elements = data.get("elements", [])
                count = engine.ingest_ax_tree(elements if isinstance(elements, list) else [])
                self._send_json({"ok": True, "stored": count})
                return

            if self.path == "/api/voice/check":
                transcript = str(data.get("transcript", ""))
                decision = engine.decision_monitor.is_speech_for_me(transcript)
                self._send_json({"ok": True, "for_me": bool(decision.value), "reason": decision.reason})
                return

            if self.path == "/api/plan":
                goal = str(data.get("goal", "")).strip()
                if not goal:
                    self._send_json({"ok": False, "error": "Missing goal"}, status=400)
                    return
                mode = data.get("mode")
                events = engine.run_goal(goal, mode=str(mode) if mode else None)
                self._send_json(
                    {
                        "ok": True,
                        "goal": goal,
                        "mode": mode or engine.config.mode,
                        "events": [e.to_dict() for e in events],
                    }
                )
                return

            if self.path == "/api/plan/stream":
                goal = str(data.get("goal", "")).strip()
                if not goal:
                    self._send_json({"ok": False, "error": "Missing goal"}, status=400)
                    return
                mode = data.get("mode")
                self.send_response(200)
                self.send_header("Content-Type", "text/event-stream")
                self.send_header("Cache-Control", "no-cache")
                self.end_headers()
                for ev in engine.stream_goal(goal, mode=str(mode) if mode else None):
                    chunk = f"data: {json.dumps(ev.to_dict())}\n\n".encode("utf-8")
                    self.wfile.write(chunk)
                    self.wfile.flush()
                self.wfile.write(b"data: [DONE]\n\n")
                self.wfile.flush()
                return

            if self.path == "/api/abort":
                engine.emergency_stop.trigger()
                self._send_json({"ok": True, "aborted": True})
                return

            self._send_json({"ok": False, "error": "Not found"}, status=404)

    return AeroPilotHandler


def serve_forever(config: AeroPilotConfig | None = None) -> None:
    cfg = config or AeroPilotConfig()
    engine = AeroPilotEngine(config=cfg)
    server = ThreadingHTTPServer((cfg.host, cfg.port), make_handler(engine))
    print(f"AeroPilot Brain listening on {cfg.host}:{cfg.port} (provider={cfg.provider}, mode={cfg.mode})")
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        print("\nShutting down AeroPilot Brain...")
    finally:
        server.server_close()
