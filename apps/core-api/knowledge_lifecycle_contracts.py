"""Caller-bound knowledge lifecycle and exact retained citation contracts."""
from datetime import timedelta
from typing import Literal
from uuid import UUID

from pydantic import AwareDatetime, BaseModel, ConfigDict, Field, StrictBool, model_validator


SHA = r"^[0-9a-f]{64}$"
Kind = Literal["document", "memory"]


class Record(BaseModel):
    model_config = ConfigDict(extra="forbid", frozen=True)


class KnowledgeCursor(Record):
    created_at: AwareDatetime
    source_kind: Kind
    source_id: UUID


class KnowledgeLifecycleCommand(Record):
    workspace_id: UUID
    action: Literal["list", "read", "citation", "retention", "forget"]
    command_id: UUID | None = None
    source_kind: Kind | None = None
    source_id: UUID | None = None
    source_digest: str | None = Field(default=None, pattern=SHA)
    expected_revision: int | None = Field(default=None, strict=True, ge=1, le=2147483646)
    ordinal: int | None = Field(default=None, strict=True, ge=0, le=511)
    expires_at: AwareDatetime | None = None
    before: KnowledgeCursor | None = None
    consent: StrictBool = False

    @model_validator(mode="after")
    def exact_shape(self):
        mutation = self.action in ("retention", "forget")
        targeted = self.action != "list"
        if (targeted != (self.source_id is not None) or targeted != (self.source_kind is not None)
                or mutation != (self.command_id is not None) or mutation != self.consent
                or mutation != (self.source_digest is not None) or mutation != (self.expected_revision is not None)
                or (self.action == "retention") != (self.expires_at is not None)
                or (self.action == "citation") != (self.ordinal is not None)
                or self.action == "citation" and self.source_kind != "document"
                or self.before is not None and self.action != "list"):
            raise ValueError("Exact knowledge lifecycle command required")
        return self


class KnowledgeSource(Record):
    source_kind: Kind
    source_id: UUID
    workspace_id: UUID
    author_id: UUID
    source_digest: str = Field(pattern=SHA)
    lifecycle_revision: int = Field(strict=True, ge=1, le=2147483647)
    label: str = Field(min_length=1, max_length=160)
    visibility: Literal["private", "workspace"]
    media_type: Literal["text/plain", "text/markdown"] | None
    created_at: AwareDatetime
    expires_at: AwareDatetime
    retention_ceiling: AwareDatetime
    state: Literal["live", "expired"]
    editable: StrictBool
    chunk_count: int = Field(strict=True, ge=0, le=512)

    @model_validator(mode="after")
    def source_shape(self):
        if (self.expires_at <= self.created_at or self.retention_ceiling != self.created_at + timedelta(days=90)
                or self.source_kind == "memory" and (self.media_type is not None or self.chunk_count != 0)
                or self.source_kind == "document" and self.media_type is None):
            raise ValueError("Invalid source lifecycle")
        return self


class ExactCitation(Record):
    document_id: UUID
    workspace_id: UUID
    author_id: UUID
    revision: str = Field(pattern=SHA)
    ordinal: int = Field(strict=True, ge=0, le=511)
    start_character: int = Field(strict=True, ge=0, le=262143)
    end_character: int = Field(strict=True, ge=1, le=262144)
    content: str = Field(min_length=1, max_length=1024, repr=False)
    content_digest: str = Field(pattern=SHA)
    title: str = Field(min_length=1, max_length=160)
    visibility: Literal["private", "workspace"]
    created_at: AwareDatetime
    expires_at: AwareDatetime


class ExactMemory(Record):
    id: UUID
    workspace_id: UUID
    author_id: UUID
    content: str = Field(min_length=1, max_length=1024, repr=False)
    content_digest: str = Field(pattern=SHA)
    visibility: Literal["private", "workspace"]
    created_at: AwareDatetime
    expires_at: AwareDatetime


class KnowledgeReferences(Record):
    schema: Literal["thinkframe.knowledge-references.v1"]
    workspace_id: UUID
    actor_id: UUID
    private_only: StrictBool
    documents: list[ExactCitation] = Field(max_length=20)
    memories: list[ExactMemory] = Field(max_length=2)


class KnowledgeLifecycleReceipt(Record):
    schema: Literal["thinkframe.knowledge-lifecycle-receipt.v1"]
    command_id: UUID
    workspace_id: UUID
    actor_id: UUID
    action: Literal["retention", "forget"]
    source_kind: Kind
    source_id: UUID
    source_digest: str = Field(pattern=SHA)
    previous_revision: int = Field(strict=True, ge=1, le=2147483646)
    revision: int = Field(strict=True, ge=1, le=2147483647)
    previous_expires_at: AwareDatetime
    expires_at: AwareDatetime | None
    payload_erased: StrictBool
    historical_copies_retained: Literal[True]
    created_at: AwareDatetime


class KnowledgeLifecycleReport(Record):
    schema: Literal["thinkframe.knowledge-lifecycle.v1"]
    workspace_id: UUID
    actor_id: UUID
    action: Literal["list", "read", "citation", "retention", "forget"]
    command_id: UUID | None
    source_kind: Kind | None
    source_id: UUID | None
    source: KnowledgeSource | None
    sources: list[KnowledgeSource] = Field(max_length=50)
    citation: ExactCitation | None
    receipt: KnowledgeLifecycleReceipt | None
    history: list[KnowledgeLifecycleReceipt] = Field(max_length=50)
    next_cursor: KnowledgeCursor | None
    reused: StrictBool
    retention_max_days: Literal[90]
    historical_copies_retained: Literal[True]
