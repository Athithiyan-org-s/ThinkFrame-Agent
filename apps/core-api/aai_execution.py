"""AAI Execution Pipeline - Dynamic teams, tool integration, observe/evaluate/replan.

Implements AAI-05 through AAI-07:
- AAI-05: Dynamic team allocation, parallel/sequential execution, bounded delegation and fan-in
- AAI-06: Tool integration, isolated Rust execution, scoped knowledge and memory
- AAI-07: Observe/evaluate/replan, cancellation, recovery, fencing and Redis/Go dispatch coordination

All operations are caller-authenticated, workspace-scoped, and PostgreSQL-authoritative.
No Ollama dependency.
"""
import asyncio
from graphlib import TopologicalSorter
import json
import re
from time import monotonic_ns
from dataclasses import dataclass, field
from datetime import datetime, timezone
from enum import StrEnum
from typing import Any, Literal, Optional
from uuid import UUID, uuid4

import httpx
from execution_json import decode_execution_json
from fastapi import HTTPException, Response
from aai_deliverables import DeliverableQuery, dashboard_run, project, publish, read_artifacts, run_summary
from local_run_contracts import local_database
from durable_worker import JobFailure, WorkerUnavailable
from pydantic import BaseModel, ConfigDict, Field

try:  # redis is an optional dispatch-coordination dependency
    import redis.asyncio as redis
except ImportError:  # absent redis must not break module import
    redis = None

from aai_pipeline import (
    AAIOrchestrator,
    StructuredPlan,
    PERMISSION_UNAVAILABLE,
    PlanReceiptError,
    PlanStatus,
    runnable_plan,
    AgentIdentity,
    DependencyGraph,
    RootBudget,
    get_aai_orchestrator,
)
from autonomous_executor_integrations import ExecutorIntegrations, get_executor_integrations
from mcp_tools import execute_mcp_tool, list_mcp_tools


async def _dispatch_step(scope, step):
    if step.get("source") == "rust":
        return await scope.run_sandbox(step)
    authorize = getattr(scope, "authorize_step", None)
    if step.get("source") != "mcp" or not callable(authorize):
        raise PermissionError("AAI_TOOL_DENIED")
    try:
        await authorize(step, scope.workspace)
    except JobFailure:
        raise
    except Exception:
        raise PermissionError("AAI_TOOL_DENIED") from None
    return await execute_mcp_tool(
        tool_id=step["capability"], arguments=step.get("arguments", {}),
        workspace_id=str(scope.workspace), actor_id=str(scope.actor),
    )


class ExecutionPhase(StrEnum):
    initialization = "initialization"
    team_allocation = "team_allocation"
    parallel_execution = "parallel_execution"
    sequential_execution = "sequential_execution"
    delegation = "delegation"
    fan_in = "fan_in"
    evaluation = "evaluation"
    replanning = "replanning"
    completion = "completion"


class StepStatus(StrEnum):
    pending = "pending"
    running = "running"
    completed = "completed"
    failed = "failed"
    cancelled = "cancelled"
    skipped = "skipped"


class DelegationType(StrEnum):
    parallel = "parallel"
    sequential = "sequential"
    conditional = "conditional"
    synthesis = "synthesis"


@dataclass(frozen=True)
class ExecutionStep:
    step_id: str
    plan_step_id: str
    agent_id: str
    capability: str
    arguments: dict
    status: StepStatus = StepStatus.pending
    started_at: datetime | None = None
    completed_at: datetime | None = None
    result: dict | None = None
    error: str | None = None
    tokens_used: int = 0
    vram_used_mb: int = 0
    retry_count: int = 0


@dataclass(frozen=True)
class Delegation:
    delegation_id: str
    parent_step_id: str
    child_steps: list[str]
    delegation_type: DelegationType
    condition: str | None = None
    created_at: datetime = field(default_factory=lambda: datetime.now(timezone.utc))
    completed_at: datetime | None = None


@dataclass(frozen=True)
class ExecutionResult:
    step_id: str
    success: bool
    result: dict | None = None
    error: str | None = None
    tokens_used: int = 0
    vram_used_mb: int = 0
    execution_time_ms: int = 0

    @property
    def status(self) -> StepStatus:
        if self.success:
            return StepStatus.completed
        if self.error in ("DEPENDENCY_BLOCKED", "NO_AGENT_ASSIGNED", "OPTIONAL_UNAVAILABLE"):
            return StepStatus.skipped
        return StepStatus.failed


@dataclass(frozen=True)
class FanInResult:
    delegation_id: str
    child_results: list[ExecutionResult]
    aggregated_result: dict | None = None
    success: bool = True


@dataclass(frozen=True)
class ReplanTrigger:
    trigger_type: Literal["failure", "timeout", "budget_exceeded", "cancellation", "recovery"]
    failed_step_id: str | None = None
    reason: str = ""
    context: dict = field(default_factory=dict)


