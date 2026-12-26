"""Custom provider-neutral bounded plan executor. No tools or model-selected permissions."""
import asyncio
import json
from collections.abc import Awaitable, Callable, Mapping
from dataclasses import dataclass
from typing import Protocol

from agent_plan import Plan, Task
from durable_worker import JobFailure
from provider_contracts import ExecutionRequest, ExecutionResponse


class TextGateway(Protocol):
    async def execute(self, request: ExecutionRequest) -> ExecutionResponse: ...


@dataclass(frozen=True, slots=True)
class EngineBudget:
    step_limit: int
    unit_limit: int
    timeout_seconds: int
    output_bytes_per_step: int = 1024

    def __post_init__(self):
        if (type(self.step_limit) is not int or not 1 <= self.step_limit <= 25
                or type(self.unit_limit) is not int or not 1024 <= self.unit_limit <= 65536
                or type(self.timeout_seconds) is not int or not 1 <= self.timeout_seconds <= 120
                or type(self.output_bytes_per_step) is not int or not 1 <= self.output_bytes_per_step <= 8192):
            raise ValueError("Invalid engine budget")


@dataclass(frozen=True, slots=True)
class EngineResult:
    outputs: Mapping[str, str]
    total_units: int
    last_output: str


async def drive_plan(
    plan: Plan, *, step_limit: int, allowed_actions: frozenset[str],
    execute: Callable[[Task], Awaitable[None]] | None = None,
    execute_batch: Callable[[tuple[Task, ...]], Awaitable[None]] | None = None,
    concurrency: int = 1, completed: frozenset[str] = frozenset(),
) -> None:
    """Shared graph driver for synthetic, local and separately governed execution.

    A node becomes complete only after the supplied callback returns from its
    authorization, bounded execution and recording boundary. The graph has no
    authority to select providers, credentials, tools or permissions.
    """
    from agent_graph import drive_batches

    plan = Plan.from_proposal({"version": 1, "tasks": [
        {"id": task.task_id, "action": task.action, "after": sorted(task.dependencies)}
        for task in plan.tasks]}, step_limit=step_limit)
    if not allowed_actions or any(task.action not in allowed_actions for task in plan.tasks):
        raise JobFailure("INVALID_AGENT_PLAN")
    if (execute is None) == (execute_batch is None) or (execute is not None and concurrency != 1):
        raise JobFailure("INVALID_AGENT_EXECUTOR")
    remaining = len(plan.tasks) - len(completed)
    finished = set(completed)
    plan.ready(completed=completed, running=frozenset(), concurrency=concurrency)

    async def next_batch():
        ready = plan.ready(completed=frozenset(finished), running=frozenset(), concurrency=concurrency)
        if not ready:
            raise JobFailure("INVALID_AGENT_PLAN")
        if execute_batch is not None:
            await execute_batch(ready)
        elif execute is not None:
            await execute(ready[0])
        finished.update(task.task_id for task in ready)
        return len(ready)

    await drive_batches(remaining, next_batch)
    if len(finished) != len(plan.tasks):
        raise JobFailure("INVALID_AGENT_PLAN")


async def run_plan(plan: Plan, budget: EngineBudget, gateway: TextGateway, *,
                   allowed_actions: frozenset[str],
                   build_request: Callable[[Task, Mapping[str, str]], ExecutionRequest],
                   reauthorize: Callable[[], Awaitable[None]],
                   record: Callable[[Task, int, str, int, int], Awaitable[None]],
                   initial_units: int = 0, planner_request: ExecutionRequest | None = None) -> EngineResult:
    """Executor, not an authorization grant. Each step uses the governed gateway.

    Durable callers must reauthorize from the current lease/identity before every
    dispatch and fence each recorded result. No retry of an uncertain effect.
    Input/output byte budgets supplement, never replace, provider token quotas.
    """
    plan = Plan.from_proposal({"version": 1, "tasks": [
        {"id": t.task_id, "action": t.action, "after": sorted(t.dependencies)}
        for t in plan.tasks]}, step_limit=budget.step_limit)
    if not allowed_actions or any(t.action not in allowed_actions for t in plan.tasks):
        raise JobFailure("INVALID_AGENT_PLAN")
    outputs: dict[str, str] = {}
    last = ""
    if type(initial_units) is not int or not 0 <= initial_units < budget.unit_limit:
        raise JobFailure("AGENT_BUDGET_EXHAUSTED")
    total = initial_units
    binding = ((planner_request.workspace_id, planner_request.user_id, planner_request.model, planner_request.credential)
               if planner_request is not None else None)
    seen_requests = {planner_request.request_id} if planner_request is not None else set()
    async def execute_step(task: Task):
        nonlocal binding, total, last
        await reauthorize()
        request = build_request(task, {k: outputs[k] for k in sorted(task.dependencies)})
        request = ExecutionRequest.model_validate(request.model_dump())
        scope = (request.workspace_id, request.user_id, request.model, request.credential)
        if binding is None:
            binding = scope
        if scope != binding or request.request_id in seen_requests:
            raise JobFailure("INVALID_AGENT_SCOPE")
        seen_requests.add(request.request_id)
        units = sum(len(m.content.encode("utf-8")) for m in request.messages)
        if total + units + budget.output_bytes_per_step > budget.unit_limit:
            raise JobFailure("AGENT_BUDGET_EXHAUSTED")
        response = await gateway.execute(request)
        text = response.text
        output = len(text.encode("utf-8"))
        if not 1 <= output <= budget.output_bytes_per_step or response.finish.reason != "stop":
            raise JobFailure("INVALID_AGENT_OUTPUT")
        await reauthorize()
        await record(task, len(outputs) + 1, text, units, output)
        outputs[task.task_id] = text
        total += units + output
        last = text
    try:
        async with asyncio.timeout(budget.timeout_seconds):
            await drive_plan(plan, step_limit=budget.step_limit,
                             allowed_actions=allowed_actions, execute=execute_step)
    except TimeoutError:
        raise JobFailure("AGENT_DEADLINE_EXCEEDED") from None
    return EngineResult(dict(outputs), total, last)


