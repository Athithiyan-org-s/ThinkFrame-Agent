"""Pure project dependency response contracts shared by retained transports."""
from datetime import date, datetime
from typing import Literal
from uuid import UUID

from pydantic import BaseModel, ConfigDict, Field, model_validator


class _Record(BaseModel):
    model_config = ConfigDict(extra="forbid")


class BoardTask(_Record):
    id: UUID
    title: str = Field(min_length=1, max_length=200)
    assigned: UUID
    state: Literal["planned","active","done"]
    due: date | None = None
    dependencies: list[UUID] = Field(max_length=16)
    blocked_by: list[UUID] = Field(max_length=16)
    missing_dependencies: list[UUID] = Field(max_length=16)
    dependents: list[UUID] = Field(max_length=100)
    reopen_blocked_by: list[UUID] = Field(max_length=100)
    readiness: Literal["ready", "blocked"]
    dependency_reason: Literal["dependencies_incomplete", "dependency_unavailable", "dependency_cycle"] | None = None
    allowed_states: list[Literal["planned", "active", "done"]] = Field(max_length=3)
    can_edit_dependencies: bool = Field(strict=True)
    can_discard: bool = Field(strict=True)

    @model_validator(mode="after")
    def projection_identity(self):
        for values in (self.dependencies, self.blocked_by, self.missing_dependencies,
                       self.dependents, self.reopen_blocked_by):
            if values != sorted(set(values), key=str):
                raise ValueError("Invalid project dependency identities")
        if (self.id in self.dependencies or not set(self.blocked_by) <= set(self.dependencies)
                or not set(self.missing_dependencies) <= set(self.blocked_by)
                or (self.readiness == "ready") != (not self.blocked_by)
                or (self.dependency_reason is None) != (self.readiness == "ready")
                or len(set(self.allowed_states)) != len(self.allowed_states) or self.state in self.allowed_states):
            raise ValueError("Invalid project dependency projection")
        return self


class DependencyReceipt(_Record):
    id: UUID
    board: UUID
    task: UUID
    previous_revision: int = Field(strict=True, ge=1, le=2147483647)
    revision: int = Field(strict=True, ge=1, le=2147483647)
    dependencies: list[UUID] = Field(max_length=16)
    changed: bool = Field(strict=True)
    created_at: datetime

    @model_validator(mode="after")
    def receipt_identity(self):
        if (self.dependencies != sorted(set(self.dependencies), key=str)
                or self.task in self.dependencies
                or self.revision != self.previous_revision + int(self.changed)
                or self.created_at.tzinfo is None):
            raise ValueError("Invalid project dependency receipt")
        return self


