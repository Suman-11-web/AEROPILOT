"""Multi-step TaskManager with persistent SQLite history, progress tracking, and cancellation."""

from __future__ import annotations

from dataclasses import dataclass, field
import threading
import time
from typing import Any
import uuid

from aeropilot.brain.schemas import TaskState
from aeropilot.storage.sqlite_store import SQLiteStore


@dataclass
class TaskRecord:
    task_id: str
    goal: str
    mode: str
    provider: str
    model: str
    state: TaskState = TaskState.PENDING
    progress: float = 0.0
    steps_completed: int = 0
    summary: str = ""
    error: str = ""
    created_at: float = field(default_factory=time.time)
    updated_at: float = field(default_factory=time.time)

    def to_dict(self) -> dict[str, Any]:
        return {
            "task_id": self.task_id,
            "goal": self.goal,
            "mode": self.mode,
            "provider": self.provider,
            "model": self.model,
            "state": self.state.value,
            "progress": round(self.progress, 2),
            "steps_completed": self.steps_completed,
            "summary": self.summary,
            "error": self.error,
            "created_at": self.created_at,
            "updated_at": self.updated_at,
        }


class TaskManager:
    """Tracks multi-step tasks across lifecycle states with instant cancellation & SQLite backup."""

    def __init__(self, store: SQLiteStore | None = None) -> None:
        self.store = store or SQLiteStore(":memory:")
        self._tasks: dict[str, TaskRecord] = {}
        self._cancel_flags: dict[str, threading.Event] = {}
        self._lock = threading.Lock()

    def create_task(self, goal: str, mode: str, provider: str, model: str) -> TaskRecord:
        task_id = f"task_{uuid.uuid4().hex[:10]}"
        rec = TaskRecord(task_id=task_id, goal=goal, mode=mode, provider=provider, model=model)
        with self._lock:
            self._tasks[task_id] = rec
            self._cancel_flags[task_id] = threading.Event()
        self.store.upsert_task(task_id, goal, mode, rec.state.value, provider, model)
        return rec

    def update_state(
        self,
        task_id: str,
        state: TaskState,
        progress: float | None = None,
        steps_completed: int | None = None,
        summary: str | None = None,
        error: str | None = None,
    ) -> TaskRecord | None:
        with self._lock:
            rec = self._tasks.get(task_id)
            if rec is None:
                return None
            rec.state = state
            if progress is not None:
                rec.progress = max(0.0, min(1.0, progress))
            if steps_completed is not None:
                rec.steps_completed = steps_completed
            if summary is not None:
                rec.summary = summary
            if error is not None:
                rec.error = error
            rec.updated_at = time.time()
        self.store.upsert_task(
            rec.task_id,
            rec.goal,
            rec.mode,
            rec.state.value,
            rec.provider,
            rec.model,
            summary=rec.summary,
            error=rec.error,
        )
        return rec

    def cancel_task(self, task_id: str) -> bool:
        with self._lock:
            flag = self._cancel_flags.get(task_id)
            rec = self._tasks.get(task_id)
            if flag is None or rec is None:
                return False
            flag.set()
            if rec.state in (TaskState.PENDING, TaskState.RUNNING, TaskState.PAUSED):
                rec.state = TaskState.CANCELLED
                rec.summary = "Cancelled by user"
                rec.updated_at = time.time()
                self.store.upsert_task(
                    rec.task_id,
                    rec.goal,
                    rec.mode,
                    rec.state.value,
                    rec.provider,
                    rec.model,
                    summary=rec.summary,
                )
            return True

    def cancel_all_active(self) -> list[str]:
        cancelled: list[str] = []
        with self._lock:
            active_ids = [
                tid
                for tid, rec in self._tasks.items()
                if rec.state in (TaskState.PENDING, TaskState.RUNNING, TaskState.PAUSED)
            ]
        for tid in active_ids:
            if self.cancel_task(tid):
                cancelled.append(tid)
        return cancelled

    def is_cancelled(self, task_id: str) -> bool:
        with self._lock:
            flag = self._cancel_flags.get(task_id)
            return flag.is_set() if flag is not None else False

    def get_task(self, task_id: str) -> dict[str, Any] | None:
        with self._lock:
            rec = self._tasks.get(task_id)
        stored = self.store.get_task(task_id)
        if rec is None:
            return stored
        data = rec.to_dict()
        if stored and "actions" in stored:
            data["actions"] = stored["actions"]
        return data

    def list_tasks(self, limit: int = 50) -> list[dict[str, Any]]:
        return self.store.list_tasks(limit=limit)
