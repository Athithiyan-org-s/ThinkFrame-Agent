"""Advisory duplicate review and one-publication invalidation receipts."""
from typing import Literal
from uuid import UUID

from pydantic import BaseModel, ConfigDict, Field, StrictBool, model_validator


class IndexRecord(BaseModel):
    model_config = ConfigDict(extra="forbid", frozen=True)


class ReviewedDocument(IndexRecord):
    id: UUID
    title: str = Field(min_length=1, max_length=160)
    revision: str = Field(pattern=r"^[0-9a-f]{64}$")
    publication_id: UUID | None


class KnowledgeMatch(IndexRecord):
    kind: Literal["document", "memory"]
    left_id: UUID
    right_id: UUID
    method: Literal["exact", "cosine"]
    similarity: float = Field(strict=True, ge=0, le=1, allow_inf_nan=False)


class IndexReview(IndexRecord):
    workspace_id: UUID
    actor_id: UUID
    documents: list[ReviewedDocument] = Field(max_length=100)
    matches: list[KnowledgeMatch] = Field(max_length=200)
    truncated: StrictBool

    @model_validator(mode="after")
    def check_pairs(self):
        docs = {doc.id: doc for doc in self.documents}
        publications = [doc.publication_id for doc in self.documents if doc.publication_id]
        if len(docs) != len(self.documents) or len(set(publications)) != len(publications):
            raise ValueError("Repeated source")
        pairs = set()
        previous = 1.0
        for item in self.matches:
            key = (item.kind, item.left_id, item.right_id)
            if (item.left_id >= item.right_id or key in pairs or item.similarity > previous
                    or item.method == "exact" and item.similarity != 1):
                raise ValueError("Invalid match")
            pairs.add(key)
            previous = item.similarity
            if item.kind == "memory":
                if item.method != "exact":
                    raise ValueError("Invalid memory comparison")
                continue
            left, right = docs.get(item.left_id), docs.get(item.right_id)
            if (not left or not right or (left.revision == right.revision) != (item.method == "exact")
                    or item.method == "cosine" and not (left.publication_id and right.publication_id)):
                raise ValueError("Invalid document comparison")
        return self


class IndexReceipt(IndexRecord):
    workspace_id: UUID
    actor_id: UUID
    document_id: UUID
    revision: str = Field(pattern=r"^[0-9a-f]{64}$")
    publication_id: UUID
    reused: StrictBool
