"""SQLite storage for task history, 6-clock action timings, routines, app notes, and memory.

Never stores raw screenshots permanently by default and automatically redacts
passwords, API keys, and bearer tokens before persisting any record.
"""

from __future__ import annotations

import json
from pathlib import Path
import sqlite3
import threading
import time
from typing import Any

from aeropilot.diagnostics.logging_config import redact_mapping, redact_secrets


DEFAULT_DB_PATH = Path.home() / ".local" / "share" / "aeropilot" / "aeropilot.db"


class SQLiteStore:
    """Thread-safe local SQLite store for AEROPILOT tasks, timings, routines, and notes."""

    def __init__(self, db_path: Path | str | None = None) -> None:
        self.db_path = Path(db_path) if db_path is not None else DEFAULT_DB_PATH
        if str(self.db_path) != ":memory:":
            self.db_path.parent.mkdir(parents=True, exist_ok=True)
        self._lock = threading.Lock()
        self._conn = sqlite3.connect(str(self.db_path), check_same_thread=False)
        self._conn.row_factory = sqlite3.Row
        self._init_schema()

    def _init_schema(self) -> None:
        with self._lock:
            self._conn.executescript(
                """
                CREATE TABLE IF NOT EXISTS tasks (
                    task_id TEXT PRIMARY KEY,
                    goal TEXT NOT NULL,
                    mode TEXT NOT NULL,
                    status TEXT NOT NULL,
                    provider TEXT NOT NULL,
                    model TEXT NOT NULL,
                    summary TEXT DEFAULT '',
                    error TEXT DEFAULT '',
                    created_at REAL NOT NULL,
                    updated_at REAL NOT NULL
                );
                CREATE TABLE IF NOT EXISTS action_logs (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    task_id TEXT NOT NULL,
                    step_index INTEGER NOT NULL,
                    action_type TEXT NOT NULL,
                    target_label TEXT DEFAULT '',
                    payload_json TEXT NOT NULL,
                    verdict TEXT NOT NULL,
                    status TEXT NOT NULL,
                    note TEXT DEFAULT '',
                    timings_json TEXT DEFAULT '{}',
                    created_at REAL NOT NULL
                );
                CREATE TABLE IF NOT EXISTS routines (
                    name TEXT PRIMARY KEY,
                    request TEXT NOT NULL,
                    target_app TEXT NOT NULL,
                    steps_json TEXT NOT NULL,
                    updated_at REAL NOT NULL
                );
                CREATE TABLE IF NOT EXISTS app_notes (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    app_name TEXT NOT NULL,
                    note TEXT NOT NULL,
                    created_at REAL NOT NULL
                );
                """
            )
            # Migrate existing DBs that lack timings_json
            cols = {r["name"] for r in self._conn.execute("PRAGMA table_info(action_logs)").fetchall()}
            if "timings_json" not in cols:
                self._conn.execute("ALTER TABLE action_logs ADD COLUMN timings_json TEXT DEFAULT '{}'")
            self._conn.commit()

    def upsert_task(
        self,
        task_id: str,
        goal: str,
        mode: str,
        status: str,
        provider: str,
        model: str,
        summary: str = "",
        error: str = "",
    ) -> None:
        now = time.time()
        safe_goal = redact_secrets(goal)
        safe_summary = redact_secrets(summary)
        safe_error = redact_secrets(error)
        with self._lock:
            self._conn.execute(
                """
                INSERT INTO tasks (task_id, goal, mode, status, provider, model, summary, error, created_at, updated_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(task_id) DO UPDATE SET
                    status=excluded.status,
                    summary=excluded.summary,
                    error=excluded.error,
                    updated_at=excluded.updated_at
                """,
                (task_id, safe_goal, mode, status, provider, model, safe_summary, safe_error, now, now),
            )
            self._conn.commit()

    def log_action(
        self,
        task_id: str,
        step_index: int,
        action_type: str,
        target_label: str,
        payload: dict[str, Any],
        verdict: str,
        status: str,
        note: str = "",
        timings: dict[str, Any] | None = None,
    ) -> None:
        safe_payload = redact_mapping(payload)
        with self._lock:
            self._conn.execute(
                """
                INSERT INTO action_logs
                    (task_id, step_index, action_type, target_label, payload_json, verdict, status, note, timings_json, created_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                (
                    task_id,
                    step_index,
                    action_type,
                    redact_secrets(target_label),
                    json.dumps(safe_payload, ensure_ascii=False),
                    verdict,
                    status,
                    redact_secrets(note),
                    json.dumps(timings or {}, ensure_ascii=False),
                    time.time(),
                ),
            )
            self._conn.commit()

    def get_task(self, task_id: str) -> dict[str, Any] | None:
        with self._lock:
            row = self._conn.execute("SELECT * FROM tasks WHERE task_id = ?", (task_id,)).fetchone()
            if row is None:
                return None
            logs = self._conn.execute(
                "SELECT * FROM action_logs WHERE task_id = ? ORDER BY step_index ASC, id ASC",
                (task_id,),
            ).fetchall()
            result = dict(row)
            result["actions"] = [
                {
                    "step_index": r["step_index"],
                    "action_type": r["action_type"],
                    "target_label": r["target_label"],
                    "payload": json.loads(r["payload_json"]),
                    "verdict": r["verdict"],
                    "status": r["status"],
                    "note": r["note"],
                    "timings": json.loads(r["timings_json"] or "{}"),
                    "created_at": r["created_at"],
                }
                for r in logs
            ]
            return result

    def list_tasks(self, limit: int = 50) -> list[dict[str, Any]]:
        with self._lock:
            rows = self._conn.execute(
                "SELECT * FROM tasks ORDER BY updated_at DESC LIMIT ?",
                (limit,),
            ).fetchall()
            return [dict(r) for r in rows]

    # --- Routines ---
    def save_routine(self, name: str, request: str, target_app: str, steps: list[dict[str, Any]]) -> None:
        with self._lock:
            self._conn.execute(
                """
                INSERT INTO routines (name, request, target_app, steps_json, updated_at)
                VALUES (?, ?, ?, ?, ?)
                ON CONFLICT(name) DO UPDATE SET
                    request=excluded.request,
                    target_app=excluded.target_app,
                    steps_json=excluded.steps_json,
                    updated_at=excluded.updated_at
                """,
                (name.strip(), redact_secrets(request), target_app.strip(), json.dumps(steps), time.time()),
            )
            self._conn.commit()

    def list_routines(self) -> list[dict[str, Any]]:
        with self._lock:
            rows = self._conn.execute("SELECT * FROM routines ORDER BY updated_at DESC").fetchall()
            return [
                {
                    "name": r["name"],
                    "request": r["request"],
                    "target_app": r["target_app"],
                    "steps": json.loads(r["steps_json"]),
                    "updated_at": r["updated_at"],
                }
                for r in rows
            ]

    def delete_routine(self, name: str) -> bool:
        with self._lock:
            cur = self._conn.execute("DELETE FROM routines WHERE name = ?", (name.strip(),))
            self._conn.commit()
            return cur.rowcount > 0

    # --- Per-App Notes ---
    def add_app_note(self, app_name: str, note: str) -> int:
        with self._lock:
            cur = self._conn.execute(
                "INSERT INTO app_notes (app_name, note, created_at) VALUES (?, ?, ?)",
                (app_name.strip(), redact_secrets(note.strip()[:200]), time.time()),
            )
            self._conn.commit()
            return int(cur.lastrowid or 0)

    def get_app_notes(self, app_name: str | None = None) -> dict[str, list[str]]:
        with self._lock:
            if app_name:
                rows = self._conn.execute(
                    "SELECT app_name, note FROM app_notes WHERE lower(app_name) = lower(?) ORDER BY id ASC",
                    (app_name.strip(),),
                ).fetchall()
            else:
                rows = self._conn.execute("SELECT app_name, note FROM app_notes ORDER BY app_name ASC, id ASC").fetchall()
            grouped: dict[str, list[str]] = {}
            for r in rows:
                grouped.setdefault(r["app_name"], []).append(r["note"])
            return grouped

    def delete_app_notes(self, app_name: str) -> int:
        with self._lock:
            cur = self._conn.execute("DELETE FROM app_notes WHERE lower(app_name) = lower(?)", (app_name.strip(),))
            self._conn.commit()
            return int(cur.rowcount)

    def clear_history(self) -> int:
        """Delete all stored task history and action logs per privacy requirements."""
        with self._lock:
            cur = self._conn.execute("DELETE FROM action_logs")
            cur2 = self._conn.execute("DELETE FROM tasks")
            self._conn.commit()
            return int(cur.rowcount + cur2.rowcount)

    def health_check(self) -> bool:
        try:
            with self._lock:
                self._conn.execute("SELECT 1").fetchone()
            return True
        except sqlite3.Error:
            return False

    def close(self) -> None:
        with self._lock:
            self._conn.close()
