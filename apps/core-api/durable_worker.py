"""PostgreSQL-authoritative durable worker engine; no production startup hook."""
import asyncio
import logging
from hashlib import sha256
from time import monotonic
import json
import re
from collections.abc import Awaitable, Callable, Mapping
from contextlib import suppress
from datetime import UTC, datetime
from typing import Literal
from uuid import UUID, uuid4

import httpx
from execution_json import checked_command, decode_execution_json, InvalidExecutionJSON
from worker_observability import WorkerMetrics, metrics_listener
from pydantic import BaseModel, ConfigDict, Field, ValidationError

JobKind = Literal["chat_response", "comparison", "agent_run", "knowledge_ingest", "team_run", "workflow_run", "local_chat", "gemini_chat", "local_speech","neural_media","model_training"]
JobState = Literal["queued", "running", "succeeded", "failed", "cancelled", "reconciliation_required"]
Rpc = Callable[[str, dict[str, object]], Awaitable[bytes]]
KINDS = {"chat_response", "comparison", "agent_run", "knowledge_ingest", "team_run", "workflow_run", "local_chat", "gemini_chat", "local_speech","neural_media","model_training"}


class WorkerUnavailable(Exception):
    """An RPC may have committed. Do not replay that call automatically."""


class JobCommitted(Exception):
    """A fenced handler has atomically committed its terminal state and result."""


class SourceRevoked(Exception):
    """The database rejected dispatch before committing the effect marker."""


class JobOutcomeUnknown(Exception):
    """A fenced write may have committed; leave recovery to the authoritative lease."""


class JobFailure(Exception):
    def __init__(self, code: str, *, retryable: bool = False):
        if not re.fullmatch(r"[A-Z][A-Z0-9_]{0,63}", code):
            raise ValueError("Invalid job error")
        self.code = code
        self.retryable = retryable
        super().__init__(code)


class DurableJob(BaseModel):
    model_config = ConfigDict(strict=True, extra="forbid", frozen=True)
    id: UUID
    workspace_id: UUID
    actor_id: UUID
    kind: JobKind
    resource_id: UUID
    state: JobState
    attempt: int = Field(ge=0, le=5)
    max_attempts: int = Field(ge=1, le=5)
    fence: int = Field(ge=0, le=2**53 - 1)
    deadline: datetime
    lease_until: datetime | None
    effect_started: bool
    cancel_requested: bool
    result: dict[str, object] | None
    error_code: str | None


class WorkerRPC:
    """Fixed service-only Data API calls. Client is configured by trusted deployment code."""
    _names = frozenset({"worker_pressure","enqueue_durable_job", "claim_durable_job", "heartbeat_durable_job",
                        "mark_durable_job_effect", "finish_durable_job", "reap_durable_jobs", "read_durable_job",
                        "record_job_resource_usage", "reconcile_job_resource_usage"})

    def __init__(self, client: httpx.AsyncClient):
        self._client = client

    async def __call__(self, name: str, parameters: dict[str, object]) -> bytes:
        if name not in self._names:
            raise WorkerUnavailable("Unsupported worker RPC")
        try:
            async with asyncio.timeout(10), self._client.stream(
                "POST", "/rest/v1/rpc/" + name, json=parameters, follow_redirects=False,
            ) as response:
                if response.status_code != 200:
                    raise WorkerUnavailable("Worker RPC unavailable")
                data = bytearray()
                async for chunk in response.aiter_bytes():
                    if len(data) + len(chunk) > 128 * 1024:
                        raise WorkerUnavailable("Worker RPC response too large")
                    data.extend(chunk)
                return checked_command(data) if data else b""
        except (TimeoutError, httpx.HTTPError, InvalidExecutionJSON):
            raise WorkerUnavailable("Worker RPC outcome unknown") from None


