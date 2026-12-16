"""Structured action plan, screen analysis, and execution mode schemas."""

from __future__ import annotations

from dataclasses import dataclass, field
from enum import Enum
from typing import Any


class ExecutionMode(str, Enum):
    DRY_RUN = "dry_run"
    BACKGROUND = "background"
    DRIVE = "drive"
    GUIDE = "guide"


class TaskState(str, Enum):
    PENDING = "pending"
    RUNNING = "running"
    PAUSED = "paused"
    COMPLETED = "completed"
    FAILED = "failed"
    CANCELLED = "cancelled"


@dataclass
class ActionStep:
    step_index: int
    action_type: str
    params: dict[str, Any] = field(default_factory=dict)
    rationale: str = ""
    confidence: float = 0.9
    requires_confirmation: bool = False
    raw_dsl: str = ""

    def to_dict(self) -> dict[str, Any]:
        return {
            "step_index": self.step_index,
            "action_type": self.action_type,
            "params": dict(self.params),
            "rationale": self.rationale,
            "confidence": self.confidence,
            "requires_confirmation": self.requires_confirmation,
            "raw_dsl": self.raw_dsl,
        }


@dataclass
class ScreenAnalysis:
    summary: str
    visible_apps: list[str] = field(default_factory=list)
    active_task_guess: str = ""
    confidence: float = 0.85
    needs_clarification: bool = False
    clarification_question: str = ""

    def to_dict(self) -> dict[str, Any]:
        return {
            "summary": self.summary,
            "visible_apps": list(self.visible_apps),
            "active_task_guess": self.active_task_guess,
            "confidence": self.confidence,
            "needs_clarification": self.needs_clarification,
            "clarification_question": self.clarification_question,
        }


@dataclass
class TaskPlan:
    goal: str
    explanation: str
    steps: list[ActionStep] = field(default_factory=list)
    needs_clarification: bool = False
    clarification_question: str = ""

    def to_dict(self) -> dict[str, Any]:
        return {
            "goal": self.goal,
            "explanation": self.explanation,
            "steps": [s.to_dict() for s in self.steps],
            "needs_clarification": self.needs_clarification,
            "clarification_question": self.clarification_question,
        }
