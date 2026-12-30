"""Trusted service-role worker for the AAI autonomous execution chain.

The AAI planning/validation/persistence RPCs (capability eligibility, plan
validation, plan/agent/budget persistence) are service-role gated, so they
cannot succeed under user-scoped core-API credentials; and the user-scoped
objective_intake RPC derives its actor from auth.uid(), which is null for a
service-role caller. This independent worker resolves both sides of that
boundary: it authenticates with a worker-only service-role secret (the
established ``worker_secret`` pattern), claims durable ``team_run`` jobs from
the authoritative PostgreSQL queue, reads each originating objective through
the dedicated service-role worker read, and runs the AAI objective pipeline
strictly within the authority granted to that objective.

Design constraints honored here:
- Privileged credentials never leave the trusted backend and are never exposed
  to application clients; the secret is resolved fail-closed and never logged.
- No service-role restriction is removed, no RLS is disabled, and no
  unrestricted privileged RPC forwarding is introduced.
- Execution authority derives from trusted durable-record fields (workspace,
  actor, objective identity), never from client assertions.
- The shared durable-worker engine (claim / heartbeat / finish / fencing) is
  reused rather than a competing execution system.
- No provider credentials, no outbound tools, no paid fallback.

The worker handles the ``team_run`` durable job kind. AAI execution is a
multi-agent team execution; ``team_run`` is already an accepted kind in the
authoritative job schema and has no competing handler, so no job-schema
migration is required to activate this path.
"""
import asyncio
import base64
import os
import re
import signal
from dataclasses import asdict
from hashlib import sha256
from datetime import datetime, timezone
from urllib.parse import urlsplit
from uuid import UUID, uuid4

import httpx
from execution_json import InvalidExecutionJSON, decode_execution_json
from worker_secret import worker_secret
from durable_worker import DurableJob, DurableWorker, JobFailure, WorkerRPC, WorkerStore
from objective_intake import ObjectiveRecord
from aai_pipeline import AAIOrchestrator, PlanReceiptError, capability_granted
from aai_execution import AAIExecutionEngine, ExecutionReceiptError
from autonomous_executor_integrations import ExecutorIntegrations


