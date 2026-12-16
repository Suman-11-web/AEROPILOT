"""Recordable routines and per-app user notes for AEROPILOT.

Routines let users save verified multi-step workflows (press/focus/type/plan)
and replay them deterministically through the SafetyEngine. Per-app notes
supply scoped instructions only when that specific app is active.
"""

from __future__ import annotations

from dataclasses import dataclass, field
import re
from typing import Any


@dataclass(frozen=True)
class RoutineStep:
    action: str  # press | focus | type | plan
    role: str = ""
    label: str = ""
    text: str = ""

    def to_dict(self) -> dict[str, Any]:
        out: dict[str, Any] = {"action": self.action}
        if self.role:
            out["role"] = self.role
        if self.label:
            out["label"] = self.label
        if self.text:
            out["text"] = self.text
        return out

    @classmethod
    def from_dict(cls, data: dict[str, Any]) -> RoutineStep:
        return cls(
            action=str(data.get("action", "plan")),
            role=str(data.get("role", "")),
            label=str(data.get("label", "")),
            text=str(data.get("text", "")),
        )


@dataclass
class RoutinePlan:
    name: str
    request: str
    target_app: str
    steps: list[RoutineStep] = field(default_factory=list)

    def to_dict(self) -> dict[str, Any]:
        return {
            "name": self.name,
            "request": self.request,
            "target_app": self.target_app,
            "steps": [s.to_dict() for s in self.steps],
        }

    @classmethod
    def from_dict(cls, data: dict[str, Any]) -> RoutinePlan:
        return cls(
            name=str(data.get("name", "")).strip(),
            request=str(data.get("request", "")).strip(),
            target_app=str(data.get("target_app", "")).strip(),
            steps=[RoutineStep.from_dict(s) for s in data.get("steps", []) if isinstance(s, dict)],
        )


def _norm_name(text: str) -> str:
    return re.sub(r"\s+", " ", text.strip().lower())


class RoutineCatalog:
    """In-session catalog of user-approved routines."""

    def __init__(self) -> None:
        self._routines: dict[str, RoutinePlan] = {}

    def set_all(self, plans: list[RoutinePlan]) -> int:
        self._routines.clear()
        for p in plans[:32]:
            if p.name and p.steps:
                self._routines[_norm_name(p.name)] = p
        return len(self._routines)

    def upsert(self, plan: RoutinePlan) -> None:
        if plan.name and plan.steps:
            self._routines[_norm_name(plan.name)] = plan

    def remove(self, name: str) -> bool:
        return self._routines.pop(_norm_name(name), None) is not None

    def list_all(self) -> list[dict[str, Any]]:
        return [p.to_dict() for p in self._routines.values()]

    def match(self, text: str, *, exact: bool = False) -> RoutinePlan | None:
        key = _norm_name(text)
        if key in self._routines:
            return self._routines[key]
        if exact:
            return None
        for prefix in ("run ", "execute ", "replay "):
            if key.startswith(prefix):
                sub = key[len(prefix):].strip()
                if sub in self._routines:
                    return self._routines[sub]
        return None