class TeamAllocator:
    """Allocates and manages dynamic teams for plan execution."""

    def __init__(self, integrations: ExecutorIntegrations):
        self._integrations = integrations
        self._active_teams: dict[str, list[AgentIdentity]] = {}

    async def allocate_team(
        self,
        plan: StructuredPlan,
        available_agents: list[AgentIdentity],
    ) -> dict[str, list[AgentIdentity]]:
        """Allocate agents to plan steps based on capabilities and budget."""
        allocations = {}
        for agent in available_agents:
            if agent.plan_id != plan.plan_id:
                raise ValueError("Foreign agent assignment")
            assigned = [step for step in plan.steps if step["id"] in agent.assigned_steps]
            if (not assigned or len(assigned) != len(agent.assigned_steps)
                    or len({item.get("source") for item in assigned}) != 1
                    or agent.capabilities != [agent.role]
                    or sum(s.get("estimated_tokens", 0) for s in assigned) > agent.budget_tokens
                    or max((s.get("estimated_vram_mb", 0) for s in assigned), default=0) > agent.budget_vram_mb):
                raise ValueError("Invalid agent budget or assignment")
            for step in assigned:
                if (step.get("executable") is False or step["capability"] not in agent.capabilities
                        or step["id"] in allocations):
                    raise ValueError("Ambiguous or incompatible assignment")
                allocations[step["id"]] = [agent]

        return allocations

    async def execute_parallel(
        self,
        step_allocations: dict[str, list[AgentIdentity]],
        plan: StructuredPlan,
        integrations: ExecutorIntegrations,
        *, record=None,
    ) -> list[ExecutionResult]:
        """Drain independent steps and persist each result inside its agent slot."""
        slots = {}
        capacity = asyncio.Semaphore(max(1, min(4, getattr(integrations, "parallel_limit", 1))))
        device = asyncio.Lock()
        async def run(agent, step):
            async with slots.setdefault(agent.agent_id, asyncio.Lock()), capacity:
                if step.get("estimated_vram_mb", 0):
                    async with device:
                        result = await self._execute_step(agent, step, integrations)
                else:
                    result = await self._execute_step(agent, step, integrations)
                if result.step_id != step["id"]:
                    raise ExecutionReceiptError("AAI_STEP_UNCONFIRMED")
                if record is not None:
                    await record(result)
                return result

        tasks = []
        for step_id, agents in step_allocations.items():
            if agents:
                step = next(s for s in plan.steps if s["id"] == step_id)
                tasks.append(run(agents[0], step))

        # Drain this wave before propagating cancellation or loss of ownership.
        results = await asyncio.gather(*tasks, return_exceptions=True)
        for result in results:
            if isinstance(result, BaseException):
                raise result
        return results

    async def execute_ready(self, pending, plan, allocations, record, join):
        """Release descendants by receipt, with one task per identity and one GPU slot."""
        scope = self._integrations
        ceiling = min(4, max(1, getattr(scope, "parallel_limit", 1)))
        width = getattr(scope, "current_width", lambda: ceiling)
        steps = {step["id"]: step for step in plan.steps}
        order = {key: index for index, key in enumerate(steps)}
        optional = {key for key, step in steps.items() if step.get("arguments", {}).get("required", True) is False}
        depth = dict.fromkeys(steps, 1)
        for child in reversed(list(TopologicalSorter(plan.dependencies).static_order())):
            for parent in plan.dependencies[child]:
                # Only required descendants can extend a required critical path.
                if (child in optional) == (parent in optional):
                    depth[parent] = max(depth[parent], depth[child] + 1)

        def priority(key):
            return key in optional, -depth[key], order[key]

        ready, running, completed = set(), {}, {}

        async def run(key):
            parents = plan.dependencies[key]
            if len(parents) > 1:
                await join(key)
            if any(not completed[k].success for k in parents):
                result = ExecutionResult(key, False, error="DEPENDENCY_BLOCKED")
            elif key not in allocations:
                reason = "OPTIONAL_UNAVAILABLE" if steps[key].get("executable") is False else "NO_AGENT_ASSIGNED"
                result = ExecutionResult(key, False, error=reason)
            else:
                result = await self._execute_step(allocations[key][0], steps[key], scope)
            if result.step_id != key:
                raise ExecutionReceiptError("AAI_STEP_UNCONFIRMED")
            await record(result)
            return result

        try:
            while pending.is_active():
                ready.update(pending.get_ready())
                occupied = {pair[0] for pair in running.values()}
                gpu_busy = any(pair[1] for pair in running.values())
                # A drop to zero still permits a single preflight. Authorization
                # verifies live capacity again before any actual socket write.
                limit = min(ceiling, max(1, width()))
                for key in sorted(ready, key=priority):
                    if len(running) >= limit:
                        break
                    agent = allocations[key][0].agent_id if key in allocations else None
                    gpu = bool(steps[key].get("estimated_vram_mb", 0))
                    if (agent is not None and agent in occupied) or (gpu and gpu_busy):
                        continue
                    ready.remove(key)
                    occupied.add(agent)
                    gpu_busy |= gpu
                    running[asyncio.create_task(run(key))] = (agent, gpu)
                if not running:
                    raise ExecutionReceiptError("AAI_STEP_UNCONFIRMED")
                finished, _ = await asyncio.wait(running, return_when=asyncio.FIRST_COMPLETED)
                for task in finished:
                    running.pop(task)
                    outcome = task.result()
                    completed[outcome.step_id] = outcome
                    pending.done(outcome.step_id)
        except asyncio.CancelledError:
            for task in running:
                task.cancel()
            raise
        finally:
            # On a sibling failure drain already authorized work before
            # releasing its fences. Never admit a replacement on uncertainty.
            if running:
                await asyncio.gather(*running, return_exceptions=True)
        return [completed[key] for key in steps]

    async def _execute_step(
        self,
        agent: AgentIdentity,
        step: dict,
        integrations: ExecutorIntegrations,
    ) -> ExecutionResult:
        """Only confirmed, within-budget outcomes can release descendants."""
        start_time = monotonic_ns()
        step_id = step["id"]

        def outcome(success, **fields):
            elapsed = monotonic_ns() - start_time
            return ExecutionResult(step_id=step_id, success=success,
                                   execution_time_ms=elapsed // 1_000_000, **fields)

        try:
            result = await _dispatch_step(integrations, step)
            error = getattr(result, "error", None)
            if result.success is False:
                safe_errors = ("AAI_TOOL_DENIED", "AAI_TOOL_UNAVAILABLE", "INVALID_INPUT",
                               "INVALID_JSON", "JSON_OBJECT_REQUIRED", "JSON_KEYS_EXCEED_BOUND",
                               "TOOL_NOT_ALLOWED", "INVALID_MEDIA_SAMPLE", "INVALID_MEDIA_DESIGN")
                return outcome(False, error=error if error in safe_errors else "AAI_TOOL_FAILED")
            if result.success is not True or result.result is None or error is not None:
                return outcome(False, error="AAI_INVALID_TOOL_RESULT")

            data = result.result if isinstance(result.result, dict) else {}
            tokens = data.get("tokens_used", 0)
            vram = data.get("vram_used_mb", 0)
            if any(type(n) is not int or not 0 <= n <= 2147483647 for n in (tokens, vram)):
                return outcome(False, error="AAI_INVALID_TOOL_USAGE")
            if (tokens > step.get("estimated_tokens", 0)
                    or vram > step.get("estimated_vram_mb", 0)):
                return outcome(False, error="AAI_STEP_BUDGET_EXCEEDED",
                               tokens_used=tokens, vram_used_mb=vram)
            return outcome(True, result=result.result, tokens_used=tokens, vram_used_mb=vram)
        except JobFailure:
            raise
        except PermissionError:
            return outcome(False, error="AAI_TOOL_DENIED")
        except Exception:
            # Never copy backend exceptions into the ledger or user-facing drafts.
            return outcome(False, error="AAI_TOOL_FAILED")


class SequentialExecutor:
    """Executes steps sequentially with dependency management."""

    def __init__(self, integrations: ExecutorIntegrations):
        self._integrations = integrations

    async def execute(
        self,
        plan: StructuredPlan,
        dependency_graph: DependencyGraph,
        agent_allocations: dict[str, list[AgentIdentity]],
    ) -> list[ExecutionResult]:
        """Execute steps in topological order."""
        results = []
        completed_steps = set()

        for step_id in dependency_graph.topological_order:
            step = next(s for s in plan.steps if s["id"] == step_id)
            
            # Check if dependencies are satisfied
            deps = dependency_graph.edges
            step_deps = [dep for dep, target in dependency_graph.edges if target == step_id]
            if not all(dep in completed_steps for dep in step_deps):
                # Keep independent branches runnable after a predecessor fails.
                continue

            # Get assigned agent
            agents = agent_allocations.get(step_id, [])
            if not agents:
                results.append(ExecutionResult(
                    step_id=step_id,
                    success=False,
                    error="No agent assigned",
                ))
                continue

            agent = agents[0]
            step_data = next(s for s in plan.steps if s["id"] == step_id)

            # Execute step
            result = await self._execute_step(agent, step_data, None)
            results.append(result)

            if result.success:
                completed_steps.add(step_id)

        return results

    async def _execute_step(
        self,
        agent: AgentIdentity,
        step: dict,
        integrations: Optional[ExecutorIntegrations],
    ) -> ExecutionResult:
        """Execute a single step."""
        start_time = monotonic_ns()
        step_id = step["id"]
        capability = step.get("capability", "")
        arguments = step.get("arguments", {})

        try:
            # Execution is scoped to the originating objective's trusted
            # workspace/actor from the durable record, never the agent identity.
            scope = integrations or self._integrations
            result = await _dispatch_step(scope, step)

            exec_time = (monotonic_ns() - start_time) // 1_000_000

            if result.success:
                return ExecutionResult(
                    step_id=step_id,
                    success=True,
                    result=result.result,
                    execution_time_ms=exec_time,
                )
            else:
                return ExecutionResult(
                    step_id=step_id,
                    success=False,
                    error=result.error,
                    execution_time_ms=exec_time,
                )
        except Exception as exc:
            return ExecutionResult(
                step_id=step_id,
                success=False,
                error=str(exc),
            )


class DelegationManager:
    """Manages bounded delegation and fan-in operations."""

    def __init__(self, integrations: ExecutorIntegrations):
        self._integrations = integrations
        self._active_delegations: dict[str, Delegation] = {}

    async def record_join(self, plan_id, step_id, predecessors, seen):
        """Record the barrier for a multi-input step without repeating its children.

        Only the prerequisite step receipts are aggregated. Success here
        means the inputs were confirmed, not that the downstream step ran.
        """
        key = str(uuid4())
        success = all(item["success"] for item in predecessors)
        try:
            delegation = await self._integrations.record_delegation(
                plan_id=plan_id, delegation_id=key, parent_step_id=step_id,
                child_steps=[item["step_id"] for item in predecessors],
                delegation_type="synthesis", condition=None,
                status="completed" if success else "failed",
            )
            if (not isinstance(delegation, dict) or delegation.get("state") != "recorded"
                    or delegation.get("plan_id") != plan_id or delegation.get("delegation_id_str") != key
                    or delegation.get("delegation_type") != "synthesis"
                    or not _claim_receipt(delegation.get("delegation_id"), seen)):
                raise ExecutionReceiptError("AAI_DELEGATION_UNCONFIRMED")
            receipt = await self._integrations.record_fan_in_result(
                delegation_id=delegation["delegation_id"], child_results=predecessors,
                aggregated_result={"plan_id": plan_id, "step_id": step_id,
                                   "confirmed_inputs": len(predecessors)}, success=success,
            )
        except (TimeoutError, httpx.HTTPError, ValueError, TypeError, KeyError):
            raise ExecutionReceiptError("AAI_JOIN_UNCONFIRMED") from None
        if (not isinstance(receipt, dict) or receipt.get("state") != "recorded"
                or receipt.get("delegation_id") != delegation["delegation_id"]
                or receipt.get("success") is not success
                or not _claim_receipt(receipt.get("fan_in_id"), seen)):
            raise ExecutionReceiptError("AAI_JOIN_UNCONFIRMED")
        return receipt["fan_in_id"]

    async def create_delegation(
        self,
        parent_step_id: str,
        child_step_ids: list[str],
        delegation_type: DelegationType,
        condition: str | None = None,
    ) -> Delegation:
        """Create a new delegation."""
        delegation = Delegation(
            delegation_id=str(uuid4()),
            parent_step_id=parent_step_id,
            child_steps=child_step_ids,
            delegation_type=delegation_type,
            condition=condition,
        )
        self._active_delegations[delegation.delegation_id] = delegation
        return delegation

    async def execute_delegation(
        self,
        delegation: Delegation,
        plan: StructuredPlan,
        agent_allocations: dict[str, list[AgentIdentity]],
        integrations: ExecutorIntegrations,
    ) -> FanInResult:
        """Execute a delegation and perform fan-in."""
        child_results = []

        if delegation.delegation_type == DelegationType.parallel:
            # Execute all child steps in parallel with a single dispatch. Each
            # task is awaited exactly once; exceptions become failed results
            # bound to their originating child step.
            tasks = []
            task_step_ids = []
            for child_step_id in delegation.child_steps:
                agents = agent_allocations.get(child_step_id, [])
                if agents:
                    step = next(s for s in plan.steps if s["id"] == child_step_id)
                    tasks.append(self._execute_child_step(agents[0], step))
                    task_step_ids.append(child_step_id)

            gathered = await asyncio.gather(*tasks, return_exceptions=True)
            child_results = []
            for i, result in enumerate(gathered):
                if isinstance(result, ExecutionResult):
                    child_results.append(result)
                else:
                    child_results.append(ExecutionResult(
                        step_id=task_step_ids[i],
                        success=False,
                        error=str(result),
                    ))

        elif delegation.delegation_type == DelegationType.sequential:
            # Execute child steps sequentially
            for child_step_id in delegation.child_steps:
                agents = agent_allocations.get(child_step_id, [])
                if agents:
                    step = next(s for s in plan.steps if s["id"] == child_step_id)
                    result = await self._execute_child_step(agents[0], step)
                    child_results.append(result)
                    if not result.success:
                        break  # Stop on failure

        elif delegation.delegation_type == DelegationType.conditional:
            # Execute based on condition (simplified)
            pass

        elif delegation.delegation_type == DelegationType.synthesis:
            # Execute synthesis step after all children complete
            pass

        # Fan-in: aggregate results
        aggregated = self._aggregate_results(child_results, delegation.delegation_type)
        success = all(r.success for r in child_results)

        delegation.completed_at = datetime.now(timezone.utc)

        return FanInResult(
            delegation_id=delegation.delegation_id,
            child_results=child_results,
            aggregated_result=aggregated,
            success=success,
        )

    async def _execute_child_step(self, agent: AgentIdentity, step: dict) -> ExecutionResult:
        """Execute a child step."""
        start_time = monotonic_ns()
        step_id = step["id"]
        capability = step.get("capability", "")
        arguments = step.get("arguments", {})

        try:
            result = await _dispatch_step(self._integrations, step)

            exec_time = (monotonic_ns() - start_time) // 1_000_000

            if result.success:
                return ExecutionResult(
                    step_id=step_id,
                    success=True,
                    result=result.result,
                    execution_time_ms=exec_time,
                )
            else:
                return ExecutionResult(
                    step_id=step_id,
                    success=False,
                    error=result.error,
                    execution_time_ms=exec_time,
                )
        except Exception as exc:
            return ExecutionResult(
                step_id=step_id,
                success=False,
                error=str(exc),
            )

    def _aggregate_results(
        self,
        child_results: list[ExecutionResult],
        delegation_type: DelegationType,
    ) -> dict | None:
        """Aggregate child results based on delegation type."""
        if not child_results:
            return None

        if delegation_type == DelegationType.synthesis:
            # Combine all results into a synthesis
            return {
                "type": "synthesis",
                "results": [r.result for r in child_results if r.success],
                "errors": [r.error for r in child_results if not r.success],
            }
        elif delegation_type == DelegationType.parallel:
            return {
                "type": "parallel",
                "results": [r.result for r in child_results if r.success],
            }
        elif delegation_type == DelegationType.sequential:
            return {
                "type": "sequential",
                "final_result": child_results[-1].result if child_results else None,
            }
        return {"type": "unknown", "results": [r.result for r in child_results if r.success]}


class ToolIntegrationManager:
    """Manages tool integration with approval, isolation, and knowledge scoping."""

    def __init__(self, integrations: ExecutorIntegrations):
        self._integrations = integrations

    async def execute_with_approval(
        self,
        capability: str,
        arguments: dict,
        workspace_id: str,
        actor_id: str,
    ) -> ExecutionResult:
        """Execute a tool with approval check."""
        # Check approval
        approval = await self._integrations.request_tool_approval(
            tool_name=capability,
            arguments=arguments,
        )

        if not approval.get("approved", False):
            return ExecutionResult(
                step_id="",
                success=False,
                error=f"Tool execution not approved: {approval.get('reason', 'unknown')}",
            )

        # Execute with isolation (via tool_api which handles Rust sandbox)
        try:
            result = await self._integrations.execute_tool(
                tool_name=capability,
                arguments=arguments,
            )
            return ExecutionResult(
                step_id="",
                success=True,
                result=result,
            )
        except Exception as exc:
            return ExecutionResult(
                step_id="",
                success=False,
                error=str(exc),
            )

    async def read_knowledge_scoped(
        self,
        query: str,
        workspace_id: str,
        actor_id: str,
        scope: Literal["personal", "workspace", "shared"] = "workspace",
    ) -> dict:
        """Read knowledge with scoping."""
        return await execute_mcp_tool(
            tool_id="knowledge_search",
            arguments={"query": query, "scope": scope},
            workspace_id=workspace_id,
            actor_id=actor_id,
        )

    async def write_memory_scoped(
        self,
        content: str,
        workspace_id: str,
        actor_id: str,
        scope: Literal["personal", "workspace"] = "workspace",
    ) -> dict:
        """Write memory with scoping."""
        return await execute_mcp_tool(
            tool_id="memory_store",
            arguments={"content": content, "scope": scope},
            workspace_id=workspace_id,
            actor_id=actor_id,
        )


class ObservabilityManager:
    """Manages observability, replanning, cancellation, and recovery."""

    def __init__(self, integrations: ExecutorIntegrations):
        self._integrations = integrations

    async def observe_step(
        self,
        step_id: str,
        result: ExecutionResult,
        plan: StructuredPlan,
    ) -> dict:
        """Observe step execution result."""
        observation = {
            "step_id": step_id,
            "status": result.status.value,
            "success": result.success,
            "error": result.error,
            "tokens_used": result.tokens_used,
            "vram_used_mb": result.vram_used_mb,
            "execution_time_ms": result.execution_time_ms,
            "timestamp": datetime.now(timezone.utc).isoformat(),
        }
        return observation

    async def evaluate_completion(
        self,
        plan: StructuredPlan,
        step_results: list[ExecutionResult],
    ) -> dict:
        """Evaluate if plan is complete."""
        total_steps = len(plan.steps)
        completed = sum(1 for r in step_results if r.success)
        skipped = sum(r.status == StepStatus.skipped for r in step_results)
        failed = sum(r.status == StepStatus.failed for r in step_results)
        passed = {r.step_id for r in step_results if r.success}
        required = {s["id"] for s in plan.steps if s.get("arguments", {}).get("required", True) is not False}
        pending = len(plan.steps) - len(step_results)

        complete = total_steps > 0 and completed == total_steps and pending == 0

        return {
            "complete": complete,
            "completed_steps": completed,
            "failed_steps": failed,
            "skipped_steps": skipped,
            "required_complete": bool(required) and required.issubset(passed),
            "pending_steps": pending,
            "total_steps": total_steps,
        }

    async def review_recovery(self, plan, version, results, evidence):
        """Compute one review-only residual DAG from the committed step receipts."""
        by_id = {r.step_id: r for r in results}
        if (len(results) != len(by_id) or by_id.keys() != plan.dependencies.keys()
                or by_id.keys() != evidence.keys() or not 1 <= len(results) <= 12
                or type(version) is not int or not 1 <= version <= 16):
            raise ExecutionReceiptError("AAI_STEP_UNCONFIRMED")
        # Skipped optional work has no tool error or dispatch. Preserve an
        # explicit eligibility denial from the validated plan for recovery.
        denied = {step["id"] for step in plan.steps if step.get("executable") is False
                  and step.get("unavailable_reason") == PERMISSION_UNAVAILABLE}
        retained, actions, blocked = [], {}, {}
        seen = set()
        for key in TopologicalSorter(plan.dependencies).static_order():
            result = by_id[key]
            receipt = evidence[key]
            if (receipt["step_id"] != key or receipt["success"] is not result.success
                    or not _claim_receipt(receipt["receipt_id"], seen)):
                raise ExecutionReceiptError("AAI_STEP_UNCONFIRMED")
            parents = [parent for parent in plan.dependencies[key] if not by_id[parent].success]
            if bool(parents) != (result.error == "DEPENDENCY_BLOCKED"):
                raise ExecutionReceiptError("AAI_STEP_UNCONFIRMED")
            if parents:
                blocked[key] = parents
            elif result.success:
                retained.append(key)
            elif (result.error in ("AAI_TOOL_DENIED", "TOOL_NOT_ALLOWED")
                  or result.error == "OPTIONAL_UNAVAILABLE" and key in denied):
                actions[key] = "permission"
            elif result.error in ("INVALID_INPUT", "INVALID_JSON", "JSON_OBJECT_REQUIRED", "JSON_KEYS_EXCEED_BOUND"):
                actions[key] = "input"
            elif result.error == "AAI_STEP_BUDGET_EXCEEDED":
                actions[key] = "budget"
            elif result.error in ("AAI_TOOL_UNAVAILABLE", "OPTIONAL_UNAVAILABLE", "NO_AGENT_ASSIGNED"):
                actions[key] = "availability"
            else:
                actions[key] = "review"
        if not actions:
            raise ExecutionReceiptError("AAI_STEP_UNCONFIRMED")
        # No tool input, output, private text or credential belongs in this audit.
        context = {
            "objective_id": plan.objective_id, "version": version,
            "retained": retained, "actions": actions, "blocked": blocked,
            "receipts": {key: item["receipt_id"] for key, item in evidence.items()},
        }
        kind = "budget_exceeded" if "budget" in actions.values() else "failure"
        first = next(key for key in actions if kind == "failure" or actions[key] == "budget")
        try:
            saved = await self._integrations.record_replan_trigger(
                plan_id=plan.plan_id, trigger_type=kind, failed_step_id=first,
                reason="Incomplete tool execution requires review", context=context,
            )
            if (isinstance(saved, dict) and saved.get("state") == "recorded"
                    and saved.get("plan_id") == plan.plan_id and saved.get("trigger_type") == kind
                    and _claim_receipt(saved.get("trigger_id"), seen)):
                return {"state": "review", "trigger_id": saved["trigger_id"]}
        except (httpx.HTTPError, TimeoutError, ValueError, RecursionError):
            pass
        # A missing audit acknowledgement cannot justify repeating the wave.
        return {"state": "unconfirmed"}


class ExecutionFence:
    """Track reservation tokens locally. PostgreSQL owns cross-worker exclusion."""

    def __init__(self, integrations):
        self._fences = {}
        self._integrations = integrations

    async def acquire_fence(self, resource_id: str, execution_id: str) -> bool:
        if resource_id in self._fences:
            return False
        token = str(uuid4())
        # Keep the token until cleanup even if the RPC response is lost.
        self._fences[resource_id] = (execution_id, token)
        acquired = await self._integrations.capability_fence(execution_id, resource_id, token, True)
        if acquired is False:
            del self._fences[resource_id]
            return False
        if acquired is not True:
            raise JobFailure("AAI_FENCE_UNCONFIRMED")
        return True

    async def release_fence(self, resource_id: str, execution_id: str) -> bool:
        owner = self._fences.get(resource_id)
        if owner is None or owner[0] != execution_id:
            return False
        del self._fences[resource_id]
        try:
            return await self._integrations.capability_fence(execution_id, resource_id, owner[1], False) is True
        except (JobFailure, WorkerUnavailable, OSError, httpx.HTTPError):
            # Continue releasing the remaining resources even on partial failure.
            return False

    async def release_all(self, resources: list[str], execution_id: str) -> bool:
        """Drain each owned release once even if the caller loses its lease."""
        if not resources:
            return True
        # Each RPC is bounded by the worker transport. Shield only cleanup,
        # never an action, and keep the client alive until cleanup finishes.
        pending = asyncio.gather(*(
            self.release_fence(resource, execution_id) for resource in reversed(resources)
        ), return_exceptions=True)
        cancelled = False
        while not pending.done():
            try:
                await asyncio.shield(pending)
            except asyncio.CancelledError:
                cancelled = True
        results = pending.result()
        if cancelled:
            raise asyncio.CancelledError
        return all(value is True for value in results)


class RedisDispatcher:
    """Redis-based dispatch coordination for multi-worker scenarios."""

    def __init__(self, redis_url: str = "redis://localhost:6379"):
        self._redis_url = redis_url
        self._redis = None
        self._pubsub = None

    @property
    def available(self) -> bool:
        """True when the optional redis dependency is importable."""
        return redis is not None

    async def connect(self) -> None:
        """Connect to Redis."""
        if redis is None:
            raise RuntimeError("redis is not installed; dispatch coordination unavailable")
        self._redis = redis.from_url(self._redis_url, decode_responses=True)
        self._pubsub = self._redis.pubsub()

    async def dispatch_task(
        self,
        queue: str,
        task: dict,
    ) -> bool:
        """Dispatch a task to a queue."""
        if redis is None:
            return False
        if not self._redis:
            await self.connect()
        try:
            await self._redis.lpush(queue, json.dumps(task))
            return True
        except Exception:
            return False

    async def subscribe(self, channel: str) -> None:
        """Subscribe to a channel."""
        if self._pubsub:
            await self._pubsub.subscribe(channel)

    async def publish(self, channel: str, message: dict) -> int:
        """Publish a message to a channel."""
        if redis is None:
            return 0
        if not self._redis:
            await self.connect()
        try:
            return await self._redis.publish(channel, json.dumps(message))
        except Exception:
            return 0

    async def close(self) -> None:
        """Close connections."""
        if self._pubsub:
            await self._pubsub.unsubscribe()
            await self._pubsub.close()
        if self._redis:
            await self._redis.close()


class ExecutionReceiptError(Exception):
    """A durable write could not be bound to the current execution."""


def _claim_receipt(receipt, seen):
    if not isinstance(receipt, str):
        return False
    try:
        identity = UUID(receipt)
    except ValueError:
        return False
    if not identity.int or identity in seen:
        return False
    seen.add(identity)
    return True


def _draft_receipt(receipt, seen):
    return (isinstance(receipt, dict) and receipt.get("status") == "draft"
            and isinstance(receipt.get("content_digest"), str)
            and re.fullmatch("[0-9a-f]{64}", receipt["content_digest"]) is not None
            and _claim_receipt(receipt.get("artifact_id"), seen))


class AAIExecutionEngine:
    """Main AAI execution engine combining all components."""

    def __init__(self, integrations: ExecutorIntegrations):
        self._integrations = integrations
        self._team_allocator = TeamAllocator(integrations)
        self._sequential_executor = SequentialExecutor(integrations)
        self._delegation_manager = DelegationManager(integrations)
        self._tool_manager = ToolIntegrationManager(integrations)
        self._observability = ObservabilityManager(integrations)
        self._fence = ExecutionFence(integrations)
        self._redis_dispatcher = RedisDispatcher()

    async def review_recovery(self, plan, version, results, evidence):
        return await self._observability.review_recovery(plan, version, results, evidence)

    async def execute_plan(
        self,
        plan: StructuredPlan,
        agents: list[AgentIdentity],
        dependency_graph: DependencyGraph,
        budget: RootBudget,
        *, objective_version: int | None = None,
    ) -> dict:
        """Execute a full plan with all AAI-05/06/07 features."""
        if objective_version is not None and (type(objective_version) is not int or not 1 <= objective_version <= 16):
            raise ValueError("Invalid reviewed revision")
        if (plan.workspace_id != str(self._integrations.workspace)
                or plan.actor_id != str(self._integrations.actor)):
            raise ValueError("Execution scope mismatch")
        if plan.status != PlanStatus.validated or not runnable_plan(plan):
            raise ValueError("Plan is not approved for execution")
        if (len({agent.agent_id for agent in agents}) != len(agents)
                or any(type(n) is not int or n < 0 for agent in agents
                       for n in (agent.budget_tokens, agent.budget_vram_mb))):
            raise ValueError("Invalid execution agents")
        if any(type(step.get(key, 0)) is not int or step.get(key, 0) < 0
               for step in plan.steps for key in ("estimated_tokens", "estimated_vram_mb")):
            raise ValueError("Invalid execution estimate")
        # AAI-05: Team allocation over the plan's actual agent identities.
        allocations = await self._team_allocator.allocate_team(plan, agents)

        step_ids = [step["id"] for step in plan.steps]
        if not step_ids or len(set(step_ids)) != len(step_ids):
            raise ValueError("Invalid execution step identities")

        dependencies = {step["id"]: step.get("depends_on", []) for step in plan.steps}
        edges = [(parent, child) for child, parents in dependencies.items() for parent in parents]
        order = {key: i for i, key in enumerate(dependency_graph.topological_order)}
        executable = {step["id"] for step in plan.steps if step.get("executable") is not False}
        if (set(allocations) != executable
                or len(order) != len(dependency_graph.topological_order) or order.keys() != dependencies.keys()
                or len(set(edges)) != len(edges) or plan.dependencies != dependencies
                or dependency_graph.plan_id != plan.plan_id
                or dependency_graph.nodes != {step["id"]: step for step in plan.steps}
                or sorted(dependency_graph.edges) != sorted(edges)
                or any(parent not in order or order[parent] >= order[child] for parent, child in edges)
                or budget.plan_id != plan.plan_id
                or any(type(n) is not int or n < 0 for n in (
                    budget.total_tokens, budget.total_vram_mb, budget.allocated_tokens,
                    budget.allocated_vram_mb, budget.shared_reserve_tokens, budget.shared_reserve_vram_mb))
                or sum(a.budget_tokens for a in agents) != budget.allocated_tokens
                or max((a.budget_vram_mb for a in agents), default=0) != budget.allocated_vram_mb
                or budget.allocated_tokens + budget.shared_reserve_tokens != budget.total_tokens
                or budget.allocated_vram_mb + budget.shared_reserve_vram_mb != budget.total_vram_mb
                or (budget.total_tokens, budget.total_vram_mb) !=
                   (plan.total_estimated_tokens, plan.total_estimated_vram_mb)
                or sum(step.get("estimated_tokens", 0) for step in plan.steps) > budget.total_tokens
                or max(step.get("estimated_vram_mb", 0) for step in plan.steps) > budget.total_vram_mb):
            raise ValueError("Execution graph or budget mismatch")
        pending = TopologicalSorter(dependencies)
        pending.prepare()

        resources = {f"capability:{s['capability']}" for s in plan.steps if s["id"] in allocations}
        acquired = []
        try:
            for resource in sorted(resources):
                # A cancellation can arrive during the ledger write, after
                # the local fence has been installed. Release checks ownership.
                acquired.append(resource)
                if not await self._fence.acquire_fence(resource, plan.plan_id):
                    acquired.pop()
                    raise JobFailure("AAI_RESOURCE_BUSY", retryable=True)

            seen_receipts = set()
            evidence = {}
            drafts = {}
            joins = {}
            steps = {step["id"]: step for step in plan.steps}
            async def persist(result):
                key = result.step_id
                if key in evidence:
                    raise ExecutionReceiptError("AAI_STEP_UNCONFIRMED")
                receipt_id = await self._record_step(
                    plan, steps[key], allocations.get(key, []), result, seen_receipts, drafts
                )
                evidence[key] = {"step_id": key, "receipt_id": receipt_id, "success": result.success}

            async def join(key):
                joins[key] = await self._delegation_manager.record_join(
                    plan.plan_id, key, [evidence[parent] for parent in dependencies[key]], seen_receipts
                )

            results = await self._team_allocator.execute_ready(pending, plan, allocations, persist, join)

            # Observe results
            observations = []
            for result in results:
                obs = await self._observability.observe_step(result.step_id, result, plan)
                observations.append(obs)

            # Evaluate completion
            evaluation = await self._observability.evaluate_completion(plan, results)

            evaluation["recorded_steps"] = len(evidence)
            evaluation["join_receipts"] = joins

            saved = await self._synthesize_artifacts(plan, results, objective_version, evidence, drafts)
            evaluation["artifacts_saved"] = saved

        finally:
            released = await self._fence.release_all(acquired, plan.plan_id)

        if not released:
            # A tool may have run. Do not replay on an uncertain cleanup.
            raise JobFailure("AAI_RELEASE_UNCONFIRMED")
        return {
            "results": results,
            "observations": observations,
            "evidence": evidence,
            "evaluation": evaluation,
            "success": evaluation["complete"] and saved,
        }

    async def _record_step(self, plan, step, agents, result, seen, drafts):
        status = result.status.value
        try:
            receipt = await self._integrations.record_execution_step(
                plan_id=plan.plan_id, step_id=result.step_id,
                agent_id=agents[0].agent_id if agents else "",
                capability=step["capability"] or "", arguments=step.get("arguments", {}) if agents else {},
                status=status, started_at=None, completed_at=None,
                result=result.result if isinstance(result.result, dict)
                else ({"value": result.result} if result.result is not None else None),
                error=result.error, tokens_used=result.tokens_used,
                vram_used_mb=result.vram_used_mb, execution_time_ms=result.execution_time_ms,
                retry_count=0,
            )
        except (httpx.HTTPError, TimeoutError, ValueError):
            raise ExecutionReceiptError("AAI_STEP_UNCONFIRMED") from None
        if (not isinstance(receipt, dict) or receipt.get("state") != "recorded"
                or receipt.get("plan_id") != plan.plan_id
                or receipt.get("step_id_str") != result.step_id
                or receipt.get("status") != status
                or not _claim_receipt(receipt.get("step_id"), seen)):
            raise ExecutionReceiptError("AAI_STEP_UNCONFIRMED")
        if getattr(self._integrations, "atomic_artifacts", False) or "artifact" in receipt:
            draft = receipt.get("artifact")
            if not _draft_receipt(draft, seen):
                raise ExecutionReceiptError("AAI_STEP_UNCONFIRMED")
            drafts[result.step_id] = draft
        return receipt["step_id"]

    async def _synthesize_artifacts(
        self, plan: StructuredPlan, results: list, objective_version: int | None, evidence: dict, drafts: dict
    ) -> bool:
        """Persist deliverable-associated artifacts from actual execution
        results: one intermediate artifact per executed step (tied to its
        deliverable) plus a final synthesis artifact binding the authoritative
        outcome.

        A missing receipt prevents reporting successful delivery. Completion is never inferred from a bare model response —
        each artifact binds the authoritative per-deliverable execution
        outcome, and the synthesis records the real per-deliverable success
        state. Publication remains an owner-authorized, receipted action.
        """
        objective_id = plan.objective_id
        revision = {"objective_version": objective_version} if objective_version is not None else {}
        steps_by_id = {str(s.get("id")): s for s in plan.steps}
        artifacts = {UUID(item["artifact_id"]) for item in drafts.values()}
        succeeded = 0
        deliverable_outcomes = []
        for result in results:
            step = steps_by_id.get(str(result.step_id), {})
            deliverable_id = str(result.step_id)
            title = str(step.get("name") or deliverable_id).encode("utf-8")[:200].decode("utf-8", "ignore").strip() or "Step result"
            required = step.get("arguments", {}).get("required", True) is not False
            content = {
                **revision,
                "required": required,
                "step_id": str(result.step_id),
                "success": bool(result.success),
                "step_status": result.status.value,
                "result": result.result if isinstance(result.result, dict)
                else ({"value": result.result} if result.result is not None else None),
                "error": result.error,
            }
            if result.success:
                succeeded += 1
            deliverable_outcomes.append({
                "required": required,
                "deliverable_id": deliverable_id,
                "success": bool(result.success),
                "step_status": result.status.value,
            })
            if result.step_id in drafts:
                draft = drafts[result.step_id]
                deliverable_outcomes[-1].update(artifact_id=draft["artifact_id"], digest=draft["content_digest"])
                continue
            # Older unbound integration profiles still use a separate ledger call.
            try:
                receipt = await self._integrations.record_deliverable_artifact(
                    plan_id=plan.plan_id,
                    objective_id=objective_id,
                    deliverable_id=deliverable_id,
                    step_id=str(result.step_id),
                    artifact_kind="intermediate",
                    title=title,
                    content=content,
                    version=1,
                    storage_ref=None,
                    provenance={"plan_id": plan.plan_id, "artifact_origin": "execution_step",
                                "execution_step_id": evidence[result.step_id]["receipt_id"]},
                )
                if not _draft_receipt(receipt, artifacts):
                    return False
                deliverable_outcomes[-1].update(
                    artifact_id=receipt["artifact_id"], digest=receipt["content_digest"]
                )
            except (httpx.HTTPError, ValueError, TypeError, KeyError):
                return False

        final_content = {
            **revision,
            "objective_id": str(objective_id),
            "plan_id": plan.plan_id,
            "steps_total": len(plan.steps),
            "steps_succeeded": succeeded,
            "deliverable_outcomes": deliverable_outcomes,
            "step_artifacts_saved": True,
            "execution_complete": len(plan.steps) > 0 and succeeded == len(plan.steps),
        }
        try:
            receipt = await self._integrations.record_deliverable_artifact(
                plan_id=plan.plan_id,
                objective_id=objective_id,
                deliverable_id=None,
                step_id=None,
                artifact_kind="final",
                title="Deliverable synthesis",
                content=final_content,
                version=1,
                storage_ref=None,
                provenance={"plan_id": plan.plan_id, "artifact_origin": "synthesis"},
            )
            return _draft_receipt(receipt, artifacts)
        except (httpx.HTTPError, ValueError, TypeError, KeyError):
            return False


async def get_aai_execution_engine(
    client: httpx.AsyncClient,
    headers: dict,
    workspace: UUID,
    actor: UUID,
) -> AAIExecutionEngine:
    """Create an AAIExecutionEngine instance."""
    integrations = await get_executor_integrations(client, headers, workspace, actor)
    return AAIExecutionEngine(integrations)


async def _aai_rpc_json(response: httpx.Response):
    """Map an AAI RPC HTTP response to a JSON body or a scoped HTTPException."""
    if response.status_code == 200:
        return decode_execution_json(response.content)
    if response.status_code == 401:
        raise HTTPException(401, "Unauthorized")
    if response.status_code == 403:
        raise HTTPException(403, "Forbidden")
    if response.status_code == 404:
        raise HTTPException(404, "Not found")
    if response.status_code == 409:
        raise HTTPException(409, "Request conflict")
    if response.status_code == 400:
        detail = "Invalid request"
        try:
            body = decode_execution_json(response.content)
            if isinstance(body, dict) and isinstance(body.get("message"), str):
                detail = body["message"][:200]
        except Exception:
            pass
        raise HTTPException(400, detail)
    raise HTTPException(503, "AAI service unavailable")


def install_aai_execution_routes(
    app,
    credentials,
    authenticated_user,
    client,
):
    """Install AAI execution API routes.

    Exposes the operational AAI objective pipeline: a caller submits one
    retained objective and the authoritative AAIOrchestrator assesses intent,
    discovers capabilities, builds and validates a plan, and persists it. The
    route is caller-authenticated and workspace-scoped; it never fabricates a
    plan or an execution receipt.
    """
    from offline_api import Bearer

    class ExecutePlanCommand(BaseModel):
        model_config = ConfigDict(extra="forbid")
        workspace_id: str
        objective_id: str

    @app.post("/v1/aai/execute-plan")
    async def aai_execute_plan(command: ExecutePlanCommand, authorization: Bearer, response: Response):
        response.headers["Cache-Control"] = "no-store"
        origin, headers = credentials(authorization)
        try:
            async with asyncio.timeout(30), client(origin) as upstream:
                actor = await authenticated_user(upstream, headers)
                workspace = UUID(command.workspace_id)
                orchestrator = await get_aai_orchestrator(upstream, headers, workspace, actor)
                result = await orchestrator.process_objective(
                    objective_id=str(UUID(command.objective_id)),
                    workspace_id=str(workspace),
                    actor_id=str(actor),
                )
                return result
        except HTTPException:
            raise
        except (TimeoutError, httpx.HTTPError, ValueError, TypeError, KeyError):
            raise HTTPException(503, "AAI execution unavailable") from None
        except PlanReceiptError:
            raise HTTPException(409, "Refresh the retained objective") from None

    class AvailabilityRequest(BaseModel):
        model_config = ConfigDict(extra="forbid")
        workspace_id: UUID

    @app.post("/v1/aai/availability")
    async def availability(command: AvailabilityRequest, authorization: Bearer, response: Response):
        response.headers["Cache-Control"] = "no-store"
        origin, headers = credentials(authorization)
        try:
            async with asyncio.timeout(10), client(origin) as upstream:
                actor = await authenticated_user(upstream, headers)
                reply = await upstream.post(
                    "/rest/v1/rpc/aai_worker_availability", headers=headers,
                    json={"p_workspace": str(command.workspace_id)},
                )
                if reply.status_code in (401, 403):
                    raise HTTPException(reply.status_code, "Worker availability denied")
                if reply.status_code != 200 or len(reply.content) > 2048:
                    raise ValueError
                snapshot = decode_execution_json(reply.content)
                ready, busy = snapshot["ready_workers"], snapshot["busy_workers"]
                if any(type(n) is not int or not 0 <= n <= 2147483647 for n in (ready, busy)):
                    raise ValueError
                at = datetime.fromisoformat(snapshot["observed_at"])
                if at.tzinfo is None:
                    raise ValueError
                stamp = at.astimezone(timezone.utc).isoformat(timespec="seconds")
                # SQL counts distinct host groups, not individual processes.
                return {"workspace_id": command.workspace_id, "actor_id": actor,
                        "ready_workers": ready, "busy_workers": busy, "observed_at": stamp,
                        "summary": f"Worker hosts at {stamp} · {ready} ready · {busy} busy. No capacity reserved."}
        except (TimeoutError, httpx.HTTPError, ValueError, TypeError, KeyError, OverflowError, RecursionError):
            raise HTTPException(503, "Worker availability unavailable") from None

    class SandboxPermission(BaseModel):
        model_config = ConfigDict(extra="forbid")
        workspace_id: UUID
        capability: Literal["text_stats", "sha256", "line_diff"]
        enabled: bool = Field(strict=True)

    @app.post("/v1/aai/sandbox-permission")
    async def sandbox_permission(command: SandboxPermission, authorization: Bearer):
        origin, headers = credentials(authorization)
        try:
            async with asyncio.timeout(15), client(origin) as upstream:
                await authenticated_user(upstream, headers)
                response = await upstream.post(
                    "/rest/v1/rpc/set_aai_sandbox_permission", headers=headers,
                    json={"p_workspace": str(command.workspace_id),
                          "p_capability": command.capability, "p_enabled": command.enabled},
                )
                return await _aai_rpc_json(response)
        except (TimeoutError, httpx.HTTPError, ValueError, TypeError, KeyError):
            raise HTTPException(503, "Sandbox permission unavailable") from None

    class AAIExecutionRequestCommand(BaseModel):
        model_config = ConfigDict(extra="forbid")
        workspace_id: str
        operation: Literal["submit", "read", "cancel"]
        id: UUID | None = None
        objective_id: UUID | None = None
        objective_version: int | None = Field(default=None, strict=True, ge=1, le=16)
        config: dict | None = None
        limit: int | None = Field(default=None, ge=1, le=50)

    @app.post("/v1/aai/execution-requests")
    async def aai_execution_request(command: AAIExecutionRequestCommand, response: Response, authorization: Bearer):
        """Submit, read or cancel a durable AAI execution request.

        The actor derives from the authenticated server context inside the RPC;
        workspace membership and objective ownership are enforced there, never
        from client-supplied identities. The trusted dispatcher later enqueues
        the team_run durable job for an authorized pending request; this route
        never fabricates a job or execution receipt.
        """
        from offline_api import rpc

        response.headers["Cache-Control"] = "no-store"
        origin, headers = credentials(authorization)
        if not local_database(origin):
            raise HTTPException(404, "Private execution unavailable")
        try:
            workspace = UUID(command.workspace_id)
        except ValueError:
            raise HTTPException(400, "Invalid workspace identifier") from None

        if command.operation == "submit":
            if command.id is None or command.objective_id is None or command.objective_version is None:
                raise HTTPException(400, "Request identity and reviewed objective revision are required")
            name = "submit_reviewed_aai_execution"
            payload = {
                "p_id": str(command.id),
                "p_workspace": str(workspace),
                "p_objective_id": str(command.objective_id),
                "p_version": command.objective_version,
                "p_config": command.config if command.config is not None else {},
            }
        elif command.operation == "read":
            name = "read_aai_execution_request"
            payload = {
                "p_workspace": str(workspace),
                "p_id": str(command.id) if command.id is not None else None,
                "p_limit": command.limit,
            }
        else:
            if command.id is None:
                raise HTTPException(400, "Request identity is required")
            name = "cancel_aai_execution_request"
            payload = {
                "p_workspace": str(workspace),
                "p_id": str(command.id),
            }

        try:
            async with asyncio.timeout(15), client(origin) as upstream:
                actor = await authenticated_user(upstream, headers)
                if command.operation == "submit":
                    from objective_intake import Intake, read_objective, tool_run_blocker

                    current = await read_objective(upstream, headers, actor, workspace, command.objective_id)
                    if (not current or current.version != command.objective_version
                            or current.state != "ready_for_planning" or not current.intake):
                        raise HTTPException(409, "Review the current objective")
                    blocker = tool_run_blocker(Intake.model_validate(current.intake))
                    if blocker:
                        raise HTTPException(409, blocker)
                if command.operation == "cancel":
                    return await rpc(upstream, headers, name, payload, str)
                if command.id is None:
                    rows = await rpc(upstream, headers, name, payload, list[dict])
                    for row in rows:
                        run_summary(row, workspace, actor, UUID(str(row["objective_id"])), UUID(str(row["id"])))
                    return rows
                row = await rpc(upstream, headers, name, payload, dict | None)
                if row is None:
                    raise HTTPException(404, "Execution request not found")
                objective = command.objective_id or UUID(str(row["objective_id"]))
                summary = run_summary(row, workspace, actor, objective, command.id)
                if command.operation == "submit" and row.get("objective_version") != command.objective_version:
                    raise HTTPException(502, "Unconfirmed execution revision")
                return {**row, "summary": summary}
        except HTTPException:
            raise
        except (TimeoutError, httpx.HTTPError, ValueError, TypeError, KeyError):
            raise HTTPException(503, "AAI execution requests unavailable") from None

    class AAIOutputCommand(DeliverableQuery):
        operation: Literal["read", "publish"]
        artifact_id: UUID | None = None
        artifact_version: int | None = Field(default=None, strict=True, ge=1, le=100)
        content_digest: str | None = Field(default=None, pattern="^[a-f0-9]{64}$")
        limit: int = Field(default=50, ge=1, le=50)

    async def results(command, authorization, response, *, details):
        response.headers["Cache-Control"] = "no-store"
        origin, headers = credentials(authorization)
        if not local_database(origin):
            raise HTTPException(404, "Private objective results unavailable")
        try:
            async with asyncio.timeout(15), client(origin) as upstream:
                actor = await authenticated_user(upstream, headers)
                publishing = details and command.operation == "publish"
                rows = await read_artifacts(
                    upstream, headers, actor, command.workspace_id, command.objective_id,
                    command.version, command.limit if details and not publishing else 50,
                )
                if publishing:
                    return await publish(upstream, headers, command.workspace_id, rows, command)
                if details:
                    return project(rows, details=True)
                summary = await dashboard_run(upstream, headers, actor, command)
                return {"run_summary": summary, **command.model_dump(mode="json"), "actor_id": str(actor),
                        "at_limit": len(rows) == 50, "items": project(rows)}
        except (TimeoutError, httpx.HTTPError, ValueError, TypeError, KeyError):
            raise HTTPException(503, "AAI artifacts unavailable") from None

    @app.post("/v1/aai/deliverables")
    async def deliverables(command: DeliverableQuery, response: Response, authorization: Bearer):
        """Recent caller-owned evidence across plans, excluding raw content and provenance."""
        return await results(command, authorization, response, details=False)

    @app.post("/v1/aai/artifacts")
    async def aai_artifacts(command: AAIOutputCommand, response: Response, authorization: Bearer):
        """Read results or publish the exact reviewed artifact on a retained objective."""
        return await results(command, authorization, response, details=True)
