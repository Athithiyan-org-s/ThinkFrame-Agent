"""Request-bound embeddings from the private, operator-attested CPU service."""
from datetime import datetime, timedelta, timezone
from hashlib import sha256
import asyncio
import json
import math
import os
import re
import struct
from typing import Annotated, Literal
from uuid import UUID

import httpx
from pydantic import AwareDatetime, BaseModel, ConfigDict, Field, model_validator

DIMENSIONS = 256
ORIGIN = "http://127.0.0.1:8030"
Digest = Annotated[str, Field(pattern=r"^[0-9a-f]{64}$")]
Revision = Annotated[str, Field(pattern=r"^[0-9a-f]{40}$")]
Text = Annotated[str, Field(min_length=1, max_length=1024)]
Tokens = Annotated[int, Field(strict=True, ge=1, le=2048)]


class Record(BaseModel):
    model_config = ConfigDict(extra="forbid", frozen=True)


def semantic_enabled() -> bool:
    return (os.getenv("PYTHON_SEMANTIC_KNOWLEDGE_ENABLED") == "true"
            and os.getenv("PYTHON_OFFLINE_EXECUTION_ENABLED") != "true")


def embedding_identity() -> tuple[str, str, str]:
    revision = os.getenv("AI_EMBEDDING_MODEL_REVISION", "")
    manifest = os.getenv("AI_EMBEDDING_MODEL_MANIFEST_SHA256", "")
    if not re.fullmatch(r"[0-9a-f]{40}", revision) or not re.fullmatch(r"[0-9a-f]{64}", manifest):
        raise ValueError("Approved semantic model manifest is not configured")
    return "egemma256v2:" + manifest, manifest, revision


def embedding_version() -> str:
    return embedding_identity()[0]


class EmbeddingScope(Record):
    job_id: UUID
    workspace_id: UUID
    actor_id: UUID
    document_id: UUID
    source_revision: Digest
    worker_id: UUID
    fence: int = Field(strict=True, ge=1, le=9223372036854775807)


class EmbeddingRequest(Record):
    schema_id: Literal["thinkframe.semantic-request.v2"] = Field(alias="schema")
    version: str = Field(pattern=r"^egemma256v2:[0-9a-f]{64}$")
    manifest_sha256: Digest
    model_revision: Revision
    kind: Literal["query", "document"]
    scope: EmbeddingScope | None
    texts: list[Text] = Field(min_length=1, max_length=64, repr=False)

    @model_validator(mode="after")
    def exact_shape(self):
        if self.version != "egemma256v2:" + self.manifest_sha256:
            raise ValueError("Invalid embedding artifact binding")
        if (self.kind == "query" and (len(self.texts) != 1 or self.scope is not None)
                or self.kind == "document" and self.scope is None):
            raise ValueError("Invalid embedding source binding")
        if any("\x00" in value or any(0xD800 <= ord(c) <= 0xDFFF for c in value) for value in self.texts):
            raise ValueError("Invalid embedding text encoding")
        return self


class EmbeddingEvidence(Record):
    schema_id: Literal["thinkframe.semantic-evidence.v2"] = Field(alias="schema")
    version: str = Field(pattern=r"^egemma256v2:[0-9a-f]{64}$")
    manifest_sha256: Digest
    model_revision: Revision
    dimensions: Literal[256]
    kind: Literal["query", "document"]
    scope: EmbeddingScope | None
    request_digest: Digest
    text_digests: list[Digest] = Field(min_length=1, max_length=64)
    vectors_digest: Digest
    input_tokens: list[Tokens] = Field(min_length=1, max_length=64)
    created_at: AwareDatetime


class EmbeddingBatch(Record):
    evidence: EmbeddingEvidence
    vectors: list[list[float]] = Field(min_length=1, max_length=64, repr=False)


def request_digest(body: EmbeddingRequest) -> str:
    # Contains only strings, integers, null and arrays. The SQL completion
    # contract uses the existing canonical graph payload digest implementation.
    raw = json.dumps(body.model_dump(mode="json", by_alias=True), sort_keys=True,
                     separators=(",", ":"), ensure_ascii=False, allow_nan=False)
    return sha256(raw.encode("utf-8")).hexdigest()


def validate_vectors(vectors, count: int):
    if len(vectors) != count:
        raise ValueError("Embedding count mismatch")
    for vector in vectors:
        if len(vector) != DIMENSIONS or any(type(x) not in (int, float) or not math.isfinite(x) for x in vector):
            raise ValueError("Invalid embedding vector")
        if not 0.99 <= math.sqrt(sum(x*x for x in vector)) <= 1.01:
            raise ValueError("Embedding is not normalized")
    return vectors


def vectors_digest(vectors: list[list[float]]) -> str:
    """Hash the exact pgvector float32 representation, independent of JSON floats."""
    validate_vectors(vectors, len(vectors))
    digest = sha256(struct.pack(">II", len(vectors), DIMENSIONS))
    for row in vectors:
        for value in row:
            # jsonb normalizes negative zero; hash the identical storage value.
            digest.update(struct.pack(">f", 0.0 if value == 0 else value))
    return digest.hexdigest()


def confirmed_batch(body: EmbeddingRequest, batch: EmbeddingBatch, *, started_at: datetime) -> EmbeddingBatch:
    evidence = batch.evidence
    if (evidence.version != body.version or evidence.manifest_sha256 != body.manifest_sha256
            or evidence.model_revision != body.model_revision or evidence.kind != body.kind
            or evidence.scope != body.scope or evidence.request_digest != request_digest(body)
            or evidence.text_digests != [sha256(text.encode("utf-8")).hexdigest() for text in body.texts]
            or len(evidence.input_tokens) != len(body.texts)
            or evidence.vectors_digest != vectors_digest(validate_vectors(batch.vectors, len(body.texts)))
            or not started_at - timedelta(seconds=30) <= evidence.created_at <= datetime.now(timezone.utc) + timedelta(seconds=30)):
        raise ValueError("Embedding evidence does not match the exact request")
    return batch


async def embed_attested(texts: list[str], *, query: bool, scope: EmbeddingScope | None = None) -> EmbeddingBatch:
    if not semantic_enabled():
        raise ValueError("Semantic embedding unavailable")
    version, manifest, revision = embedding_identity()
    request = EmbeddingRequest.model_validate({
        "schema": "thinkframe.semantic-request.v2", "version": version,
        "manifest_sha256": manifest, "model_revision": revision,
        "kind": "query" if query else "document", "scope": scope, "texts": texts,
    })
    started_at = datetime.now(timezone.utc)
    async with asyncio.timeout(60), httpx.AsyncClient(base_url=ORIGIN, trust_env=False,
                                follow_redirects=False, timeout=httpx.Timeout(60, connect=2)) as client:
        async with client.stream("POST", "/embed", json=request.model_dump(mode="json", by_alias=True)) as response:
            if response.status_code != 200:
                raise ValueError("Semantic embedding service unavailable")
            payload = bytearray()
            async for chunk in response.aiter_bytes():
                if len(payload) + len(chunk) > 512 * 1024:
                    raise ValueError("Embedding response exceeds bound")
                payload.extend(chunk)
    return confirmed_batch(request, EmbeddingBatch.model_validate_json(bytes(payload)), started_at=started_at)


async def embed(texts: list[str], *, query: bool):
    # Existing retrieval callers receive only a checked vector. Document writes
    # require the scope-bearing attested path, never this convenience wrapper.
    return (await embed_attested(texts, query=query)).vectors

