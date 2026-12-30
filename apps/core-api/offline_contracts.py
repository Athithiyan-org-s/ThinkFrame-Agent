"""Strict offline conversation contracts and explicit disposable-only guard."""
import os
from typing import Annotated, Literal
from uuid import UUID
from datetime import datetime

from pydantic import BaseModel, ConfigDict, Field, field_validator, model_validator

FixtureModel = Literal["fixture/alpha", "fixture/beta", "fixture/slow"]
RunState = Literal["queued", "running", "succeeded", "failed", "cancelled", "reconciliation_required"]
FIXTURE_MODELS = frozenset(("fixture/alpha", "fixture/beta", "fixture/slow"))
TERMINAL = {"succeeded", "failed", "cancelled", "reconciliation_required"}


def offline_enabled() -> bool:
    return (os.getenv("PYTHON_OFFLINE_EXECUTION_ENABLED") == "true"
            and os.getenv("RUNNER_ENVIRONMENT") == "github-hosted"
            and os.getenv("SUPABASE_URL", "").rstrip("/") in
            {"http://127.0.0.1:55433", "http://localhost:55433"})


class StrictRecord(BaseModel):
    model_config = ConfigDict(extra="forbid", frozen=True)


class ThreadCreate(StrictRecord):
    workspace_id: UUID
    id: UUID
    title: str = Field(min_length=1, max_length=120)


class Thread(StrictRecord):
    id: UUID
    workspace_id: UUID
    title: str
    created_at: datetime


class RunCreate(StrictRecord):
    workspace_id: UUID
    id: UUID
    thread_id: UUID | None = None
    prompt: str = Field(min_length=1, max_length=4000, repr=False)
    models: list[FixtureModel] = Field(min_length=1, max_length=3)
    regenerate_id: UUID | None = None

    @model_validator(mode="after")
    def bounds(self):
        if (not self.prompt.strip() or len(self.prompt.encode()) > 4000 or len(set(self.models)) != len(self.models)
                or (self.thread_id is not None and len(self.models) != 1)
                or (self.thread_id is None and (len(self.models) < 2 or self.regenerate_id is not None))):
            raise ValueError("Invalid synthetic request")
        return self


class CancelRequest(StrictRecord):
    workspace_id: UUID
    model: FixtureModel | None = None


class Delta(StrictRecord):
    sequence: int = Field(ge=1, le=128)
    text: str = Field(min_length=1, max_length=512, repr=False)


class FixtureUsage(StrictRecord):
    input_units: int = Field(ge=0, le=65536)
    output_units: int = Field(ge=0, le=8192)
    total_units: int = Field(ge=0, le=73728)
    cost_status: Literal["not_applicable_synthetic"]

    @model_validator(mode="after")
    def totals(self):
        if self.input_units + self.output_units != self.total_units:
            raise ValueError("Invalid synthetic usage")
        return self


class Lane(StrictRecord):
    model_id: FixtureModel
    text: str | None = Field(max_length=8192, repr=False)
    error_code: str | None = Field(pattern=r"^[A-Z][A-Z0-9_]{0,63}$")
    usage: FixtureUsage | None

    @model_validator(mode="after")
    def outcome(self):
        if (self.text is None) != (self.error_code is not None) or (self.text is None and self.usage is not None):
            raise ValueError("Invalid lane outcome")
        return self


class Result(StrictRecord):
    lanes: list[Lane] = Field(min_length=1, max_length=3)


class Run(StrictRecord):
    id: UUID
    workspace_id: UUID
    thread_id: UUID | None
    kind: Literal["chat_response", "comparison"]
    prompt: str = Field(max_length=4000, repr=False)
    models: list[FixtureModel] = Field(min_length=1, max_length=3)
    regenerate_id: UUID | None
    created_at: datetime
    state: RunState
    attempt: int = Field(ge=0, le=5)
    cancel_requested: bool
    result: Result | None
    error_code: str | None = Field(pattern=r"^[A-Z][A-Z0-9_]{0,63}$")
    deltas: list[Delta] = Field(max_length=128, repr=False)
    cancelled_models: list[FixtureModel] = Field(max_length=3)

    @model_validator(mode="after")
    def shape(self):
        if (len(set(self.models)) != len(self.models)
                or not set(self.cancelled_models) <= set(self.models)
                or (self.kind == "chat_response" and (self.thread_id is None or len(self.models) != 1 or self.cancelled_models))
                or (self.kind == "comparison" and (self.thread_id is not None or len(self.models) < 2 or self.deltas))
                or (self.result is not None and [x.model_id for x in self.result.lanes] != self.models)
                or (self.state == "succeeded") != (self.result is not None)
                or [d.sequence for d in self.deltas] != list(range(1,len(self.deltas)+1))):
            raise ValueError("Invalid run")
        return self


class CancelResult(StrictRecord):
    status: Literal["CANCEL_REQUESTED", "CANCELLED", "SUCCEEDED", "FAILED", "RECONCILIATION_REQUIRED"]


# Compatibility commands for the retained browser client. The original
# resource models and versioned endpoints remain available.
class ListThreadsCommand(StrictRecord):
    operation: Literal["threads"]
    workspace_id: UUID


class CreateThreadCommand(ThreadCreate):
    operation: Literal["create_thread"]

    @field_validator("title", mode="before")
    @classmethod
    def trim_title(cls, value):
        return value.strip() if isinstance(value, str) else value


class ListRunsCommand(StrictRecord):
    operation: Literal["runs"]
    workspace_id: UUID
    thread_id: UUID | None


class SubmitRunCommand(RunCreate):
    operation: Literal["submit"]
    thread_id: UUID | None
    regenerate_id: UUID | None


class ReadRunCommand(StrictRecord):
    operation: Literal["read"]
    workspace_id: UUID
    id: UUID


class CancelRunCommand(CancelRequest):
    operation: Literal["cancel"]
    id: UUID
    model: FixtureModel | None


OfflineCommand = Annotated[
    ListThreadsCommand | CreateThreadCommand | ListRunsCommand |
    SubmitRunCommand | ReadRunCommand | CancelRunCommand,
    Field(discriminator="operation"),
]