def resource_digest(job: DurableJob, worker: str, schema: str, **details) -> str:
    # These receipt fields are ASCII identifiers, integers or booleans.
    # PostgreSQL jsonb::text orders keys by byte length, then byte value.
    fields = {
        "schema": schema, "job_id": str(job.id), "workspace_id": str(job.workspace_id),
        "actor_id": str(job.actor_id), "attempt": job.attempt, "worker_id": worker,
        "fence": job.fence, **details,
    }
    ordered = {key: fields[key] for key in sorted(fields, key=lambda key: (len(key), key))}
    return sha256(json.dumps(ordered, separators=(", ", ": ")).encode("ascii")).hexdigest()


class WorkerStore:
    def __init__(self, rpc: Rpc):
        self._rpc = rpc

    async def _job(self, name: str, params: dict[str, object]) -> DurableJob | None:
        body = await self._rpc(name, params)
        if body.strip() == b"null":
            return None
        try:
            return DurableJob.model_validate_json(body)
        except ValidationError:
            raise WorkerUnavailable("Invalid worker job response") from None

    async def _code(self, name: str, params: dict[str, object], allowed: set[str]) -> str:
        try:
            value = json.loads(await self._rpc(name, params))
        except (ValueError, UnicodeError):
            raise WorkerUnavailable("Invalid worker status") from None
        if not isinstance(value, str) or value not in allowed:
            raise WorkerUnavailable("Invalid worker status")
        return value

    async def pressure(self,kind):
        return json.loads(await self._rpc("worker_pressure",{"p_kind":kind}))

    async def claim(self, worker: UUID, lease_seconds: int, kinds: tuple[JobKind, ...]) -> DurableJob | None:
        job = await self._job("claim_durable_job", {"p_worker": str(worker), "p_lease_seconds": lease_seconds,
                                                     "p_kinds": list(kinds)})
        if job and (job.state != "running" or job.kind not in kinds or job.fence < 1
                    or job.attempt < 1 or job.attempt > job.max_attempts or job.effect_started
                    or job.cancel_requested or job.lease_until is None
                    or job.lease_until.tzinfo is None or job.deadline.tzinfo is None
                    or job.lease_until > job.deadline or job.result is not None):
            raise WorkerUnavailable("Invalid claimed job")
        return job

    @staticmethod
    def binding(job: DurableJob, worker: UUID) -> dict[str, object]:
        return {"p_id": str(job.id), "p_worker": str(worker), "p_fence": job.fence}

    async def heartbeat(self, job: DurableJob, worker: UUID, lease_seconds: int) -> bool:
        params = {**self.binding(job, worker), "p_lease_seconds": lease_seconds}
        return await self._code("heartbeat_durable_job", params, {"RENEWED", "LOST"}) == "RENEWED"

    async def mark_effect(self, job: DurableJob, worker: UUID) -> bool:
        # ALREADY_MARKED is not authorization to dispatch again.
        value = await self._code("mark_durable_job_effect", self.binding(job, worker),
                                 {"MARKED","LOST","ALREADY_MARKED","CONTEXT_REVOKED"})
        if value == "CONTEXT_REVOKED":
            raise SourceRevoked()
        return value == "MARKED"

    async def finish(self, job: DurableJob, worker: UUID, outcome: Literal["succeeded", "failed", "retry"],
                     result: dict[str, object] | None = None, error: str | None = None) -> str:
        params = {**self.binding(job, worker), "p_outcome": outcome, "p_result": result, "p_error": error}
        return await self._code("finish_durable_job", params,
                                {"LOST", "SUCCEEDED", "FAILED", "QUEUED", "CANCELLED", "RECONCILIATION_REQUIRED"})

    async def read(self, job_id: UUID) -> DurableJob | None:
        result = await self._job("read_durable_job", {"p_id": str(job_id)})
        if result is not None and result.id != job_id:
            raise WorkerUnavailable("Invalid job identity")
        return result

    async def record_resource_usage(self, job: DurableJob, worker: UUID, elapsed_ms: int) -> bool:
        """A duration receipt does not complete, authorize or retry a job."""
        payload = {**self.binding(job, worker), "p_elapsed_ms": elapsed_ms}
        for operation in ("record_job_resource_usage", "reconcile_job_resource_usage"):
            try:
                async with asyncio.timeout(2):
                    value = decode_execution_json(await self._rpc(operation, payload))
                if (not isinstance(value, dict) or value.get("job_id") != str(job.id)
                        or type(value.get("fence")) is not int or value["fence"] != job.fence
                        or value.get("state") not in ("recorded", "already_recorded", "stale")):
                    raise ValueError("Invalid resource receipt identity")
                expected = {"job_id", "fence", "state"}
                if value["state"] != "stale":
                    expected.add("receipt_digest")
                if set(value) != expected:
                    raise ValueError("Invalid resource receipt fields")
                if value["state"] == "stale":
                    return False
                if (not isinstance(value.get("receipt_digest"), str)
                        or not re.fullmatch(r"[a-f0-9]{64}", value["receipt_digest"])):
                    raise ValueError("Invalid resource receipt digest")
            except (WorkerUnavailable, TimeoutError, ValueError, TypeError, RecursionError):
                continue
            # A conflicting immutable receipt cannot be repaired by re-recording.
            if value["receipt_digest"] != resource_digest(
                job, str(worker), "thinkframe.worker-duration.v1",
                kind=job.kind, worker_elapsed_ms=elapsed_ms,
            ):
                raise WorkerUnavailable("Conflicting resource receipt")
            return True
        raise WorkerUnavailable("Resource receipt outcome unknown")


