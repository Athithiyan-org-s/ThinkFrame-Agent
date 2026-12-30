"""Read-only local prompt receipts shared by Core and the compatibility UI."""
from typing import Annotated, Literal
from uuid import UUID

from pydantic import BaseModel, ConfigDict, Field, model_validator

TaskId = Annotated[str, Field(pattern=r"^[a-z][a-z0-9_-]{0,23}$")]


class PromptReservation(BaseModel):
    model_config = ConfigDict(strict=True, extra="forbid", frozen=True)
    run_id: UUID
    node: TaskId
    state: Literal["reserved", "published", "preflight", "dispatched", "settled", "uncertain"]
    input_tokens: int = Field(ge=1, le=4096)
    output_tokens: int = Field(ge=1, le=512)
    actual_output_tokens: int | None = Field(ge=1, le=512)
    attempts: int = Field(ge=0, le=8192)
    blocked_reason: str | None = Field(max_length=256)

    @model_validator(mode="after")
    def settlement(self):
        if ((self.state == "settled") != (self.actual_output_tokens is not None)
                or (self.actual_output_tokens or 0) > self.output_tokens):
            raise ValueError("Invalid local token settlement")
        return self


class PromptAccounting(BaseModel):
    model_config = ConfigDict(strict=True, extra="forbid", frozen=True)
    root_id: UUID
    input_limit: int = Field(ge=1, le=65536)
    input_reserved: int = Field(ge=0, le=65536)
    input_remaining: int = Field(ge=0, le=65536)
    output_limit: int = Field(ge=1, le=5120)
    output_reserved: int = Field(ge=0, le=5120)
    output_remaining: int = Field(ge=0, le=5120)
    nodes: list[PromptReservation] = Field(max_length=5120)

    @model_validator(mode="after")
    def balances(self):
        # Retention may remove individual receipts without refunding the root.
        if (self.input_reserved + self.input_remaining != self.input_limit
                or self.output_reserved + self.output_remaining != self.output_limit
                or len({(row.run_id, row.node) for row in self.nodes}) != len(self.nodes)
                or sum(row.input_tokens for row in self.nodes) > self.input_reserved
                or sum(row.output_tokens for row in self.nodes) > self.output_reserved):
            raise ValueError("Invalid local token balance")
        return self