def parse_model_plan(text: str, *, step_limit: int, allowed_actions: frozenset[str]) -> Plan:
    """Only bounded JSON and the server's allowlisted actions; no executable code."""
    if not isinstance(text, str) or len(text.encode("utf-8")) > 16384:
        raise JobFailure("INVALID_AGENT_PLAN")

    def unique_pairs(items):
        result = {}
        for key, value in items:
            if key in result:
                raise ValueError("Duplicate plan field")
            result[key] = value
        return result

    try:
        plan = Plan.from_proposal(json.loads(text, object_pairs_hook=unique_pairs), step_limit=step_limit)
        if not allowed_actions or any(t.action not in allowed_actions for t in plan.tasks):
            raise ValueError("Unapproved action")
    except (ValueError, TypeError, RecursionError):
        raise JobFailure("INVALID_AGENT_PLAN") from None
    return plan


async def run_model_planned_agent(
    planner_request: ExecutionRequest, budget: EngineBudget, gateway: TextGateway, *,
    allowed_actions: frozenset[str],
    build_request: Callable[[Task, Mapping[str, str]], ExecutionRequest],
    reauthorize: Callable[[], Awaitable[None]],
    record_plan: Callable[[Plan, int], Awaitable[None]],
    record: Callable[[Task, int, str, int, int], Awaitable[None]],
) -> EngineResult:
    """Model-proposed planning with a mandatory durable plan-record callback.

    A planner request counts against the total step and byte budgets.
    The request is server-built, not a model-selected provider or credential.
    Callers must supply a gateway enforcing provider token and cost policy.
    Only after fencing the plan can its allowlisted text steps run.
    """
    if budget.step_limit < 2:
        raise JobFailure("AGENT_BUDGET_EXHAUSTED")
    planner_request = ExecutionRequest.model_validate(planner_request.model_dump())
    input_units = sum(len(m.content.encode("utf-8")) for m in planner_request.messages)
    planner_bound = min(16384, budget.output_bytes_per_step)
    if input_units + planner_bound + budget.output_bytes_per_step >= budget.unit_limit:
        raise JobFailure("AGENT_BUDGET_EXHAUSTED")
    try:
        async with asyncio.timeout(budget.timeout_seconds):
            await reauthorize()
            response = await gateway.execute(planner_request)
            output_units = len(response.text.encode("utf-8"))
            if not 1 <= output_units <= planner_bound or response.finish.reason != "stop":
                raise JobFailure("INVALID_AGENT_PLAN")
            plan = parse_model_plan(response.text, step_limit=budget.step_limit-1, allowed_actions=allowed_actions)
            used = input_units + output_units
            await reauthorize()
            await record_plan(plan, used)
            return await run_plan(plan, EngineBudget(budget.step_limit-1, budget.unit_limit,
                budget.timeout_seconds, budget.output_bytes_per_step), gateway,
                allowed_actions=allowed_actions, build_request=build_request,
                reauthorize=reauthorize, record=record, initial_units=used, planner_request=planner_request)
    except TimeoutError:
        raise JobFailure("AGENT_DEADLINE_EXCEEDED") from None
