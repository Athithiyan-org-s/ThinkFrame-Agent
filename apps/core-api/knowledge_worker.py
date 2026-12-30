"""Fenced deterministic embeddings on the shared worker. No external effects."""
import asyncio
import json
from hashlib import sha256
from uuid import UUID

from pydantic import BaseModel, ConfigDict, Field

from durable_worker import JobCommitted, JobFailure, JobOutcomeUnknown, WorkerUnavailable
from knowledge_ingestion import offline_embedding
from semantic_embeddings import EmbeddingScope, embed_attested, semantic_enabled


class StoredChunk(BaseModel):
    model_config=ConfigDict(extra="forbid")
    ordinal: int=Field(ge=0,le=63)
    content: str=Field(min_length=1,max_length=1024,repr=False)


class IngestContext(BaseModel):
    model_config=ConfigDict(extra="forbid")
    document_id: UUID
    revision: str=Field(pattern=r"^[0-9a-f]{64}$")
    chunks: list[StoredChunk]=Field(min_length=1,max_length=64,repr=False)


async def read_current_context(rpc, binding, job):
    # The existing RPC checks current source lifetime, membership, entitlement,
    # job cancellation and the exact worker fence. No cached read grants work.
    try:
        context = IngestContext.model_validate_json(await rpc("read_knowledge_ingest", binding))
    except WorkerUnavailable:
        # Denial and transport uncertainty are indistinguishable at this RPC
        # boundary. Do not publish or immediately enqueue another attempt.
        raise JobOutcomeUnknown() from None
    except (ValueError, TypeError):
        raise JobFailure("INVALID_INGEST_CONTEXT") from None
    if (context.document_id != job.resource_id
            or [c.ordinal for c in context.chunks] != list(range(len(context.chunks)))):
        raise JobFailure("INVALID_INGEST_CONTEXT")
    if sha256("".join(chunk.content for chunk in context.chunks).encode("utf-8")).hexdigest() != context.revision:
        raise JobFailure("KNOWLEDGE_SOURCE_REVISION_CHANGED")
    return context


async def require_current_context(rpc, binding, job, original):
    if await read_current_context(rpc, binding, job) != original:
        raise JobFailure("KNOWLEDGE_SOURCE_REVISION_CHANGED")


async def guarded_semantic_batch(rpc, binding, job, context, worker_id):
    # Revocation and expiry are checked during the bounded native request, not
    # just before it starts. Cancelling the HTTP coroutine closes the request;
    # the existing private supervisor owns process-group termination/reaping
    # and retains its slot if release is uncertain.
    async def watch_source():
        while True:
            await asyncio.sleep(5)
            await require_current_context(rpc, binding, job, context)

    work = asyncio.create_task(embed_attested(
        [c.content for c in context.chunks], query=False,
        scope=EmbeddingScope(job_id=job.id, workspace_id=job.workspace_id,
            actor_id=job.actor_id, document_id=context.document_id,
            source_revision=context.revision, worker_id=worker_id, fence=binding["p_fence"])))
    guard = asyncio.create_task(watch_source())
    try:
        done, _ = await asyncio.wait((work, guard), return_when=asyncio.FIRST_COMPLETED)
        if guard in done:
            # A concurrent loss of authority wins over a completed response.
            await guard
            raise JobOutcomeUnknown()
        batch = await work
    finally:
        for task in (work, guard):
            if not task.done():
                task.cancel()
        await asyncio.gather(work, guard, return_exceptions=True)
    # Re-read after the supervisor-confirmed release. SQL still independently
    # fences the actual atomic vector publication; this read is not a grant.
    await require_current_context(rpc, binding, job, context)
    return batch


def make_knowledge_handler(rpc,store,worker_id,*,semantic=False):
    async def ingest(job):
        binding=store.binding(job,worker_id)
        context=await read_current_context(rpc,binding,job)
        if semantic:
            if not semantic_enabled():
                raise JobFailure("SEMANTIC_EMBEDDING_DISABLED")
            try:
                batch=await guarded_semantic_batch(rpc,binding,job,context,worker_id)
                vectors=batch.vectors
            except (JobFailure, JobOutcomeUnknown):
                raise
            except Exception:
                raise JobFailure("SEMANTIC_EMBEDDING_UNAVAILABLE",retryable=True) from None
            extra={"p_evidence":batch.evidence.model_dump(mode="json",by_alias=True)}
        else:
            vectors=[offline_embedding(c.content) for c in context.chunks]
            extra={}
        payload = {**binding, "p_revision": context.revision, "p_vectors": vectors, **extra}
        try:
            if json.loads(await rpc("publish_knowledge_batch", payload)) != "SUCCEEDED":
                raise WorkerUnavailable("Knowledge publication acknowledgement unavailable")
        except (WorkerUnavailable, ValueError, TypeError, RecursionError):
            # Compare the complete original batch under the same worker fence.
            # This RPC can only read a terminal proof, never update the index.
            try:
                confirmed = json.loads(await rpc("confirm_knowledge_batch", {
                    **payload, "p_document": str(context.document_id),
                    "p_workspace": str(job.workspace_id), "p_actor": str(job.actor_id),
                }))
            except (WorkerUnavailable, ValueError, TypeError, RecursionError):
                raise JobOutcomeUnknown() from None
            if confirmed is not True:
                raise JobOutcomeUnknown() from None
        # SQL committed vectors and terminal job state atomically.
        raise JobCommitted()
    return ingest