class AAIRPC(WorkerRPC):
    """Worker RPC surface for the AAI worker.

    Job-lifecycle calls (claim / heartbeat / mark-effect / finish / reap / read)
    reuse the fixed service-only set from ``WorkerRPC``, extended with the
    service-role execution-request dispatcher. AAI pipeline RPCs are invoked by
    the handler over the same trusted service-role client through
    ``ExecutorIntegrations``, so no privileged RPC is forwarded to clients.
    """

    _names = WorkerRPC._names | {"dispatch_aai_execution_requests", "aai_capacity_tick", "read_claimed_aai_objective",
                                   "manage_aai_capability_fence", "begin_aai_sandbox_dispatch", "bind_aai_attempt",
                                   "reserve_aai_preflight_retry"}

    def __init__(self, client, worker_id):
        super().__init__(client)
        self.worker_id = worker_id
        # Without an operator-assigned physical host UUID, serialize the fleet.
        self.host = UUID(os.getenv("THINKFRAME_AAI_HOST_ID") or str(UUID(int=0)))
        self.lock = asyncio.Lock()
        self.parallel_limit = 0

    async def capability_fence(self, job, plan, resource, token, acquire):
        from durable_worker import WorkerUnavailable
        binding = WorkerStore.binding(job, self.worker_id)
        try:
            row = decode_execution_json(await self("manage_aai_capability_fence", {
                **binding, "p_plan": plan, "p_resource": resource,
                "p_token": token, "p_acquire": acquire,
            }))
        except (WorkerUnavailable, ValueError, TypeError, RecursionError):
            raise JobFailure("AAI_FENCE_UNCONFIRMED") from None
        if (not isinstance(row, dict) or type(row.get("job_fence")) is not int
                or (row.get("job_id"), row.get("worker_id"), row.get("job_fence")) !=
                   (binding["p_id"], binding["p_worker"], binding["p_fence"])
                or row.get("resource_id") != resource or row.get("execution_id") != plan):
            raise JobFailure("AAI_FENCE_UNCONFIRMED")
        if acquire and row.get("state") == "busy" and row.get("fence_id") is None:
            return False
        if row.get("state") != ("acquired" if acquire else "released") or row.get("fence_id") != token:
            raise JobFailure("AAI_FENCE_UNCONFIRMED")
        return True

    async def capacity(self, claim=False):
        from aai_capacity import sample_capacity
        from durable_worker import WorkerUnavailable
        async with self.lock:
            try:
                async with asyncio.timeout(5):
                    sample = await sample_capacity()
                    slots = min(4, sample["cpu_count"], (sample["ram_free_mb"] or 0) // 128)
                    eligible = slots > 0 and sample["sandbox_ready"] is True
                    # Publish even a negative sample to retire stale availability.
                    # Never request a lease if the local gate is closed.
                    response = await super().__call__("aai_capacity_tick", {
                        "p_worker": str(self.worker_id), "p_host": str(self.host),
                        "p_sample": sample, "p_claim": claim and eligible,
                    })
                    if claim:
                        # WorkerStore validates the original JSON against the strict job schema.
                        decode_execution_json(response)
                        self.parallel_limit = slots if eligible else 0
                        return response if eligible else b"null"
                    value = decode_execution_json(response)
                    ready = eligible and isinstance(value, dict) and value.get("ready") is True
                    self.parallel_limit = slots if ready else 0
                    return self.parallel_limit > 0
            except (TimeoutError, OSError, ValueError, WorkerUnavailable, RecursionError) as exc:
                self.parallel_limit = 0
                raise WorkerUnavailable("Capacity evidence unavailable") from exc

    async def ready(self):
        return await self.capacity()

    async def __call__(self, name, parameters):
        if name == "claim_durable_job":
            if parameters != {"p_worker": str(self.worker_id), "p_lease_seconds": 30,
                              "p_kinds": ["team_run"]}:
                from durable_worker import WorkerUnavailable
                raise WorkerUnavailable("Invalid AAI claim")
            return await self.capacity(claim=True)
        return await super().__call__(name, parameters)



def connection() -> tuple[str, str]:
    """Resolve the trusted Supabase origin and service-role key; fail closed.

    Mirrors the established worker authentication: a bounded mounted file or
    environment secret, a validated origin, and a JWT whose ``role`` claim is
    ``service_role``. Any defect raises without surfacing the secret.
    """
    origin = os.environ.get("THINKFRAME_AAI_WORKER_SUPABASE_URL", "").rstrip("/")
    try:
        key = worker_secret("THINKFRAME_AAI_WORKER_SERVICE_ROLE_KEY")
        url = urlsplit(origin)
        _ = url.port
        if not url.hostname or url.username or url.password or url.path or url.query or url.fragment:
            raise ValueError
        if not (url.scheme == "https" or (url.scheme == "http" and url.hostname in {"localhost", "127.0.0.1", "::1"})):
            raise ValueError
        if not 1 <= len(key) <= 8192 or not re.fullmatch(r"[A-Za-z0-9_.-]+", key):
            raise ValueError
        _, payload, _ = key.split(".")
        claims = decode_execution_json(base64.urlsafe_b64decode(payload + "=" * (-len(payload) % 4)))
        if not isinstance(claims, dict) or claims.get("role") != "service_role":
            raise ValueError
    except Exception:
        # Fail closed: never surface the secret or fall back to a weaker identity.
        raise RuntimeError("AAI worker configuration unavailable") from None
    return origin, key


class ClaimedObjective(ObjectiveRecord):
    admitted_tools: frozenset[str]


async def read_worker_objective(rpc: AAIRPC, job: DurableJob) -> ClaimedObjective | None:
    """Read only the revision attached to this active lease and request."""
    try:
        row = decode_execution_json(await rpc("read_claimed_aai_objective", WorkerStore.binding(job, rpc.worker_id)))
    except (ValueError, TypeError, RecursionError):
        raise JobFailure("AAI_OBJECTIVE_INVALID") from None
    if row is None:
        return None
    if (not isinstance(row, dict) or type(row.get("fence")) is not int
            or (row.get("job_id"), row.get("worker_id"), row.get("fence")) !=
            (str(job.id), str(rpc.worker_id), job.fence)
            or (row.get("id"), row.get("workspace_id"), row.get("actor_id")) !=
            (str(job.resource_id), str(job.workspace_id), str(job.actor_id))):
        raise JobFailure("AAI_OBJECTIVE_SCOPE_MISMATCH")
    if "cancelled_at" not in row:
        raise JobFailure("AAI_OBJECTIVE_INVALID")
    if row["cancelled_at"] is not None:
        raise JobFailure("AAI_OBJECTIVE_CANCELLED")
    intake = row.get("intake")
    version = row.get("version")
    if (type(version) is not int or not 1 <= version <= 16
            or type(row.get("objective_version")) is not int or row["objective_version"] != version
            or not isinstance(intake, dict)
            or not isinstance(intake.get("instructions"), str)
            or not intake["instructions"].strip()):
        raise JobFailure("AAI_OBJECTIVE_INVALID")
    from tool_registry import CAPABILITIES
    tools = row.get("admitted_tools")
    if (not isinstance(tools, list) or any(not isinstance(tool, str) or tool not in CAPABILITIES
            or not CAPABILITIES[tool].agent_grant for tool in tools) or len(set(tools)) != len(tools)):
        raise JobFailure("AAI_OBJECTIVE_INVALID")
    return ClaimedObjective(
        admitted_tools=frozenset(tools),
        id=row["id"], workspace_id=row["workspace_id"], actor_id=row["actor_id"],
        version=version, objective_text=intake["instructions"], intake=intake,
    )


def make_aai_handler(client: httpx.AsyncClient, headers: dict, store: WorkerStore, worker_id: UUID, rpc: AAIRPC):
    """Build the durable-job handler for AAI ``team_run`` execution.

    Each job carries its originating workspace, actor and objective identity.
    The handler derives execution authority from those trusted durable-record
    fields - never from client assertions - and runs the AAI objective pipeline
    strictly within that scope. A trusted-record failure (missing/erased/
    expired objective, or a plan that fails authoritative validation) is a
    terminal job failure, never a silent success.
    """
    from types import SimpleNamespace
    from uuid import uuid5
    from objective_intake import Intake, ToolOutput, tool_run_blocker
    from tool_registry import CAPABILITIES, ToolRegistry, ToolRequest, ToolUnavailable
    from durable_worker import WorkerUnavailable

    registry = ToolRegistry()

    async def handler(job):
        objective = await read_worker_objective(rpc, job)
        if objective is None:
            raise JobFailure("AAI_OBJECTIVE_NOT_FOUND")
        # The submit check is advisory. A direct RPC caller or an older
        # queued request must pass the same review on the claimed revision.
        try:
            contract = Intake.model_validate(objective.intake)
        except ValueError:
            raise JobFailure("AAI_OBJECTIVE_INVALID") from None
        if tool_run_blocker(contract):
            return {"status": "limited", "reason": "tool_review_required"}

        def check_deadline():
            if contract.deadline is not None and contract.deadline <= datetime.now(timezone.utc):
                raise JobFailure("AAI_DEADLINE_EXPIRED")

        async def check_ownership():
            current = await read_worker_objective(rpc, job)
            if (current is None or current.version != objective.version
                    or current.id != objective.id or current.intake != objective.intake):
                raise JobFailure("AAI_OBJECTIVE_CHANGED")
            if not await store.heartbeat(job, worker_id, 30):
                raise JobFailure("AAI_LEASE_LOST")
            check_deadline()

        active_slots = set()
        capacity_changed = asyncio.Condition()

        class OwnedIntegrations(ExecutorIntegrations):
            atomic_artifacts = True

            async def evaluate_capability_eligibility(self, capability_name):
                # Planning can omit optional work, but can never pick up
                # permissions first issued after acceptance of this run.
                if capability_name not in objective.admitted_tools:
                    return {"eligible": False, "reason": "Outside queued permissions"}
                return await super().evaluate_capability_eligibility(capability_name)


            async def capability_fence(self, plan, resource, token, acquire):
                if acquire:
                    await check_ownership()
                return await rpc.capability_fence(job, plan, resource, token, acquire)

            async def record_execution_step(self, *args, **kwargs):
                await check_ownership()
                receipt = await super().record_execution_step(*args, **kwargs)
                if (isinstance(receipt, dict) and receipt.get("state") == "recorded"
                        and receipt.get("plan_id") == kwargs.get("plan_id")
                        and receipt.get("step_id_str") == kwargs.get("step_id")
                        and isinstance(receipt.get("artifact"), dict)
                        and receipt["artifact"].get("status") == "draft"):
                    async with capacity_changed:
                        active_slots.discard(kwargs["step_id"])
                        capacity_changed.notify_all()
                return receipt

            async def record_replan_trigger(self, **kwargs):
                await check_ownership()
                return await super().record_replan_trigger(**kwargs)

            async def record_delegation(self, *args, **kwargs):
                await check_ownership()
                return await super().record_delegation(*args, **kwargs)

            async def record_fan_in_result(self, *args, **kwargs):
                await check_ownership()
                return await super().record_fan_in_result(*args, **kwargs)

            async def record_deliverable_artifact(self, *, provenance, **kwargs):
                await check_ownership()
                return await super().record_deliverable_artifact(
                    provenance={**provenance, "claim": WorkerStore.binding(job, worker_id)}, **kwargs
                )

        integrations = OwnedIntegrations(client, headers, job.workspace_id, job.actor_id)

        from copy import deepcopy
        from mcp_tools import get_mcp_tool_definition, ToolStatus, AuthType

        approved_steps = {}

        async def authorize_step(step, workspace):
            if workspace != job.workspace_id or approved_steps.get(step["id"]) != step:
                raise PermissionError("AAI_TOOL_DENIED")
            current = await read_worker_objective(rpc, job)
            if (current is None or current.version != objective.version
                    or current.id != objective.id or current.intake != objective.intake):
                raise PermissionError("AAI_OBJECTIVE_CHANGED")
            capability = step["capability"]
            if capability not in current.admitted_tools:
                raise PermissionError("AAI_TOOL_DENIED")
            if step["source"] == "rust":
                if not any(
                    isinstance(item, dict) and str(item.get("id")) == step["id"]
                    and item.get("when") is None
                    and item.get("operation") == step["arguments"]["operation"]
                    for item in (current.intake or {}).get("deliverables", [])
                ):
                    raise PermissionError("AAI_TOOL_DENIED")
            elif step["source"] == "mcp":
                definition = await get_mcp_tool_definition(capability)
                # A worker service credential is never a delegated user grant.
                if (definition is None or definition.tool_id != capability
                        or definition.status != ToolStatus.available
                        or definition.auth_type != AuthType.none or definition.required_scopes):
                    raise PermissionError("AAI_TOOL_DENIED")
            else:
                raise PermissionError("AAI_UNKNOWN_BACKEND")
            try:
                granted = capability_granted(await integrations.evaluate_capability_eligibility(capability))
            except (PlanReceiptError, InvalidExecutionJSON, RecursionError):
                raise PermissionError("AAI_TOOL_DENIED") from None
            if not granted:
                raise PermissionError("AAI_TOOL_DENIED")
            if not await store.heartbeat(job, worker_id, 30):
                raise PermissionError("AAI_LEASE_LOST")

        async def invoke_sandbox(step):
            marker_started = False
            denied = SimpleNamespace(success=False, result=None, error="AAI_TOOL_DENIED")
            try:
                operation = ToolOutput.model_validate(step["arguments"]["operation"])
                if operation.tool != step["capability"] or not CAPABILITIES[operation.tool].agent_grant:
                    return denied

                # Sample before entering the four-second socket exchange. A
                # successful response must still pass authorization and lease
                # checks, even when no further work can be admitted.
                if not await rpc.ready():
                    raise WorkerUnavailable("AAI_CAPACITY_LOST")
                async with asyncio.timeout(3), capacity_changed:
                    await capacity_changed.wait_for(
                        lambda: len(active_slots) < min(integrations.parallel_limit, rpc.parallel_limit)
                    )
                    active_slots.add(step["id"])

                async def authorize(workspace):
                    await authorize_step(step, workspace)

                invocation = uuid5(job.id, step["id"])
                digest = sha256(operation.input.encode()).hexdigest()

                async def before_dispatch():
                    # PostgreSQL serializes the first effect marker and all sibling
                    # receipts. An uncertain reply cannot authorize a socket write.
                    nonlocal marker_started
                    check_deadline()
                    if len(active_slots) > rpc.parallel_limit:
                        raise WorkerUnavailable("AAI_CAPACITY_LOST")
                    marker_started = True
                    expected = {"job": str(job.id), "worker": str(worker_id), "fence": job.fence,
                                "plan": bundle["plan"].plan_id, "step": step["id"],
                                "invocation": str(invocation), "capability": operation.tool}
                    try:
                        receipt = decode_execution_json(await rpc("begin_aai_sandbox_dispatch", {
                            **WorkerStore.binding(job, worker_id), "p_plan": expected["plan"],
                            "p_step": step["id"], "p_invocation": str(invocation),
                            "p_capability": operation.tool, "p_input_digest": digest,
                        }))
                    except (WorkerUnavailable, TypeError, ValueError, RecursionError):
                        raise JobFailure("AAI_DISPATCH_UNCONFIRMED") from None
                    if receipt != expected or type(receipt["fence"]) is not int:
                        raise JobFailure("AAI_DISPATCH_UNCONFIRMED")

                reply = await registry.execute(
                    ToolRequest(invocation_id=invocation, payload_digest=digest,
                                workspace_id=job.workspace_id, name=operation.tool,
                                input=operation.input),
                    authorize=authorize, on_dispatch=check_deadline, before_dispatch=before_dispatch,
                )
                return SimpleNamespace(success=reply.error is None and reply.data is not None,
                                       result=reply.data, error=reply.error)
            except (PermissionError, ValueError, KeyError, TypeError):
                if marker_started:
                    raise JobFailure("AAI_DISPATCH_UNCONFIRMED") from None
                return denied
            except ToolUnavailable as exc:
                if marker_started:
                    raise JobFailure("AAI_DISPATCH_UNCONFIRMED") from None
                error = "INVALID_INPUT" if str(exc) == "INVALID_INPUT" else "AAI_TOOL_UNAVAILABLE"
                return SimpleNamespace(success=False, result=None, error=error)
            except (TimeoutError, WorkerUnavailable, httpx.HTTPError):
                if marker_started:
                    raise JobFailure("AAI_DISPATCH_UNCONFIRMED") from None
                return SimpleNamespace(success=False, result=None, error="AAI_TOOL_UNAVAILABLE")

            finally:
                # No marker attempt means this slot never held a socket write.
                # Uncertain writes stay reserved until the attempt terminates.
                if not marker_started:
                    async with capacity_changed:
                        active_slots.discard(step["id"])
                        capacity_changed.notify_all()

        async def run_sandbox(step):
            first = await invoke_sandbox(step)
            if first.error != "AAI_TOOL_UNAVAILABLE":
                return first
            # invoke_sandbox raises on every uncertain marker or write. The
            # database independently rules out any dispatch on any lease.
            await check_ownership()
            try:
                answer = decode_execution_json(await rpc("reserve_aai_preflight_retry", {
                    **WorkerStore.binding(job, worker_id), "p_plan": plan.plan_id, "p_step": step["id"],
                }))
            except (WorkerUnavailable, TypeError, ValueError, RecursionError):
                return first
            if (answer != {"job": str(job.id), "fence": job.fence, "plan": plan.plan_id,
                           "step": step["id"], "allowed": True}
                    or type(answer["fence"]) is not int or answer["allowed"] is not True):
                return first
            await asyncio.sleep(0.25)
            await check_ownership()
            return await invoke_sandbox(step)

        integrations.run_sandbox = run_sandbox
        try:
            if not await rpc.ready():
                raise JobFailure("AAI_CAPACITY_UNAVAILABLE", retryable=True)
        except WorkerUnavailable:
            raise JobFailure("AAI_CAPACITY_UNKNOWN", retryable=True) from None
        integrations.parallel_limit = rpc.parallel_limit
        integrations.current_width = lambda: rpc.parallel_limit
        orchestrator = AAIOrchestrator(integrations, require_persistence=True)
        try:
            bundle = await orchestrator.prepare_execution(
                objective, str(job.workspace_id), str(job.actor_id)
            )
        except (PlanReceiptError, InvalidExecutionJSON, RecursionError):
            raise JobFailure("AAI_PLAN_UNCONFIRMED") from None
        except httpx.HTTPStatusError as exc:
            code = exc.response.status_code
            raise JobFailure("AAI_PLAN_RPC_REJECTED", retryable=code >= 500 or code == 429) from None
        except (httpx.TransportError, TimeoutError):
            raise JobFailure("AAI_PLAN_RPC_UNAVAILABLE", retryable=True) from None
        status = bundle.get("status") if isinstance(bundle, dict) else None
        if status == "failed":
            # Authoritative validation failure; a retry cannot fix it.
            raise JobFailure("AAI_PLAN_VALIDATION_FAILED")
        if status == "limited":
            await check_ownership()
            # Explicit capability-limitation outcome: not an error, and never a
            # fabricated executable plan.
            return bundle
        if status != "planned":
            raise JobFailure("AAI_PLAN_UNAVAILABLE")
        # Execute only the validated, fully capability-resolved plan; the
        # PlanValidator, capability eligibility and runtime compatibility have
        # already been enforced and persisted before this point.
        approved_steps = {s["id"]: deepcopy(s) for s in bundle["plan"].steps if s.get("executable") is True}
        integrations.authorize_step = authorize_step
        plan = bundle["plan"]
        await check_ownership()
        try:
            bound = decode_execution_json(await rpc("bind_aai_attempt", {
                **WorkerStore.binding(job, worker_id), "p_plan": plan.plan_id,
                "p_width": integrations.parallel_limit,
            }))
            expected = {"job": str(job.id), "fence": job.fence, "plan": plan.plan_id,
                        "steps": len(plan.steps), "width": integrations.parallel_limit}
            if bound != expected or any(type(bound[k]) is not int for k in ("fence", "steps", "width")):
                raise JobFailure("AAI_ATTEMPT_UNCONFIRMED")
        except (WorkerUnavailable, ValueError, TypeError, RecursionError):
            raise JobFailure("AAI_ATTEMPT_UNCONFIRMED") from None
        engine = AAIExecutionEngine(integrations)
        try:
            execution = await engine.execute_plan(
                bundle["plan"], bundle["agents"], bundle["dependency_graph"], bundle["budget"],
                objective_version=objective.version,
            )
        except ExecutionReceiptError as exc:
            # A step may already have run. Do not automatically repeat its effects.
            code = str(exc)
            if code not in ("AAI_DELEGATION_UNCONFIRMED", "AAI_JOIN_UNCONFIRMED"):
                code = "AAI_STEP_UNCONFIRMED"
            raise JobFailure(code) from None
        await check_ownership()
        # Once step outcomes are committed the original plan is never replayed.
        outcomes = execution["results"]
        if not execution["evaluation"]["complete"]:
            execution["evaluation"]["recovery"] = await engine.review_recovery(
                bundle["plan"], objective.version, outcomes, execution["evidence"]
            )
            await check_ownership()
        return {
            "status": "executed",
            "plan_id": bundle["plan"].plan_id,
            "execution": {
                "success": bool(execution.get("success")),
                "evaluation": execution.get("evaluation"),
                "results": [asdict(r) for r in execution.get("results", [])],
                "observations": execution.get("observations", []),
            },
        }
    return handler


async def dispatch_loop(rpc, stop):
    """Discover authorized pending execution requests and enqueue team_run jobs.

    PostgreSQL remains authoritative: the dispatcher claims requests atomically
    and commits the job enqueue with the request status transition in one
    transaction, so a bounded tick reconciles after any uncertain outcome and
    never replays a particular request after an unknown result.
    """
    from redis_coordination import signal_job
    from durable_worker import WorkerUnavailable
    while not stop.is_set():
        try:
            if not await rpc.ready():
                raise WorkerUnavailable("AAI_CAPACITY_UNAVAILABLE")
            value = decode_execution_json(await rpc("dispatch_aai_execution_requests", {"p_limit": 10}))
            if (not isinstance(value, dict) or type(value.get("dispatched")) is not int
                    or not 0 <= value["dispatched"] <= 20
                    or type(value.get("failed")) is not int or not 0 <= value["failed"] <= 20):
                raise WorkerUnavailable("Invalid dispatch outcome")
            if value["dispatched"]:
                await signal_job()
        except (WorkerUnavailable, ValueError, TypeError):
            # The next bounded tick reconciles against durable state.
            pass
        try:
            await asyncio.wait_for(stop.wait(), timeout=2)
        except TimeoutError:
            pass


async def main():
    if os.getenv("THINKFRAME_AAI_WORKER_ENABLED") != "true":
        raise RuntimeError("AAI worker is disabled")
    origin, key = connection()
    stop = asyncio.Event()
    loop = asyncio.get_running_loop()
    for sig in (signal.SIGTERM, signal.SIGINT):
        try:
            loop.add_signal_handler(sig, stop.set)
        except NotImplementedError:
            signal.signal(sig, lambda *_: loop.call_soon_threadsafe(stop.set))
    headers = {"apikey": key, "Authorization": "Bearer " + key}
    async with httpx.AsyncClient(base_url=origin, headers=headers, trust_env=False,
                                  follow_redirects=False, timeout=30) as client:
        worker_id = uuid4()
        rpc = AAIRPC(client, worker_id)
        store = WorkerStore(rpc)
        worker = DurableWorker(
            store,
            {"team_run": make_aai_handler(client, headers, store, worker_id, rpc)},
            lease_seconds=30,
            worker_id=worker_id,
        )
        async with asyncio.TaskGroup() as tasks:
            tasks.create_task(worker.serve(stop))
            tasks.create_task(dispatch_loop(rpc, stop))


if __name__ == "__main__":
    asyncio.run(main())