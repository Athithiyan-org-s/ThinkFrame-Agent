"""Python service contracts for request identity, envelopes and maintenance.

Browser/client-specific generated TypeScript contracts may remain under
ADR-010. These models own the backend response invariants.
"""

import re
from typing import Annotated, Literal
from uuid import uuid4

from fastapi.responses import JSONResponse
from pydantic import BaseModel, ConfigDict, Field, model_validator

REQUEST_ID = re.compile(r"[A-Za-z0-9._-]{1,128}")
Count = Annotated[int, Field(strict=True, ge=0, le=100)]
AvatarCount = Annotated[int, Field(strict=True, ge=0, le=20)]


def request_id_for(value: str | None) -> str:
    return value if value and REQUEST_ID.fullmatch(value) else str(uuid4())


def success(data: object, request_id: str, status: int = 200) -> JSONResponse:
    return JSONResponse(
        {"data": data, "requestId": request_id}, status_code=status,
        headers={"X-Request-ID": request_id, "Cache-Control": "no-store"},
    )


def failure(code: str, message: str, status: int, request_id: str) -> JSONResponse:
    return JSONResponse(
        {"error": {"code": code, "message": message, "requestId": request_id}},
        status_code=status,
        headers={"X-Request-ID": request_id, "Cache-Control": "no-store"},
    )


class RecoveryReport(BaseModel):
    model_config = ConfigDict(strict=True, extra="forbid")
    expired: Count
    ambiguous: Count
    skipped: Count
    replayed: Literal[0]

    @model_validator(mode="after")
    def bounded_total(self):
        if self.expired + self.ambiguous + self.skipped > 100:
            raise ValueError("Invalid recovery batch")
        return self


class AvatarCleanupReport(BaseModel):
    model_config = ConfigDict(strict=True, extra="forbid")
    claimed: AvatarCount
    completed: AvatarCount
    pending: AvatarCount

    @model_validator(mode="after")
    def bounded_total(self):
        if self.completed + self.pending != self.claimed:
            raise ValueError("Invalid cleanup batch")
        return self


class DurableReapReport(BaseModel):
    model_config = ConfigDict(strict=True, extra="forbid")
    reaped: Count


class NeuralReconciliationReport(BaseModel):
    model_config = ConfigDict(strict=True, extra="forbid")
    reconciled: Count
    replayed: Literal[0]


class LocalRetentionReport(BaseModel):
    model_config = ConfigDict(strict=True, extra='forbid')
    removed: Count


class KnowledgeRetentionReport(BaseModel):
    model_config = ConfigDict(strict=True, extra="forbid")
    documents_removed: Count
    memories_removed: Count
    chunks_removed: int = Field(strict=True, ge=0, le=51200)
    more_pending: bool
    historical_copies_retained: Literal[True]

    @model_validator(mode="after")
    def bounded_retention(self):
        if (self.documents_removed + self.memories_removed > 100
                or self.chunks_removed > self.documents_removed * 512):
            raise ValueError("Invalid knowledge retention batch")
        return self
