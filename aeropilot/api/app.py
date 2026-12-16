"""FastAPI + WebSocket authenticated API for AEROPILOT (Localhost & AWS EC2 Cloud Brain).

Supports:
  - REST endpoints for observation, tasks, actions, modes, routines, app-notes, AX elements, diagnostics, and privacy clearing
  - Legacy `/ws` JSON WebSocket bridge
  - Unified `/v1/session` protocol WebSocket supporting JSON envelopes + 13-byte binary media frames (`>BdI`)
  - Bearer token authentication & server-side Gemini key isolation
"""

from __future__ import annotations

import base64
import hmac
import json
import secrets
import struct
import time
import uuid
from typing import Any

from aeropilot import __version__
from aeropilot.brain.planner import AgentBrain
from aeropilot.config import AeroPilotConfig
from aeropilot.diagnostics.health import collect_health_report
from aeropilot.tasks.routines import RoutinePlan
from aeropilot.vision.capture import ScreenFrame

from pathlib import Path

try:
    from fastapi import Depends, FastAPI, Header, HTTPException, WebSocket, WebSocketDisconnect
    from fastapi.responses import FileResponse, HTMLResponse, RedirectResponse
    from pydantic import BaseModel, Field

    HAS_FASTAPI = True
except ImportError:
    HAS_FASTAPI = False


MEDIA_HEADER = struct.Struct(">BdI")

if HAS_FASTAPI:

    class ObserveRequest(BaseModel):
        question: str = "What applications are open and what am I working on?"

    class TaskRequest(BaseModel):
        goal: str = Field(..., min_length=1)
        mode: str | None = None
        approved: bool = False
        image_base64: str = ""
        active_app: str = ""
        logical_width: float = 1440.0
        logical_height: float = 900.0
        ax_elements: list[dict[str, Any]] = Field(default_factory=list)

    class ClipboardTransformRequest(BaseModel):
        op: str = Field(..., pattern="^(fix_grammar|summarize)$")
        text: str = Field(..., min_length=1, max_length=12000)

    class VisionLocateRequest(BaseModel):
        label: str = Field(..., min_length=1, max_length=200)
        image_base64: str = Field(..., min_length=10)
        active_app: str = ""
        context_hint: str = ""
        logical_width: float = 1440.0
        logical_height: float = 900.0

    class ActRequest(BaseModel):
        command: str = Field(..., min_length=1)
        mode: str | None = None
        approved: bool = False

    class ModeRequest(BaseModel):
        mode: str = Field(..., pattern="^(dry_run|background|drive|guide)$")

    class FrameRequest(BaseModel):
        image_base64: str = ""
        mime_type: str = "image/jpeg"
        width: int = 1280
        height: int = 800
        logical_width: float = 1440.0
        logical_height: float = 900.0
        origin_x: float = 0.0
        origin_y: float = 0.0
        scale_factor: float = 2.0
        display_id: int = 1
        active_app: str = ""
        active_bundle_id: str = ""
        force: bool = False

    class AXTreeRequest(BaseModel):
        app_name: str = ""
        frame_seq: int = 0
        elements: list[dict[str, Any]] = Field(default_factory=list)

    class RoutineRequest(BaseModel):
        name: str = Field(..., min_length=1, max_length=80)
        request: str = Field(..., min_length=1, max_length=512)
        target_app: str = ""
        steps: list[dict[str, Any]] = Field(default_factory=list)

    class AppNoteRequest(BaseModel):
        app_name: str = Field(..., min_length=1, max_length=120)
        note: str = Field(..., min_length=1, max_length=200)

    class MemoryRequest(BaseModel):
        text: str = Field(default="", max_length=2000)