Handler = Callable[[DurableJob], Awaitable[dict[str, object]]]


class DurableWorker:
    """One engine with a fixed internal handler map. No live provider or tool fallback."""

    def __init__(self, store: WorkerStore, handlers: Mapping[JobKind, Handler], *, lease_seconds: int = 15,
                 worker_id: UUID | None = None):
        if not handlers or not set(handlers) <= KINDS or type(lease_seconds) is not int or not 3 <= lease_seconds <= 60:
            raise ValueError("Invalid worker configuration")
        self.store = store
        self.handlers = dict(handlers)
        self.lease_seconds = lease_seconds
        self.id = worker_id or uuid4()
        self.metrics = WorkerMetrics(self.handlers)

    async def _watch(self, job: DurableJob):
        while True:
            await asyncio.sleep(self.lease_seconds / 3)
            if not await self.store.heartbeat(job, self.id, self.lease_seconds):
                return

    async def _handle(self, job: DurableJob) -> tuple[str, dict[str, object] | None, str | None]:
        remaining = (job.deadline - datetime.now(UTC)).total_seconds()
        if remaining <= 0:
            return "failed", None, "DEADLINE_EXCEEDED"
        try:
            async with asyncio.timeout(remaining):
                result = await self.handlers[job.kind](job)
            if not isinstance(result, dict) or len(json.dumps(result, allow_nan=False).encode()) > 60000:
                return "failed", None, "INVALID_HANDLER_RESULT"
            return "succeeded", result, None
        except JobCommitted:
            return "committed", None, None
        except (JobOutcomeUnknown, WorkerUnavailable):
            # Transport failures can occur after a fenced mutation committed.
            # Leave the attempt for authoritative recovery rather than send a
            # second terminal mutation based on an unknown handler outcome.
            return "unknown", None, None
        except TimeoutError:
            return "failed", None, "DEADLINE_EXCEEDED"
        except JobFailure as failure:
            return ("retry" if failure.retryable else "failed"), None, failure.code
        except Exception:
            return "failed", None, "HANDLER_FAILED"

    async def _reconcile_observed_outcome(self, job: DurableJob) -> str:
        """Read once; never replay a finish or infer another attempt's outcome."""
        try:
            async with asyncio.timeout(2):
                current = await self.store.read(job.id)
        except (WorkerUnavailable, TimeoutError):
            return "OUTCOME_UNKNOWN"
        if (current is None or (current.id, current.workspace_id, current.actor_id,
                current.kind, current.resource_id, current.attempt, current.fence)
                != (job.id, job.workspace_id, job.actor_id, job.kind, job.resource_id,
                    job.attempt, job.fence)):
            return "OUTCOME_UNKNOWN"
        # Only an observed terminal state or already queued retry is evidence
        # of a durable transition. Running still requires lease reconciliation.
        return {
            "succeeded": "SUCCEEDED", "failed": "FAILED", "queued": "QUEUED",
            "cancelled": "CANCELLED", "reconciliation_required": "RECONCILIATION_REQUIRED",
        }.get(current.state, "OUTCOME_UNKNOWN")

    async def run_once(self) -> bool:
        try:
            job = await self.store.claim(self.id, self.lease_seconds, tuple(self.handlers))
        except WorkerUnavailable:
            self.metrics.poll("unavailable")
            raise
        self.metrics.poll("idle" if job is None else "claimed")
        if job is None:
            return False
        self.metrics.active = 1
        started = monotonic()
        outcome_label = 'interrupted'
        handler = asyncio.create_task(self._handle(job))
        watcher = asyncio.create_task(self._watch(job))
        try:
            done, _ = await asyncio.wait((handler, watcher), return_when=asyncio.FIRST_COMPLETED)
            if watcher in done:
                # Lost lease or unknown heartbeat outcome: stop work without committing a stale result.
                watcher.result()
                outcome_label = "lease_lost"
                return True
            outcome, result, error = handler.result()
            # SQL rechecks membership, cancellation, fence, lease and deadline atomically.
            if outcome == "unknown":
                outcome_label = await self._reconcile_observed_outcome(job)
            elif outcome != "committed":
                try:
                    outcome_label = await self.store.finish(job, self.id, outcome, result, error)
                except WorkerUnavailable:
                    # Lost or malformed acknowledgement: consult durable
                    # state, not another finish RPC with the same effect.
                    outcome_label = await self._reconcile_observed_outcome(job)
            else:
                outcome_label = "COMMITTED"
            return True
        except WorkerUnavailable:
            outcome_label = "OUTCOME_UNKNOWN"
            raise
        except asyncio.CancelledError:
            # Graceful shutdown leaves the authoritative lease for bounded recovery.
            # No automatic retry of a finish whose outcome may already have committed.
            raise
        finally:
            for task in (handler, watcher):
                if not task.done():
                    task.cancel()
            for task in (handler, watcher):
                with suppress(asyncio.CancelledError, WorkerUnavailable):
                    await task
            elapsed = monotonic() - started
            self.metrics.finish(job.kind, outcome_label, elapsed)
            self.metrics.active = 0
            logging.getLogger("thinkframe.worker").info(json.dumps({"event": "job_attempt", "kind": job.kind,
                "outcome": outcome_label, "elapsed_ms": round(elapsed * 1000)}))
            # Older specialized stores can omit this optional reporting
            # capability. Database attempt/lease intervals remain available.
            # Receipt failure cannot replay a terminal or uncertain execution.
            report = getattr(self.store, "record_resource_usage", None)
            if report is not None:
                try:
                    async with asyncio.timeout(5):
                        recorded = await report(job, self.id, min(86400000, max(0, round(elapsed * 1000))))
                    if recorded is False:
                        logging.getLogger("thinkframe.worker").info(json.dumps({
                            "event": "resource_receipt_stale", "kind": job.kind,
                        }))
                except (WorkerUnavailable, TimeoutError):
                    logging.getLogger("thinkframe.worker").info(json.dumps({
                        "event": "resource_receipt_unavailable", "kind": job.kind,
                    }))

    async def serve(self, stop: asyncio.Event, *, poll_seconds: float = 0.5):
        if not 0.1 <= poll_seconds <= 5:
            raise ValueError("Invalid polling bound")
        from redis_coordination import wait_for_job
        async with metrics_listener(self.metrics,self.store.pressure,getattr(self.store,"provider_readiness",None),
                                    getattr(self.store,"graph_pressure",None)):
            while not stop.is_set():
                try:
                    worked = await self.run_once()
                except WorkerUnavailable:
                    worked = False
                if not worked:
                    await wait_for_job(stop, poll_seconds)