def create_fastapi_app(
    brain: AgentBrain | None = None,
    auth_token: str | None = None,
):
    """Build and return the configured FastAPI application."""
    if not HAS_FASTAPI:
        raise RuntimeError(
            "FastAPI and Pydantic are not installed in this Python interpreter. "
            "Run scripts/install.sh to create .venv with FastAPI, Uvicorn, Pydantic, WebSockets, and google-genai."
        )

    active_brain = brain or AgentBrain(config=AeroPilotConfig(provider="gemini", mode="dry_run"))
    active_brain.controller.delegate_to_client = True
    token = auth_token if auth_token is not None else secrets.token_urlsafe(24)

    def verify_token(authorization: str | None = Header(default=None)) -> None:
        if not token:
            return
        if not authorization or not authorization.startswith("Bearer "):
            raise HTTPException(status_code=401, detail="Missing Bearer token")
        provided = authorization[7:].strip()
        if not hmac.compare_digest(provided, token):
            raise HTTPException(status_code=401, detail="Invalid Bearer token")

    app = FastAPI(title="AEROPILOT Cloud & Local Brain API", version=__version__)
    app.state.brain = active_brain
    app.state.auth_token = token

    web_index = Path(__file__).resolve().parent.parent / "web" / "index.html"
    repo_dist = Path(__file__).resolve().parent.parent.parent / "dist"

    @app.get("/", response_class=HTMLResponse)
    def landing_page() -> HTMLResponse:
        if web_index.exists():
            return HTMLResponse(web_index.read_text(encoding="utf-8"))
        return HTMLResponse("<h1>AEROPILOT Cloud Brain</h1><p>API Online. Visit <a href='/health'>/health</a>.</p>")

    @app.get("/download")
    def download_dmg():
        if repo_dist.exists():
            dmgs = sorted(repo_dist.glob("AeroPilot-*.dmg"), reverse=True)
            if dmgs:
                return FileResponse(path=str(dmgs[0]), filename=dmgs[0].name, media_type="application/x-apple-diskimage")
        return RedirectResponse(url="/#install")

    @app.get("/health")
    @app.get("/api/status")
    def health() -> dict[str, Any]:
        report = collect_health_report(
            provider=active_brain.config.provider,
            model=active_brain.config.resolved_model(),
            mode=active_brain.controller.mode.value,
            db_ok=active_brain.store.health_check(),
        )
        report["protocol_version"] = "1.0.0"
        report["ax_element_count"] = len(active_brain.latest_ax_tree)
        report["live_session_active"] = active_brain.live_session_active
        return report

    @app.get("/api/diagnostics", dependencies=[Depends(verify_token)])
    def diagnostics() -> dict[str, Any]:
        return {
            "ok": True,
            "health": health(),
            "recent_timings": active_brain.latest_timings[-25:],
            "routines_count": len(active_brain.routines.list_all()),
            "ax_elements": active_brain.latest_ax_tree[:30],
        }

    @app.post("/api/observe", dependencies=[Depends(verify_token)])
    def observe(req: ObserveRequest) -> dict[str, Any]:
        return active_brain.observe(question=req.question)

    @app.post("/api/frame", dependencies=[Depends(verify_token)])
    def ingest_frame(req: FrameRequest) -> dict[str, Any]:
        img_bytes = base64.b64decode(req.image_base64) if req.image_base64 else b""
        frame = ScreenFrame(
            image_bytes=img_bytes,
            mime_type=req.mime_type,
            width=req.width,
            height=req.height,
            logical_width=req.logical_width,
            logical_height=req.logical_height,
            origin_x=req.origin_x,
            origin_y=req.origin_y,
            scale_factor=req.scale_factor,
            display_id=req.display_id,
            active_app=req.active_app,
            active_bundle_id=req.active_bundle_id,
        )
        accepted = active_brain.ingest_frame(frame, force=req.force)
        return {"ok": True, "accepted": accepted, "frame": frame.to_summary()}

    @app.post("/api/ax", dependencies=[Depends(verify_token)])
    def ingest_ax(req: AXTreeRequest) -> dict[str, Any]:
        count = active_brain.ingest_ax_tree(req.elements, app_name=req.app_name, frame_seq=req.frame_seq)
        return {"ok": True, "count": count}

    @app.post("/api/tasks", dependencies=[Depends(verify_token)])
    def start_task(req: TaskRequest) -> dict[str, Any]:
        try:
            if req.image_base64:
                img_bytes = base64.b64decode(req.image_base64)
                frame = ScreenFrame(
                    image_bytes=img_bytes,
                    mime_type="image/jpeg",
                    logical_width=req.logical_width,
                    logical_height=req.logical_height,
                    active_app=req.active_app,
                )
                active_brain.ingest_frame(frame, force=True)
            if req.ax_elements:
                active_brain.ingest_ax_tree(req.ax_elements, app_name=req.active_app)
            task, stream = active_brain.stream_task(req.goal, mode=req.mode, approved=req.approved)
            results = [r.to_dict() for r in stream]
            return {"ok": True, "task": active_brain.tasks.get_task(task.task_id), "results": results}
        except Exception as exc:
            err_msg = str(exc) or exc.__class__.__name__
            return {
                "ok": False,
                "task": {
                    "task_id": "err_" + uuid.uuid4().hex[:8],
                    "goal": req.goal,
                    "mode": req.mode or active_brain.controller.mode.value,
                    "status": "failed",
                    "summary": f"AI provider error: {err_msg}",
                },
                "results": [],
                "error": err_msg,
            }

    @app.post("/api/vision/locate", dependencies=[Depends(verify_token)])
    def vision_locate(req: VisionLocateRequest) -> dict[str, Any]:
        try:
            img_bytes = base64.b64decode(req.image_base64)
            frame = ScreenFrame(
                image_bytes=img_bytes,
                mime_type="image/jpeg",
                logical_width=req.logical_width,
                logical_height=req.logical_height,
                active_app=req.active_app,
            )
            if hasattr(active_brain.provider, "locate_element"):
                res = active_brain.provider.locate_element(req.label, frame, context_hint=req.context_hint)
            else:
                res = {"found": False, "x": 0.0, "y": 0.0, "label": req.label}
            found = bool(res.get("found", False))
            nx = max(0.0, min(1000.0, float(res.get("x", 0.0))))
            ny = max(0.0, min(1000.0, float(res.get("y", 0.0))))
            px = round((nx / 1000.0) * req.logical_width, 2)
            py = round((ny / 1000.0) * req.logical_height, 2)
            return {"ok": True, "found": found, "screen_point": [px, py], "norm": [nx, ny], "label": res.get("label", req.label)}
        except Exception as exc:
            return {"ok": False, "found": False, "error": str(exc)}

    @app.post("/api/clipboard/transform", dependencies=[Depends(verify_token)])
    def transform_clipboard(req: ClipboardTransformRequest) -> dict[str, Any]:
        try:
            instruction = (
                "Fix all grammar, spelling, punctuation, and clarity issues while preserving meaning."
                if req.op == "fix_grammar"
                else "Summarize the following text clearly in 2-3 concise spoken-friendly sentences."
            )
            transformed = active_brain.provider.transform_text(instruction, req.text)
            return {"ok": True, "result": transformed}
        except Exception as exc:
            return {"ok": False, "error": str(exc), "result": req.text}

    @app.get("/api/tasks", dependencies=[Depends(verify_token)])
    def list_tasks(limit: int = 25) -> dict[str, Any]:
        return {"ok": True, "tasks": active_brain.tasks.list_tasks(limit=limit)}

    @app.get("/api/tasks/{task_id}", dependencies=[Depends(verify_token)])
    def get_task(task_id: str) -> dict[str, Any]:
        task = active_brain.tasks.get_task(task_id)
        if task is None:
            raise HTTPException(status_code=404, detail="Task not found")
        return {"ok": True, "task": task}

    @app.post("/api/tasks/{task_id}/cancel", dependencies=[Depends(verify_token)])
    def cancel_task(task_id: str) -> dict[str, Any]:
        ok = active_brain.tasks.cancel_task(task_id)
        return {"ok": ok, "task_id": task_id}

    @app.post("/api/act", dependencies=[Depends(verify_token)])
    def act(req: ActRequest) -> dict[str, Any]:
        return active_brain.execute_single_action(req.command, mode=req.mode, approved=req.approved)

    @app.post("/api/mode", dependencies=[Depends(verify_token)])
    def set_mode(req: ModeRequest) -> dict[str, Any]:
        return {"ok": True, "mode": active_brain.set_mode(req.mode)}

    @app.post("/api/stop", dependencies=[Depends(verify_token)])
    def emergency_stop() -> dict[str, Any]:
        return active_brain.emergency_stop()

    @app.get("/api/routines", dependencies=[Depends(verify_token)])
    def list_routines() -> dict[str, Any]:
        return {"ok": True, "routines": active_brain.routines.list_all()}

    @app.post("/api/routines", dependencies=[Depends(verify_token)])
    def save_routine(req: RoutineRequest) -> dict[str, Any]:
        active_brain.store.save_routine(req.name, req.request, req.target_app, req.steps)
        active_brain.routines.upsert(RoutinePlan.from_dict(req.model_dump()))
        return {"ok": True, "name": req.name}

    @app.delete("/api/routines/{name}", dependencies=[Depends(verify_token)])
    def delete_routine(name: str) -> dict[str, Any]:
        active_brain.store.delete_routine(name)
        removed = active_brain.routines.remove(name)
        return {"ok": removed, "name": name}

    @app.get("/api/app-notes", dependencies=[Depends(verify_token)])
    def list_app_notes(app_name: str | None = None) -> dict[str, Any]:
        return {"ok": True, "notes": active_brain.store.get_app_notes(app_name)}

    @app.post("/api/app-notes", dependencies=[Depends(verify_token)])
    def add_app_note(req: AppNoteRequest) -> dict[str, Any]:
        row_id = active_brain.store.add_app_note(req.app_name, req.note)
        return {"ok": True, "id": row_id}

    @app.post("/api/memory", dependencies=[Depends(verify_token)])
    def update_memory(req: MemoryRequest) -> dict[str, Any]:
        active_brain.set_memory(req.text)
        return {"ok": True, "length": len(active_brain.user_memory)}

    @app.delete("/api/history", dependencies=[Depends(verify_token)])
    def clear_history() -> dict[str, Any]:
        deleted = active_brain.store.clear_history()
        return {"ok": True, "deleted_rows": deleted}

    def _ws_auth_ok(ws: WebSocket) -> bool:
        if not token:
            return True
        provided = ws.query_params.get("token", "")
        if not provided:
            auth = ws.headers.get("authorization", "")
            if auth.startswith("Bearer "):
                provided = auth[7:].strip()
        return bool(provided) and hmac.compare_digest(provided, token)

    @app.websocket("/ws")
    async def websocket_bridge(ws: WebSocket) -> None:
        if not _ws_auth_ok(ws):
            await ws.close(code=4401)
            return
        await ws.accept()
        try:
            while True:
                msg = await ws.receive_json()
                kind = msg.get("type", "")
                if kind == "ping":
                    await ws.send_json({"type": "pong", "ts": time.time()})
                elif kind == "observe":
                    await ws.send_json({"type": "observation", "data": active_brain.observe(msg.get("question", ""))})
                elif kind == "stop":
                    await ws.send_json({"type": "stopped", "data": active_brain.emergency_stop()})
                elif kind == "task":
                    goal = str(msg.get("goal", ""))
                    mode = msg.get("mode")
                    task, stream = active_brain.stream_task(goal, mode=mode)
                    await ws.send_json({"type": "task_started", "task_id": task.task_id})
                    for res in stream:
                        await ws.send_json({"type": "step", "task_id": task.task_id, "result": res.to_dict()})
                    await ws.send_json({"type": "task_done", "task": active_brain.tasks.get_task(task.task_id)})
        except WebSocketDisconnect:
            return

    @app.websocket("/v1/session")
    async def v1_session_bridge(ws: WebSocket) -> None:
        """Unified v1 protocol endpoint supporting JSON envelopes and binary >BdI media frames."""
        if not _ws_auth_ok(ws):
            await ws.close(code=4401)
            return
        await ws.accept()
        session_id = "ap_" + uuid.uuid4().hex[:12]

        async def emit(ev_type: str, data: dict[str, Any]) -> None:
            await ws.send_json(
                {
                    "type": ev_type,
                    "id": "evt_" + uuid.uuid4().hex[:10],
                    "session": session_id,
                    "ts": round(active_brain.clock.now(), 4),
                    "data": data,
                }
            )

        try:
            while True:
                raw = await ws.receive()
                if raw.get("bytes"):
                    blob: bytes = raw["bytes"]
                    if len(blob) >= MEDIA_HEADER.size:
                        kind, _ts, seq = MEDIA_HEADER.unpack_from(blob, 0)
                        payload = blob[MEDIA_HEADER.size:]
                        if kind == 1:
                            frame = ScreenFrame(image_bytes=payload, mime_type="image/jpeg")
                            active_brain.ingest_frame(frame, force=True)
                    continue
                text_data = raw.get("text")
                if not text_data:
                    continue
                env = json.loads(text_data)
                ev_type = str(env.get("type", ""))
                d = env.get("data") or {}

                if ev_type == "ping":
                    await emit("pong", {"ts": time.time()})
                elif ev_type == "session.create":
                    mode = str(d.get("mode", "dry_run")).replace("-", "_")
                    if mode in ("dry_run", "background", "drive", "guide"):
                        active_brain.set_mode(mode)
                    active_brain.start_observation()
                    await emit(
                        "session.created",
                        {
                            "session": session_id,
                            "brain": f"aeropilot/{__version__}",
                            "provider": active_brain.config.provider,
                            "model": active_brain.config.resolved_model(),
                            "mode": active_brain.controller.mode.value,
                            "routines": True,
                        },
                    )
                    await emit("computer.label.updated", {"label": "Listening"})
                elif ev_type == "ax.elements":
                    count = active_brain.ingest_ax_tree(
                        d.get("elements") or [],
                        app_name=str(d.get("app", "")),
                        frame_seq=int(d.get("frame_seq", 0)),
                    )
                    await emit("computer.label.updated", {"label": "Observing", "detail": f"{count} elements"})
                elif ev_type == "memory.set":
                    active_brain.set_memory(str(d.get("text", "")))
                elif ev_type == "draw.event":
                    active_brain.handle_draw_event(
                        str(d.get("kind", "cleared")),
                        ids=d.get("ids"),
                        by=str(d.get("by", "user")),
                    )
                elif ev_type == "live.start":
                    active_brain.live_session_active = True
                    await emit(
                        "live.state",
                        {"on": True, "provider": active_brain.config.provider, "fps": 1, "audio_rate": 24000},
                    )
                elif ev_type == "live.stop":
                    active_brain.live_session_active = False
                    await emit("live.state", {"on": False, "provider": active_brain.config.provider})
                elif ev_type == "computer.input.nack":
                    active_brain.emergency_stop()
                    await emit("computer.label.updated", {"label": "Paused"})
                elif ev_type == "input.text.append":
                    goal = str(d.get("text", "")).strip()
                    if not goal:
                        await emit("error", {"code": "empty", "message": "Empty command"})
                        continue
                    await emit("computer.label.updated", {"label": "Thinking"})
                    task, stream = active_brain.stream_task(goal, mode=active_brain.controller.mode.value)
                    await emit("task.updated", {"task_id": task.task_id, "state": "active", "title": goal})
                    for res in stream:
                        await emit("computer.commands", {"cmds": [{"cmd_id": task.task_id, "line": res.command.raw_line, "status": res.status}]})
                        if active_brain.latest_timings:
                            await emit("clock.report", active_brain.latest_timings[-1])
                    final = active_brain.tasks.get_task(task.task_id) or {}
                    await emit(
                        "task.updated",
                        {
                            "task_id": task.task_id,
                            "state": final.get("status", "done"),
                            "title": goal,
                            "notes": [final.get("summary", "")],
                        },
                    )
                    await emit("computer.label.updated", {"label": "Listening"})
        except WebSocketDisconnect:
            return

    return app
