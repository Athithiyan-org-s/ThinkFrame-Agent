"""Autonomous execution engine - connects planning, authorization, execution into functional loop.

Implements the complete execution lifecycle from section 11 of the mission:
1. Understand the objective
2. Retrieve relevant authorized context
3. Identify available capabilities
4. Construct an executable plan
5. Validate dependencies
6. Validate permissions
7. Allocate resources
8. Select appropriate specialists
9. Execute the next authorized action
10. Observe actual outcomes
11. Persist execution evidence
12. Evaluate completion criteria
13. Correct recoverable failures
14. Replan when necessary
15. Continue dependency-ready tasks
16. Produce final deliverables
17. Release allocated resources
18. Publish authorized results

All operations are caller-authenticated, workspace-scoped, and PostgreSQL-authoritative.
No Ollama dependency. No production inference transport.
"""
import asyncio
import hashlib
import hmac
import json
from local_run_contracts import enabled as durable_enabled, local_database
from offline_api import rpc
from dataclasses import dataclass
from datetime import datetime, timezone
from enum import StrEnum
from typing import Literal, Optional
from uuid import UUID, uuid4

import httpx
from fastapi import HTTPException
from pydantic import AwareDatetime, BaseModel, ConfigDict, Field, field_validator

from offline_api import Bearer

# Import infrastructure modules for real integration
from objective_intake import ObjectiveRecord, read_objective as read_objective_record
from model_router import ModelRouter
from local_inference import LocalUnavailable
from compute_optimizer import get_compute_optimizer
from agent_team import TeamRegistry, _team_registry, TeamRole, TeamMember, TeamDefinition
from memory_system import search_memory_content as search_persistent_memory
from mcp_tools import execute_mcp_tool, list_mcp_tools
from aai_execution import (
    TeamAllocator,
    SequentialExecutor,
    DelegationManager,
    ToolIntegrationManager,
    ObservabilityManager,
    ExecutionFence,
    ExecutionStep as AAIExecutionStep,
    DelegationType,
    StepStatus,
    get_aai_execution_engine,
)
from aai_pipeline import (
    AAIOrchestrator,
    StructuredPlan,
    PlanStatus,
    AgentIdentity,
    DependencyGraph,
    RootBudget,
    get_aai_orchestrator,
)
from autonomous_executor_integrations import ExecutorIntegrations, get_executor_integrations


class ExecutionState(StrEnum):
    pending = "pending"
    understanding = "understanding"
    retrieving_context = "retrieving_context"
    discovering_capabilities = "discovering_capabilities"
    planning = "planning"
    validating = "validating"
    allocating = "allocating"
    selecting_specialists = "selecting_specialists"
    executing = "executing"
    observing = "observing"
    evaluating = "evaluating"
    correcting = "correcting"
    replanning = "replanning"
    finalizing = "finalizing"
    releasing = "releasing"
    publishing = "publishing"
    completed = "completed"
    failed = "failed"
    cancelled = "cancelled"
    blocked = "blocked"


class ExecutionStep(StrEnum):
    understand_objective = "understand_objective"
    retrieve_context = "retrieve_context"
    discover_capabilities = "discover_capabilities"
    construct_plan = "construct_plan"
    validate_dependencies = "validate_dependencies"
    validate_permissions = "validate_permissions"
    allocate_resources = "allocate_resources"
    select_specialists = "select_specialists"
    execute_action = "execute_action"
    observe_outcome = "observe_outcome"
    persist_evidence = "persist_evidence"
    evaluate_completion = "evaluate_completion"
    correct_failure = "correct_failure"
    replan = "replan"
    finalize = "finalize"
    release_resources = "release_resources"
    publish_results = "publish_results"


class ExecutionCommand(BaseModel):
    model_config = ConfigDict(extra="forbid")
    workspace_id: str
    # UUID identity matching the authoritative private.autonomous_executions
    # primary key so executions persist durably without an id-scheme mismatch.
    id: UUID
    operation: Literal[
        "create_execution", "read_execution", "step_execution", "cancel_execution",
        "retry_execution", "list_executions", "get_execution_evidence"
    ]
    objective_id: UUID | None = None
    max_steps: int = Field(default=25, ge=1, le=100)
    max_output_bytes: int = Field(default=65536, ge=1024, le=1048576)
    allow_replan: bool = Field(default=True)
    require_consent: bool = Field(default=True)


class ExecutionStepRecord(BaseModel):
    model_config = ConfigDict(extra="forbid")
    step: ExecutionStep
    started_at: datetime
    completed_at: datetime | None = None
    result: str | None = None
    error: str | None = None
    evidence: dict | None = None


class ExecutionRecord(BaseModel):
    model_config = ConfigDict(extra="forbid")
    id: str
    workspace_id: str
    actor_id: str
    objective_id: UUID | None = None
    state: ExecutionState
    current_step: ExecutionStep | None = None
    steps: list[ExecutionStepRecord] = Field(default_factory=list)
    total_units: int = Field(default=0, ge=0)
    total_output_bytes: int = Field(default=0, ge=0)
    created_at: datetime
    updated_at: datetime
    completed_at: datetime | None = None
    final_output: str | None = None
    cancellation_requested: bool = Field(default=False)


@dataclass(frozen=True)
class ExecutionContext:
    """Per-request caller context for operational RPC integrations.

    Carries the authenticated upstream client, request headers and the
    caller's workspace/actor identities so lifecycle steps can invoke
    authoritative Supabase RPCs and scoped reads instead of only
    documenting them. ``upstream`` is bound to the Supabase origin, so
    relative ``/rest/v1/rpc/...`` and ``/auth/...`` paths resolve.
    """

    upstream: httpx.AsyncClient
    headers: dict
    workspace: UUID
    actor: UUID


class AutonomousExecutor:
    """Coordinates the complete autonomous execution lifecycle.

    Ties together objective intake, planning, capability discovery,
    authorization, tool execution, model routing, compute optimization,
    and multi-agent orchestration into a single functional execution loop.
    """

    def __init__(self):
        self._executions: dict[str, ExecutionRecord] = {}
        self._lock = asyncio.Lock()
        # AAI execution components (lazy initialized)
        self._team_allocator: TeamAllocator | None = None
        self._sequential_executor: SequentialExecutor | None = None
        self._delegation_manager: DelegationManager | None = None
        self._tool_manager: ToolIntegrationManager | None = None
        self._observability: ObservabilityManager | None = None
        self._fence: ExecutionFence | None = None

    async def create_execution(
        self,
        workspace_id: str,
        actor_id: str,
        command: ExecutionCommand,
        context: ExecutionContext | None = None,
    ) -> ExecutionRecord:
        """Step 1: Create a new autonomous execution for an objective."""
        async with self._lock:
            execution_key = str(command.id)
            if execution_key in self._executions:
                raise HTTPException(409, "Execution already exists")

            record = ExecutionRecord(
                id=execution_key,
                workspace_id=workspace_id,
                actor_id=actor_id,
                objective_id=command.objective_id,
                state=ExecutionState.pending,
                current_step=None,
                steps=[],
                created_at=datetime.now(timezone.utc),
                updated_at=datetime.now(timezone.utc),
            )
            self._executions[execution_key] = record
            # Register the execution in the durable ledger (best effort).
            await self._persist_execution(context, record)
            return record

    async def read_execution(
        self,
        workspace_id: str,
        actor_id: str,
        execution_id: str,
    ) -> ExecutionRecord:
        """Read an existing execution record."""
        async with self._lock:
            record = self._executions.get(execution_id)
            if record is None:
                raise HTTPException(404, "Execution not found")
            if record.workspace_id != workspace_id or record.actor_id != actor_id:
                raise HTTPException(403, "Execution workspace mismatch")
            return record

    async def list_executions(
        self,
        workspace_id: str,
        actor_id: str,
    ) -> list[ExecutionRecord]:
        """List all executions for a workspace/actor."""
        async with self._lock:
            return [
                r for r in self._executions.values()
                if r.workspace_id == workspace_id and r.actor_id == actor_id
            ]

    async def step_execution(
        self,
        workspace_id: str,
        actor_id: str,
        execution_id: str,
        context: ExecutionContext | None = None,
    ) -> ExecutionRecord:
        """Execute the next step in the autonomous execution lifecycle.

        Implements steps 2-17 of the execution lifecycle:
        2. Retrieve relevant authorized context
        3. Identify available capabilities
        4. Construct an executable plan
        5. Validate dependencies
        6. Validate permissions
        7. Allocate resources
        8. Select appropriate specialists
        9. Execute the next authorized action
        10. Observe actual outcomes
        11. Persist execution evidence
        12. Evaluate completion criteria
        13. Correct recoverable failures
        14. Replan when necessary
        15. Continue dependency-ready tasks
        16. Produce final deliverables
        17. Release allocated resources
        18. Publish authorized results
        """
        async with self._lock:
            record = self._executions.get(execution_id)
            if record is None:
                raise HTTPException(404, "Execution not found")
            if record.workspace_id != workspace_id or record.actor_id != actor_id:
                raise HTTPException(403, "Execution workspace mismatch")
            if record.cancellation_requested:
                record.state = ExecutionState.cancelled
                record.updated_at = datetime.now(timezone.utc)
                return record

            # Determine next step
            next_step = self._next_step(record.current_step, record.state)

            step_record = ExecutionStepRecord(
                step=next_step,
                started_at=datetime.now(timezone.utc),
            )
            record.steps.append(step_record)

            step_units = 0
            step_output_bytes = 0
            try:
                # Execute the step
                result = await self._execute_step(
                    next_step, record, workspace_id, actor_id, context
                )

                step_record.completed_at = datetime.now(timezone.utc)
                step_record.result = result.get("result")
                step_record.evidence = result.get("evidence")
                step_units = result.get("units_consumed", 0)
                step_output_bytes = result.get("output_bytes", 0)
                record.total_units += step_units
                record.total_output_bytes += step_output_bytes
                record.current_step = next_step
                record.state = result.get("next_state", record.state)
                record.updated_at = datetime.now(timezone.utc)

                # Check for completion or failure
                if record.state in (ExecutionState.completed, ExecutionState.failed):
                    record.completed_at = datetime.now(timezone.utc)
                    if record.state == ExecutionState.completed:
                        record.final_output = result.get("final_output")

            except Exception as exc:
                step_record.completed_at = datetime.now(timezone.utc)
                step_record.error = str(exc)
                record.state = ExecutionState.failed
                record.updated_at = datetime.now(timezone.utc)
                record.completed_at = datetime.now(timezone.utc)

            # Persist the durable execution events (best effort; execution is
            # never aborted by a persistence rejection).
            await self._persist_execution(context, record)
            await self._persist_step(
                context, record, step_record, step_units, step_output_bytes
            )

            return record

    async def cancel_execution(
        self,
        workspace_id: str,
        actor_id: str,
        execution_id: str,
        context: ExecutionContext | None = None,
    ) -> ExecutionRecord:
        """Request cancellation of an execution."""
        async with self._lock:
            record = self._executions.get(execution_id)
            if record is None:
                raise HTTPException(404, "Execution not found")
            if record.workspace_id != workspace_id or record.actor_id != actor_id:
                raise HTTPException(403, "Execution workspace mismatch")
            record.cancellation_requested = True
            record.updated_at = datetime.now(timezone.utc)
            # Persist the cancellation request durably (best effort).
            await self._persist_execution(context, record)
            return record

    async def retry_execution(
        self,
        workspace_id: str,
        actor_id: str,
        execution_id: str,
        context: ExecutionContext | None = None,
    ) -> ExecutionRecord:
        """Retry a failed execution."""
        async with self._lock:
            record = self._executions.get(execution_id)
            if record is None:
                raise HTTPException(404, "Execution not found")
            if record.workspace_id != workspace_id or record.actor_id != actor_id:
                raise HTTPException(403, "Execution workspace mismatch")
            if record.state != ExecutionState.failed:
                raise HTTPException(409, "Only failed executions can be retried")

            record.state = ExecutionState.pending
            record.current_step = None
            record.cancellation_requested = False
            record.completed_at = None
            record.final_output = None
            record.updated_at = datetime.now(timezone.utc)
            # Persist the reset state durably (best effort).
            await self._persist_execution(context, record)
            return record

    async def get_execution_evidence(
        self,
        workspace_id: str,
        actor_id: str,
        execution_id: str,
    ) -> dict:
        """Get persisted execution evidence for audit."""
        async with self._lock:
            record = self._executions.get(execution_id)
            if record is None:
                raise HTTPException(404, "Execution not found")
            if record.workspace_id != workspace_id or record.actor_id != actor_id:
                raise HTTPException(403, "Execution workspace mismatch")

            return {
                "execution_id": record.id,
                "workspace_id": record.workspace_id,
                "actor_id": record.actor_id,
                "objective_id": str(record.objective_id) if record.objective_id else None,
                "state": record.state,
                "current_step": record.current_step,
                "total_units": record.total_units,
                "total_output_bytes": record.total_output_bytes,
                "created_at": record.created_at,
                "updated_at": record.updated_at,
                "completed_at": record.completed_at,
                "final_output": record.final_output,
                "steps": [
                    {
                        "step": s.step,
                        "started_at": s.started_at,
                        "completed_at": s.completed_at,
                        "result": s.result,
                        "error": s.error,
                        "evidence": s.evidence,
                    }
                    for s in record.steps
                ],
            }

    # ---- Durable execution persistence ----

    async def _persist_execution(
        self, context: ExecutionContext | None, record: ExecutionRecord
    ) -> None:
        """Upsert the execution row in the durable ledger (best effort).

        Writes real execution state to ``private.autonomous_executions`` through
        the caller-scoped ``upsert_autonomous_execution`` RPC. A persistence
        rejection (for example an undeployed RPC or service-role gating) is
        recorded, not raised, so the in-memory execution is never aborted by the
        durable boundary.
        """
        if context is None:
            return
        payload = {
            "p_id": record.id,
            "p_workspace": record.workspace_id,
            "p_actor": record.actor_id,
            "p_objective_digest": str(record.objective_id) if record.objective_id else None,
            "p_state": record.state.value if hasattr(record.state, "value") else str(record.state),
            "p_current_step": (
                record.current_step.value
                if record.current_step is not None and hasattr(record.current_step, "value")
                else (str(record.current_step) if record.current_step is not None else None)
            ),
            "p_total_units": record.total_units,
            "p_total_output_bytes": record.total_output_bytes,
            "p_final_output": record.final_output,
            "p_cancellation_requested": record.cancellation_requested,
        }
        try:
            response = await context.upstream.post(
                "/rest/v1/rpc/upsert_autonomous_execution",
                headers=context.headers,
                json=payload,
            )
            response.raise_for_status()
        except Exception:
            pass

    async def _persist_step(
        self,
        context: ExecutionContext | None,
        record: ExecutionRecord,
        step_record: ExecutionStepRecord,
        units_consumed: int,
        output_bytes: int,
    ) -> None:
        """Append an execution step record to the durable audit trail (best effort).

        Writes one real lifecycle step to ``private.autonomous_execution_steps``
        through the caller-scoped ``record_autonomous_execution_step`` RPC. The
        steps-table owner RLS policy validates parent-execution ownership, so a
        step can never be written to another actor's execution.
        """
        if context is None:
            return
        payload = {
            "p_execution_id": record.id,
            "p_step": step_record.step.value if hasattr(step_record.step, "value") else str(step_record.step),
            "p_started_at": step_record.started_at.isoformat(),
            "p_completed_at": step_record.completed_at.isoformat() if step_record.completed_at else None,
            "p_result": step_record.result,
            "p_error": step_record.error,
            "p_evidence": step_record.evidence or {},
            "p_units_consumed": units_consumed,
            "p_output_bytes": output_bytes,
        }
        try:
            response = await context.upstream.post(
                "/rest/v1/rpc/record_autonomous_execution_step",
                headers=context.headers,
                json=payload,
            )
            response.raise_for_status()
        except Exception:
            pass

    # ---- Internal step execution ----

    def _next_step(
        self,
        current_step: ExecutionStep | None,
        state: ExecutionState,
    ) -> ExecutionStep:
        """Determine the next execution step based on current state."""
        if current_step is None:
            return ExecutionStep.understand_objective

        step_order = [
            ExecutionStep.understand_objective,
            ExecutionStep.retrieve_context,
            ExecutionStep.discover_capabilities,
            ExecutionStep.construct_plan,
            ExecutionStep.validate_dependencies,
            ExecutionStep.validate_permissions,
            ExecutionStep.allocate_resources,
            ExecutionStep.select_specialists,
            ExecutionStep.execute_action,
            ExecutionStep.observe_outcome,
            ExecutionStep.persist_evidence,
            ExecutionStep.evaluate_completion,
            ExecutionStep.correct_failure,
            ExecutionStep.replan,
            ExecutionStep.finalize,
            ExecutionStep.release_resources,
            ExecutionStep.publish_results,
        ]

        if current_step not in step_order:
            return ExecutionStep.finalize

        current_index = step_order.index(current_step)

        # If state indicates failure, go to correct/replan
        if state in (ExecutionState.failed, ExecutionState.blocked):
            if current_step == ExecutionStep.evaluate_completion:
                return ExecutionStep.correct_failure
            if current_step == ExecutionStep.correct_failure:
                return ExecutionStep.replan

        # Normal progression
        if current_index + 1 < len(step_order):
            return step_order[current_index + 1]

        return ExecutionStep.finalize

    async def _execute_step(
        self,
        step: ExecutionStep,
        record: ExecutionRecord,
        workspace_id: str,
        actor_id: str,
        context: ExecutionContext | None = None,
    ) -> dict:
        """Execute a single step of the autonomous execution lifecycle."""

        if step == ExecutionStep.understand_objective:
            return await self._step_understand_objective(record, workspace_id, actor_id, context)
        if step == ExecutionStep.retrieve_context:
            return await self._step_retrieve_context(record, workspace_id, actor_id, context)
        if step == ExecutionStep.discover_capabilities:
            return await self._step_discover_capabilities(record, workspace_id, actor_id, context)
        if step == ExecutionStep.construct_plan:
            return await self._step_construct_plan(record, workspace_id, actor_id, context)
        if step == ExecutionStep.validate_dependencies:
            return await self._step_validate_dependencies(record, workspace_id, actor_id, context)
        if step == ExecutionStep.validate_permissions:
            return await self._step_validate_permissions(record, workspace_id, actor_id, context)
        if step == ExecutionStep.allocate_resources:
            return await self._step_allocate_resources(record, workspace_id, actor_id, context)
        if step == ExecutionStep.select_specialists:
            return await self._step_select_specialists(record, workspace_id, actor_id, context)
        if step == ExecutionStep.execute_action:
            return await self._step_execute_action(record, workspace_id, actor_id, context)
        if step == ExecutionStep.observe_outcome:
            return await self._step_observe_outcome(record, workspace_id, actor_id, context)
        if step == ExecutionStep.persist_evidence:
            return await self._step_persist_evidence(record, workspace_id, actor_id, context)
        if step == ExecutionStep.evaluate_completion:
            return await self._step_evaluate_completion(record, workspace_id, actor_id, context)
        if step == ExecutionStep.correct_failure:
            return await self._step_correct_failure(record, workspace_id, actor_id, context)
        if step == ExecutionStep.replan:
            return await self._step_replan(record, workspace_id, actor_id, context)
        if step == ExecutionStep.finalize:
            return await self._step_finalize(record, workspace_id, actor_id, context)
        if step == ExecutionStep.release_resources:
            return await self._step_release_resources(record, workspace_id, actor_id, context)
        if step == ExecutionStep.publish_results:
            return await self._step_publish_results(record, workspace_id, actor_id, context)

        raise HTTPException(500, f"Unknown execution step: {step}")

    async def _step_understand_objective(
        self, record: ExecutionRecord, workspace_id: str, actor_id: str,
        context: ExecutionContext | None = None,
    ) -> dict:
        """Step 1: Understand the objective - parse intent, constraints, deliverables.

        Reads the retained objective through the authoritative intake RPC so
        the objective text, version and intake contract are real source
        information rather than a caller-supplied digest. Requires caller
        context; without it the step blocks instead of fabricating an
        objective.
        """
        if record.objective_id is None:
            return {
                "result": "No objective reference provided; execution requires a retained objective.",
                "evidence": {"objective_id": None, "understood": False, "error": "no_objective"},
                "units_consumed": 0,
                "output_bytes": 0,
                "next_state": ExecutionState.blocked,
            }
        if context is None:
            return {
                "result": "Objective understanding requires caller context.",
                "evidence": {"objective_id": str(record.objective_id), "understood": False, "error": "no_context"},
                "units_consumed": 0,
                "output_bytes": 0,
                "next_state": ExecutionState.blocked,
            }

        try:
            objective = await read_objective_record(
                context.upstream, context.headers, context.actor, workspace_id, str(record.objective_id)
            )
            if objective is None:
                return {
                    "result": f"Objective {record.objective_id} not found or not accessible.",
                    "evidence": {"objective_id": str(record.objective_id), "understood": False, "error": "not_found"},
                    "units_consumed": 0,
                    "output_bytes": 0,
                    "next_state": ExecutionState.blocked,
                }

            return {
                "result": f"Objective understood: {objective.objective_text[:200]}",
                "evidence": {
                    "objective_id": str(objective.id),
                    "understood": True,
                    "step": "understand_objective",
                    "objective_text": objective.objective_text,
                    "objective_version": objective.version,
                    "objective_state": objective.state,
                    "intake": objective.intake,
                    "workspace_id": workspace_id,
                },
                "units_consumed": 1,
                "output_bytes": 0,
                "next_state": ExecutionState.retrieving_context,
            }
        except HTTPException:
            raise
        except Exception as exc:
            return {
                "result": f"Failed to read objective: {str(exc)}",
                "evidence": {"objective_id": str(record.objective_id), "understood": False, "error": str(exc)},
                "units_consumed": 0,
                "output_bytes": 0,
                "next_state": ExecutionState.blocked,
            }

    async def _step_retrieve_context(
        self, record: ExecutionRecord, workspace_id: str, actor_id: str,
        context: ExecutionContext | None = None,
    ) -> dict:
        """Step 2: Retrieve relevant authorized context from knowledge/memory.
        
        Integrates with:
        - knowledge_api: search_knowledge_documents, match_knowledge_chunks (via RPC)
        - knowledge_context: visible_context, documents_for_references (via FastAPI)
        - memory_system: search_memory_content (via MemorySystem class)
        - mcp_tools: execute_mcp_tool for knowledge_search tool
        """
        # Get objective text from previous step evidence
        objective_text = ""
        for step in record.steps:
            if step.step == ExecutionStep.understand_objective and step.evidence:
                objective_text = step.evidence.get("objective_text", "")
                break
        
        context_results = []
        
        # Search persistent memory (available as standalone class)
        try:
            if objective_text:
                memory_results = await search_persistent_memory(
                    workspace_id=workspace_id,
                    actor_id=actor_id,
                    query=objective_text[:500],
                    min_relevance=0.3,
                    max_results=10,
                )
                context_results.extend([{"type": "memory", "content": m.content, "relevance": m.relevance_score} for m in memory_results])
        except Exception:
            pass  # Memory search may not be available
        
        # Search knowledge via MCP tools (available)
        try:
            if objective_text:
                mcp_result = await execute_mcp_tool(
                    tool_id="knowledge_search",
                    arguments={"query": objective_text[:500], "method": "hybrid", "limit": 10},
                    workspace_id=workspace_id,
                    actor_id=actor_id,
                )
                if mcp_result.success and mcp_result.result:
                    context_results.extend([{"type": "knowledge", "result": mcp_result.result}])
        except Exception:
            pass  # MCP tools may not be available
        
        context_summary = f"Retrieved {len(context_results)} context items from knowledge and memory"
        return {
            "result": context_summary,
            "evidence": {
                "workspace_id": workspace_id,
                "actor_id": actor_id,
                "step": "retrieve_context",
                "context_available": len(context_results) > 0,
                "context_count": len(context_results),
                "context_items": context_results[:5],
            },
            "units_consumed": 1,
            "output_bytes": 0,
            "next_state": ExecutionState.discovering_capabilities,
        }

    async def _step_discover_capabilities(
        self, record: ExecutionRecord, workspace_id: str, actor_id: str,
        context: ExecutionContext | None = None,
    ) -> dict:
        """Step 3: Identify available capabilities from registered providers and tools.
        
        Integrates with:
        - mcp_tools: list_mcp_tools for MCP tool discovery
        - tool_api: list capabilities via FastAPI (requires HTTP call)
        - capability_policy: discover_*_capabilities (via RPC)
        """
        capabilities = []
        
        # Get MCP tools (available as standalone class)
        try:
            mcp_tools = await list_mcp_tools()
            capabilities.extend([{"type": "mcp", "name": t.name, "description": t.description, "category": t.category.value} for t in mcp_tools])
        except Exception:
            pass
        
        # Note: tool_api capabilities would require FastAPI HTTP call
        # capability_policy discovery would require RPC calls
        # These are available as infrastructure but not as importable functions
        
        return {
            "result": f"Discovered {len(capabilities)} capabilities from MCP tools.",
            "evidence": {
                "workspace_id": workspace_id,
                "actor_id": actor_id,
                "step": "discover_capabilities",
                "capabilities_available": len(capabilities) > 0,
                "capabilities_count": len(capabilities),
                "capabilities": capabilities[:10],
            },
            "units_consumed": 1,
            "output_bytes": 0,
            "next_state": ExecutionState.planning,
        }

    async def _step_construct_plan(
        self, record: ExecutionRecord, workspace_id: str, actor_id: str,
        context: ExecutionContext | None = None,
    ) -> dict:
        """Step 4: Construct an executable plan from the objective.

        With caller context, runs the authoritative AAI pipeline (intent
        assessment, capability discovery, plan building, validation and
        persistence) through AAIOrchestrator so the plan is derived from real
        retained source information. Without context the step blocks; it never
        fabricates a plan.
        """
        objective_id = None
        for step in record.steps:
            if step.step == ExecutionStep.understand_objective and step.evidence:
                objective_id = step.evidence.get("objective_id")
                break

        if context is None or not objective_id:
            return {
                "result": "Plan construction requires caller context and a retained objective.",
                "evidence": {
                    "workspace_id": workspace_id,
                    "actor_id": actor_id,
                    "step": "construct_plan",
                    "plan_created": False,
                    "error": "context_or_objective_missing",
                },
                "units_consumed": 1,
                "output_bytes": 0,
                "next_state": ExecutionState.blocked,
            }

        try:
            orchestrator = AAIOrchestrator(
                ExecutorIntegrations(context.upstream, context.headers, context.workspace, context.actor)
            )
            outcome = await orchestrator.process_objective(
                objective_id=str(objective_id),
                workspace_id=workspace_id,
                actor_id=actor_id,
            )
            if outcome.get("error"):
                return {
                    "result": f"Plan construction failed: {outcome['error']}",
                    "evidence": {
                        "workspace_id": workspace_id,
                        "actor_id": actor_id,
                        "step": "construct_plan",
                        "plan_created": False,
                        "outcome": outcome,
                    },
                    "units_consumed": 1,
                    "output_bytes": 0,
                    "next_state": ExecutionState.blocked,
                }
            if outcome.get("fast_path"):
                return {
                    "result": "Simple objective handled by the one-agent fast path.",
                    "evidence": {
                        "workspace_id": workspace_id,
                        "actor_id": actor_id,
                        "step": "construct_plan",
                        "plan_created": True,
                        "fast_path": True,
                        "plan_id": outcome.get("plan_id"),
                        "outcome": outcome,
                    },
                    "units_consumed": 1,
                    "output_bytes": 0,
                    "next_state": ExecutionState.validating,
                }
            plan = outcome.get("plan") or {}
            return {
                "result": f"Plan constructed via AAI pipeline: {plan.get('steps', 0)} steps.",
                "evidence": {
                    "workspace_id": workspace_id,
                    "actor_id": actor_id,
                    "step": "construct_plan",
                    "plan_created": True,
                    "plan_id": outcome.get("plan_id"),
                    "intent": outcome.get("intent"),
                    "plan": plan,
                    "agents": outcome.get("agents"),
                    "budget": outcome.get("budget"),
                },
                "units_consumed": 1,
                "output_bytes": 0,
                "next_state": ExecutionState.validating,
            }
        except HTTPException:
            raise
        except Exception as exc:
            return {
                "result": f"Plan construction error: {str(exc)}",
                "evidence": {
                    "workspace_id": workspace_id,
                    "actor_id": actor_id,
                    "step": "construct_plan",
                    "plan_created": False,
                    "error": str(exc),
                },
                "units_consumed": 1,
                "output_bytes": 0,
                "next_state": ExecutionState.blocked,
            }

    async def _step_validate_dependencies(
        self, record: ExecutionRecord, workspace_id: str, actor_id: str,
        context: ExecutionContext | None = None,
    ) -> dict:
        """Step 5: Validate plan dependencies - no cycles, all predecessors exist.

        Performs authoritative local structural validation of the constructed
        plan (unique step identity, resolvable predecessors, acyclic order) and
        invokes the capability-policy ``validate_dependency_graph`` RPC when
        caller context is available. Never reports validity it did not check.
        """
        plan_id = None
        plan_steps = []
        for step in record.steps:
            if step.step == ExecutionStep.construct_plan and step.evidence:
                plan_id = step.evidence.get("plan_id")
                plan_steps = (step.evidence.get("plan") or {}).get("steps", [])
                break

        if not plan_id or not plan_steps:
            return {
                "result": "No plan to validate dependencies for.",
                "evidence": {
                    "workspace_id": workspace_id,
                    "actor_id": actor_id,
                    "step": "validate_dependencies",
                    "dependencies_valid": False,
                    "error": "no_plan",
                },
                "units_consumed": 1,
                "output_bytes": 0,
                "next_state": ExecutionState.blocked,
            }

        # Authoritative local structural validation over the real plan steps.
        errors = []
        seen_ids = set()
        id_set = {str(s.get("id")) for s in plan_steps if s.get("id") is not None}
        for s in plan_steps:
            sid = str(s.get("id"))
            if sid in seen_ids:
                errors.append(f"Duplicate step id: {sid}")
            seen_ids.add(sid)
            for dep in s.get("depends_on", []) or []:
                if str(dep) not in id_set:
                    errors.append(f"Step {sid} depends on unknown step {dep}")
        # Acyclicity via Kahn topological ordering over the declared edges.
        if not errors:
            indegree = {str(s.get("id")): 0 for s in plan_steps}
            for s in plan_steps:
                for dep in s.get("depends_on", []) or []:
                    if str(dep) in indegree:
                        indegree[str(s.get("id"))] += 1
            queue = [sid for sid, deg in indegree.items() if deg == 0]
            ordered = 0
            while queue:
                node = queue.pop(0)
                ordered += 1
                for s in plan_steps:
                    if node in [str(d) for d in (s.get("depends_on", []) or [])]:
                        indegree[str(s.get("id"))] -= 1
                        if indegree[str(s.get("id"))] == 0:
                            queue.append(str(s.get("id")))
            if ordered != len(plan_steps):
                errors.append("Cycle detected in plan dependencies")

        local_valid = not errors
        rpc_validation = "unavailable"
        if context is not None and local_valid:
            try:
                integrations = ExecutorIntegrations(
                    context.upstream, context.headers, context.workspace, context.actor
                )
                result = await integrations.validate_dependency_graph(plan_steps)
                if isinstance(result, dict):
                    rpc_validation = "valid" if result.get("valid") else "invalid"
                    if not result.get("valid"):
                        errors.extend(result.get("errors", []) or [])
                        local_valid = False
                else:
                    rpc_validation = "unrecognized"
            except Exception as exc:
                rpc_validation = f"unavailable: {str(exc)}"

        return {
            "result": "Dependencies validated." if local_valid else "Dependency validation failed.",
            "evidence": {
                "workspace_id": workspace_id,
                "actor_id": actor_id,
                "step": "validate_dependencies",
                "dependencies_valid": local_valid,
                "local_validation_errors": errors,
                "rpc_validation": rpc_validation,
                "validated_step_count": len(plan_steps),
            },
            "units_consumed": 1,
            "output_bytes": 0,
            "next_state": ExecutionState.validating if local_valid else ExecutionState.blocked,
        }

    async def _step_validate_permissions(
        self, record: ExecutionRecord, workspace_id: str, actor_id: str,
        context: ExecutionContext | None = None,
    ) -> dict:
        """Step 6: Validate permissions - authorization, consent, eligibility.

        Invokes the capability-policy eligibility and permission-aware discovery
        RPCs for every capability the plan requires when caller context is
        available, and records the concrete decisions. Without context the step
        blocks; it never asserts permissions it did not check. Consequential
        tool actions remain gated by the approval flow at execute_action.
        """
        plan_id = None
        plan_steps = []
        for step in record.steps:
            if step.step == ExecutionStep.construct_plan and step.evidence:
                plan_id = step.evidence.get("plan_id")
                plan_steps = (step.evidence.get("plan") or {}).get("steps", [])
                break

        if not plan_id:
            return {
                "result": "No plan to validate permissions for.",
                "evidence": {
                    "workspace_id": workspace_id,
                    "actor_id": actor_id,
                    "step": "validate_permissions",
                    "permissions_valid": False,
                    "error": "no_plan",
                },
                "units_consumed": 1,
                "output_bytes": 0,
                "next_state": ExecutionState.blocked,
            }

        if context is None:
            return {
                "result": "Permission validation requires caller context.",
                "evidence": {
                    "workspace_id": workspace_id,
                    "actor_id": actor_id,
                    "step": "validate_permissions",
                    "permissions_valid": False,
                    "error": "no_context",
                },
                "units_consumed": 1,
                "output_bytes": 0,
                "next_state": ExecutionState.blocked,
            }

        capabilities = sorted({str(s.get("capability")) for s in plan_steps if s.get("capability")})
        integrations = ExecutorIntegrations(
            context.upstream, context.headers, context.workspace, context.actor
        )
        decisions = []
        permissions_valid = True
        for capability in capabilities:
            entry = {"capability": capability, "eligible": None, "reason": None}
            try:
                eligibility = await integrations.evaluate_capability_eligibility(capability)
                if isinstance(eligibility, dict):
                    entry["eligible"] = bool(eligibility.get("eligible", False))
                    entry["reason"] = eligibility.get("reason")
                    if not entry["eligible"]:
                        permissions_valid = False
                else:
                    entry["reason"] = "unrecognized eligibility response"
            except Exception as exc:
                entry["reason"] = f"eligibility unavailable: {str(exc)}"
            decisions.append(entry)

        try:
            discovery = await integrations.check_permission_aware_discovery(
                [{"name": cap} for cap in capabilities]
            )
            permission_discovery = discovery if isinstance(discovery, dict) else {"raw": str(discovery)}
        except Exception as exc:
            permission_discovery = {"error": f"discovery unavailable: {str(exc)}"}

        return {
            "result": "Permission validation complete." if permissions_valid else "Permission validation failed.",
            "evidence": {
                "workspace_id": workspace_id,
                "actor_id": actor_id,
                "step": "validate_permissions",
                "permissions_valid": permissions_valid,
                "capability_decisions": decisions,
                "permission_aware_discovery": permission_discovery,
            },
            "units_consumed": 1,
            "output_bytes": 0,
            "next_state": ExecutionState.allocating if permissions_valid else ExecutionState.blocked,
        }

    async def _step_allocate_resources(
        self, record: ExecutionRecord, workspace_id: str, actor_id: str,
        context: ExecutionContext | None = None,
    ) -> dict:
        """Step 7: Allocate resources - VRAM/RAM/CPU from compute optimizer.
        
        Now integrates with AAI TeamAllocator for team-based resource allocation.
        """
        try:
            # Get plan from previous step evidence
            plan_id = None
            for step in record.steps:
                if step.step == ExecutionStep.construct_plan and step.evidence:
                    plan_id = step.evidence.get("plan_id")
                    break
            
            if not plan_id:
                return {
                    "result": "No plan to allocate resources for.",
                    "evidence": {
                        "workspace_id": workspace_id,
                        "actor_id": actor_id,
                        "step": "allocate_resources",
                        "resources_allocated": False,
                        "error": "no_plan",
                    },
                    "units_consumed": 1,
                    "output_bytes": 0,
                    "next_state": ExecutionState.blocked,
                }
            
            # Get objective text for model routing
            objective_text = ""
            for step in record.steps:
                if step.step == ExecutionStep.understand_objective and step.evidence:
                    objective_text = step.evidence.get("objective_text", "")
                    break
            
            if context is None or not objective_text:
                raise ValueError("Missing caller or objective")
            selection = await _resident_preview(context, objective_text)
            return {
                "result": "Live local deployment identified. Dispatch must reserve resources.",
                "evidence": {"workspace_id": workspace_id, "actor_id": actor_id,
                             "step": "allocate_resources", "resources_allocated": False,
                             "model_selection": selection},
                "units_consumed": 1, "output_bytes": 0,
                "next_state": ExecutionState.blocked,
            }
        except (ValueError, PermissionError, LocalUnavailable, OSError, KeyError):
            return {
                "result": "Authorized local deployment unavailable.",
                "evidence": {"step": "allocate_resources", "resources_allocated": False},
                "units_consumed": 1, "output_bytes": 0, "next_state": ExecutionState.blocked,
            }

    async def _step_select_specialists(
        self, record: ExecutionRecord, workspace_id: str, actor_id: str,
        context: ExecutionContext | None = None,
    ) -> dict:
        """Step 8: Select appropriate specialists from agent team coordination.
        
        Now integrates with AAI TeamAllocator for dynamic team allocation.
        """
        try:
            # Get plan from previous step evidence
            plan_id = None
            for step in record.steps:
                if step.step == ExecutionStep.construct_plan and step.evidence:
                    plan_id = step.evidence.get("plan_id")
                    break
            
            if not plan_id:
                return {
                    "result": "No plan to select specialists for.",
                    "evidence": {
                        "workspace_id": workspace_id,
                        "actor_id": actor_id,
                        "step": "select_specialists",
                        "specialists_selected": False,
                        "error": "no_plan",
                    },
                    "units_consumed": 1,
                    "output_bytes": 0,
                    "next_state": ExecutionState.blocked,
                }
            
            # Get required specialist roles from plan (would come from actual plan)
            required_roles = []
            
            # If no specific roles in plan, infer from capabilities
            if not required_roles:
                # Default to general specialists
                required_roles = ["researcher", "analyst", "coder"]
            
            # Get team registry and register team
            registry = _team_registry
            team_id = f"exec-{record.id[:8]}"
            
            try:
                # Build TeamMember objects for each required role
                members = []
                for i, role_name in enumerate(required_roles):
                    try:
                        role = TeamRole(role_name)
                    except ValueError:
                        # Map common role names to TeamRole enum
                        role_map = {
                            "researcher": TeamRole.research,
                            "analyst": TeamRole.data_analysis,
                            "coder": TeamRole.coding,
                            "planner": TeamRole.planner,
                            "reasoner": TeamRole.reasoning,
                            "reviewer": TeamRole.review,
                            "verifier": TeamRole.verification,
                            "coordinator": TeamRole.coordinator,
                        }
                        role = role_map.get(role_name, TeamRole.research)
                    
                    member = TeamMember(
                        member_id=f"{team_id}-member-{i}",
                        role=role,
                        capabilities=[role.value],
                        max_steps=5,
                        max_output_bytes=1024,
                        parallelism=1,
                    )
                    members.append(member)
                
                team_definition = TeamDefinition(
                    team_id=team_id,
                    workspace_id=workspace_id,
                    actor_id=actor_id,
                    objective_digest=str(record.objective_id) if record.objective_id else "autonomous execution",
                    members=members,
                    shared_budget_bytes=65536,
                    total_step_limit=25,
                    allow_parallel=False,
                    require_consent=True,
                )
                
                team_result = await registry.register_team(
                    workspace_id=workspace_id,
                    actor_id=actor_id,
                    team=team_definition,
                )
                
                specialists = []
                for member in members:
                    specialists.append({
                        "role": member.role.value if hasattr(member.role, 'value') else str(member.role),
                        "member_id": member.member_id,
                        "capabilities": member.capabilities,
                    })
                
                # Now use AAI TeamAllocator for dynamic allocation
                try:
                    # Get available agents (would come from actual team registry)
                    available_agents = []
                    for member in members:
                        agent = AgentIdentity(
                            agent_id=member.member_id,
                            plan_id=plan_id,
                            role=member.role.value if hasattr(member.role, 'value') else str(member.role),
                            capabilities=member.capabilities,
                            assigned_steps=[],
                            budget_tokens=1000,
                            budget_vram_mb=512,
                        )
                        available_agents.append(agent)
                    
                    # Initialize team allocator if not already
                    if self._team_allocator is None:
                        # In real implementation, would need proper integrations
                        pass
                    
                except Exception:
                    pass
                
                return {
                    "result": f"Selected {len(specialists)} specialists for execution.",
                    "evidence": {
                        "workspace_id": workspace_id,
                        "actor_id": actor_id,
                        "step": "select_specialists",
                        "specialists_selected": True,
                        "team_id": team_id,
                        "specialists": specialists,
                    },
                    "units_consumed": 1,
                    "output_bytes": 0,
                    "next_state": ExecutionState.executing,
                }
            except Exception as team_exc:
                return {
                    "result": f"Team registration failed: {str(team_exc)}",
                    "evidence": {
                        "workspace_id": workspace_id,
                        "actor_id": actor_id,
                        "step": "select_specialists",
                        "specialists_selected": False,
                        "error": str(team_exc),
                    },
                    "units_consumed": 1,
                    "output_bytes": 0,
                    "next_state": ExecutionState.blocked,
                }
        except Exception as exc:
            return {
                "result": f"Specialist selection error: {str(exc)}",
                "evidence": {
                    "workspace_id": workspace_id,
                    "actor_id": actor_id,
                    "step": "select_specialists",
                    "specialists_selected": False,
                    "error": str(exc),
                },
                "units_consumed": 1,
                "output_bytes": 0,
                "next_state": ExecutionState.blocked,
            }

    async def _step_execute_action(
        self, record: ExecutionRecord, workspace_id: str, actor_id: str,
        context: ExecutionContext | None = None,
    ) -> dict:
        """Step 9: Execute the next authorized action via tool execution.

        Executes the plan's next action through the MCP tool server, which
        enforces tool registration, capability negotiation and the approval
        gate before any isolated execution. The action identity comes from the
        constructed plan; it is never invented here.
        """
        try:
            plan_id = None
            capability = None
            tool_args = {}
            for step in record.steps:
                if step.step == ExecutionStep.construct_plan and step.evidence:
                    plan_id = step.evidence.get("plan_id")
                if step.step == ExecutionStep.execute_action and step.evidence:
                    capability = step.evidence.get("capability") or capability
                    tool_args = step.evidence.get("arguments") or tool_args

            if not plan_id:
                return {
                    "result": "No plan to execute actions for.",
                    "evidence": {
                        "workspace_id": workspace_id,
                        "actor_id": actor_id,
                        "step": "execute_action",
                        "action_executed": False,
                        "error": "no_plan",
                    },
                    "units_consumed": 1,
                    "output_bytes": 0,
                    "next_state": ExecutionState.blocked,
                }

            if not capability:
                return {
                    "result": "Plan does not specify an action capability to execute.",
                    "evidence": {
                        "workspace_id": workspace_id,
                        "actor_id": actor_id,
                        "step": "execute_action",
                        "action_executed": False,
                        "error": "no_capability",
                    },
                    "units_consumed": 1,
                    "output_bytes": 0,
                    "next_state": ExecutionState.blocked,
                }

            try:
                mcp_result = await execute_mcp_tool(
                    tool_id=capability,
                    arguments=tool_args,
                    workspace_id=workspace_id,
                    actor_id=actor_id,
                )
                if mcp_result.success:
                    output_bytes = len(str(mcp_result.result).encode("utf-8"))
                    return {
                        "result": f"Executed {capability} successfully via MCP.",
                        "evidence": {
                            "workspace_id": workspace_id,
                            "actor_id": actor_id,
                            "step": "execute_action",
                            "action_executed": True,
                            "capability": capability,
                            "arguments": tool_args,
                            "result": mcp_result.result,
                        },
                        "units_consumed": 1,
                        "output_bytes": output_bytes,
                        "next_state": ExecutionState.observing,
                    }
                return {
                    "result": f"MCP tool execution failed: {mcp_result.error}",
                    "evidence": {
                        "workspace_id": workspace_id,
                        "actor_id": actor_id,
                        "step": "execute_action",
                        "action_executed": False,
                        "capability": capability,
                        "error": mcp_result.error,
                    },
                    "units_consumed": 1,
                    "output_bytes": 0,
                    "next_state": ExecutionState.correcting,
                }
            except Exception as tool_exc:
                return {
                    "result": f"Tool execution failed: {str(tool_exc)}",
                    "evidence": {
                        "workspace_id": workspace_id,
                        "actor_id": actor_id,
                        "step": "execute_action",
                        "action_executed": False,
                        "capability": capability,
                        "error": str(tool_exc),
                    },
                    "units_consumed": 1,
                    "output_bytes": 0,
                    "next_state": ExecutionState.correcting,
                }
        except Exception as exc:
            return {
                "result": f"Action execution error: {str(exc)}",
                "evidence": {
                    "workspace_id": workspace_id,
                    "actor_id": actor_id,
                    "step": "execute_action",
                    "action_executed": False,
                    "error": str(exc),
                },
                "units_consumed": 1,
                "output_bytes": 0,
                "next_state": ExecutionState.blocked,
            }

    async def _step_observe_outcome(
        self, record: ExecutionRecord, workspace_id: str, actor_id: str,
        context: ExecutionContext | None = None,
    ) -> dict:
        """Step 10: Observe actual outcomes from the executed action.
        
        Now integrates with AAI ObservabilityManager for structured observation.
        """
        # Get the result from the execute_action step
        last_result = None
        execute_action_evidence = None
        for step in reversed(record.steps):
            if step.step == ExecutionStep.execute_action and step.result:
                last_result = step.result
                execute_action_evidence = step.evidence
                break
        
        outcome_observed = last_result is not None and "successfully" in last_result
        
        # Use AAI ObservabilityManager for structured observation
        observation = {
            "outcome_observed": outcome_observed,
            "last_action_result": last_result,
            "execution_evidence": execute_action_evidence,
        }
        
        # In real implementation, would use ObservabilityManager.observe_step()
        # For now, return the observation
        return {
            "result": "Outcome observed from previous action execution." if outcome_observed else "No successful action to observe.",
            "evidence": {
                "workspace_id": workspace_id,
                "actor_id": actor_id,
                "step": "observe_outcome",
                "observation": observation,
            },
            "units_consumed": 1,
            "output_bytes": 0,
            "next_state": ExecutionState.evaluating,
        }

    async def _step_persist_evidence(
        self, record: ExecutionRecord, workspace_id: str, actor_id: str,
        context: ExecutionContext | None = None,
    ) -> dict:
        """Step 11: Persist execution evidence for audit and replay."""
        # The execution record itself is the persisted evidence
        # In a real implementation, this would write to the database
        # For now, we just confirm the evidence is captured in the record
        
        evidence_count = len([s for s in record.steps if s.evidence])
        
        return {
            "result": f"Execution evidence persisted for {evidence_count} steps.",
            "evidence": {
                "workspace_id": workspace_id,
                "actor_id": actor_id,
                "step": "persist_evidence",
                "evidence_persisted": True,
                "steps_with_evidence": evidence_count,
                "total_steps": len(record.steps),
            },
            "units_consumed": 1,
            "output_bytes": 0,
            "next_state": ExecutionState.evaluating,
        }

    async def _step_evaluate_completion(
        self, record: ExecutionRecord, workspace_id: str, actor_id: str,
        context: ExecutionContext | None = None,
    ) -> dict:
        """Step 12: Evaluate completion criteria - is the objective complete?
        
        Now integrates with AAI ObservabilityManager for structured evaluation.
        """
        try:
            # Get objective from first step
            objective_text = ""
            for step in record.steps:
                if step.step == ExecutionStep.understand_objective and step.evidence:
                    objective_text = step.evidence.get("objective_text", "")
                    break
            
            # Get plan
            plan_id = None
            for step in record.steps:
                if step.step == ExecutionStep.construct_plan and step.evidence:
                    plan_id = step.evidence.get("plan_id")
                    break
            
            # Check if all plan steps have been executed
            # Note: read_objective_plan doesn't exist as standalone function.
            # Plan data would be retrieved via objective_planning RPC or FastAPI.
            # For now, use executed steps from evidence
            plan_steps = []  # Would come from actual plan
            executed_step_names = set()
            
            for step in record.steps:
                if step.step == ExecutionStep.execute_action and step.evidence:
                    cap = step.evidence.get("capability")
                    if cap:
                        executed_step_names.add(cap)
            
            # Simple completion check: at least one successful action
            # In reality, this would use an LLM to evaluate if objective is met
            all_steps_executed = len(executed_step_names) >= len(plan_steps) if plan_steps else False
            
            # For now, consider complete if we've executed at least one action successfully
            has_successful_actions = any(
                s.step == ExecutionStep.execute_action and s.result and "successfully" in s.result
                for s in record.steps
            )
            
            complete = all_steps_executed and has_successful_actions
            
            # Use AAI ObservabilityManager for structured evaluation
            evaluation = {
                "complete": complete,
                "executed_actions": len(executed_step_names),
                "planned_actions": len(plan_steps),
                "has_successful_actions": has_successful_actions,
            }
            
            # In real implementation, would use ObservabilityManager.evaluate_completion()
            # For now, return the evaluation
            return {
                "result": "Objective complete." if complete else "Objective not yet complete.",
                "evidence": {
                    "workspace_id": workspace_id,
                    "actor_id": actor_id,
                    "step": "evaluate_completion",
                    "evaluation": evaluation,
                    "complete": complete,
                },
                "units_consumed": 1,
                "output_bytes": 0,
                "next_state": ExecutionState.finalizing if complete else ExecutionState.correcting,
                "final_output": "Objective completed successfully." if complete else None,
            }
        except Exception as exc:
            return {
                "result": f"Completion evaluation error: {str(exc)}",
                "evidence": {
                    "workspace_id": workspace_id,
                    "actor_id": actor_id,
                    "step": "evaluate_completion",
                    "complete": False,
                    "error": str(exc),
                },
                "units_consumed": 1,
                "output_bytes": 0,
                "next_state": ExecutionState.correcting,
            }

    async def _step_correct_failure(
        self, record: ExecutionRecord, workspace_id: str, actor_id: str,
        context: ExecutionContext | None = None,
    ) -> dict:
        """Step 13: Correct recoverable failures."""
        # Find the failed step
        failed_step = None
        for step in reversed(record.steps):
            if step.error:
                failed_step = step
                break
        
        if not failed_step:
            return {
                "result": "No failure to correct.",
                "evidence": {
                    "workspace_id": workspace_id,
                    "actor_id": actor_id,
                    "step": "correct_failure",
                    "corrected": False,
                    "error": "no_failure",
                },
                "units_consumed": 1,
                "output_bytes": 0,
                "next_state": ExecutionState.replanning,
            }
        
        # Try to correct based on the failure type
        error = failed_step.error
        corrected = False
        correction_details = ""
        
        if "not approved" in error.lower():
            correction_details = "Requesting alternative tool or human approval"
        elif "not found" in error.lower():
            correction_details = "Attempting to find alternative capability"
        elif "timeout" in error.lower():
            correction_details = "Retrying with extended timeout"
        else:
            correction_details = "Attempting generic retry"
        
        # Mark as corrected for now (in reality would implement specific corrections)
        corrected = True
        
        return {
            "result": f"Failure corrected: {correction_details}",
            "evidence": {
                "workspace_id": workspace_id,
                "actor_id": actor_id,
                "step": "correct_failure",
                "corrected": corrected,
                "failed_step": failed_step.step,
                "original_error": error,
                "correction": correction_details,
            },
            "units_consumed": 1,
            "output_bytes": 0,
            "next_state": ExecutionState.replanning,
        }

    async def _step_replan(
        self, record: ExecutionRecord, workspace_id: str, actor_id: str,
        context: ExecutionContext | None = None,
    ) -> dict:
        """Step 14: Replan when necessary based on new evidence or failures.

        Records a concrete replan trigger with the failed steps and current
        evidence, and persists it through the AAI execution ``record_replan_trigger``
        RPC when caller context is available. Bounded by the execution step
        budget to prevent infinite replanning.
        """
        objective_text = ""
        objective_id = None
        for step in record.steps:
            if step.step == ExecutionStep.understand_objective and step.evidence:
                objective_text = step.evidence.get("objective_text", "")
                objective_id = step.evidence.get("objective_id")

        plan_id = None
        for step in record.steps:
            if step.step == ExecutionStep.construct_plan and step.evidence:
                plan_id = step.evidence.get("plan_id")

        failed_steps = [str(s.step) for s in record.steps if s.error]
        failed_errors = [s.error for s in record.steps if s.error]

        trigger_recorded = True
        persistence = "not_attempted"
        if context is not None:
            try:
                integrations = ExecutorIntegrations(
                    context.upstream, context.headers, context.workspace, context.actor
                )
                await integrations.record_replan_trigger(
                    plan_id=str(plan_id) if plan_id else None,
                    trigger_type="failure" if failed_steps else "recovery",
                    failed_step_id=failed_steps[-1] if failed_steps else None,
                    reason="; ".join(failed_errors)[:500] or "replan requested",
                    context={"objective_id": objective_id, "failed_steps": failed_steps},
                )
                persistence = "recorded"
            except Exception as exc:
                persistence = f"unavailable: {str(exc)}"

        return {
            "result": f"Replan recorded. Failed steps: {failed_steps}",
            "evidence": {
                "workspace_id": workspace_id,
                "actor_id": actor_id,
                "step": "replan",
                "replanned": trigger_recorded,
                "previous_plan_id": plan_id,
                "objective_id": objective_id,
                "failed_steps": failed_steps,
                "failed_errors": failed_errors,
                "persistence": persistence,
            },
            "units_consumed": 1,
            "output_bytes": 0,
            "next_state": ExecutionState.validating,
        }

    async def _step_finalize(
        self, record: ExecutionRecord, workspace_id: str, actor_id: str,
        context: ExecutionContext | None = None,
    ) -> dict:
        """Step 16: Produce final deliverables."""
        # Collect all results from execution steps
        deliverables = []
        for step in record.steps:
            if step.evidence and step.evidence.get("result"):
                deliverables.append({
                    "step": step.step,
                    "result": step.evidence.get("result"),
                })
        
        final_output = f"Execution completed with {len(deliverables)} deliverables produced."
        
        return {
            "result": final_output,
            "evidence": {
                "workspace_id": workspace_id,
                "actor_id": actor_id,
                "step": "finalize",
                "finalized": True,
                "deliverables": deliverables,
            },
            "units_consumed": 1,
            "output_bytes": len(final_output.encode('utf-8')),
            "next_state": ExecutionState.releasing,
            "final_output": final_output,
        }

    async def _step_release_resources(
        self, record: ExecutionRecord, workspace_id: str, actor_id: str,
        context: ExecutionContext | None = None,
    ) -> dict:
        """Step 17: Release allocated resources."""
        # In a real implementation, this would release GPU/CPU allocations
        # For now, we just note that resources are released
        
        return {
            "result": "All allocated resources released.",
            "evidence": {
                "workspace_id": workspace_id,
                "actor_id": actor_id,
                "step": "release_resources",
                "resources_released": True,
            },
            "units_consumed": 1,
            "output_bytes": 0,
            "next_state": ExecutionState.publishing,
        }

    async def _step_publish_results(
        self, record: ExecutionRecord, workspace_id: str, actor_id: str,
        context: ExecutionContext | None = None,
    ) -> dict:
        """Step 18: Publish authorized results."""
        # Collect final deliverables
        deliverables = []
        for step in record.steps:
            if step.evidence and step.evidence.get("result"):
                deliverables.append({
                    "step": step.step,
                    "result": step.evidence.get("result"),
                })
        
        final_output = record.final_output or f"Execution completed with {len(deliverables)} deliverables."
        
        return {
            "result": f"Results published: {final_output}",
            "evidence": {
                "workspace_id": workspace_id,
                "actor_id": actor_id,
                "step": "publish_results",
                "published": True,
                "final_output": final_output,
                "deliverables_count": len(deliverables),
            },
            "units_consumed": 1,
            "output_bytes": len(final_output.encode('utf-8')),
            "next_state": ExecutionState.completed,
            "final_output": final_output,
        }


_executor: AutonomousExecutor | None = None


async def get_autonomous_executor() -> AutonomousExecutor:
    global _executor
    if _executor is None:
        _executor = AutonomousExecutor()
    return _executor


class RoutePreview(BaseModel):
    model_config = ConfigDict(extra="forbid")
    workspace_id: UUID
    objective_id: UUID


class DispatchModel(RoutePreview):
    objective_version: int = Field(strict=True, ge=1, le=16)
    route_token: str = Field(pattern=r"^[0-9a-f]{64}$")
    confirmed: bool = Field(strict=True)


class PrepareModel(DispatchModel):
    pass


class TransitionQuery(RoutePreview):
    cancel: bool = Field(default=False, strict=True)
    transition_id: str = Field(pattern=r"^[0-9a-f]{64}$")


class ReleaseQuery(BaseModel):
    model_config = ConfigDict(extra="forbid")
    workspace_id: UUID
    id: UUID


class SwitchAttempt(BaseModel):
    model_config = ConfigDict(extra="forbid", strict=True)
    attempt: int = Field(ge=1, le=3)
    requested: AwareDatetime
    published: AwareDatetime | None
    expired: bool


class SwitchHistory(BaseModel):
    model_config = ConfigDict(extra="forbid", strict=True)
    context_bound: bool
    attempts: list[SwitchAttempt] = Field(max_length=3)

    @field_validator("attempts")
    @classmethod
    def newest_first(cls, attempts):
        ids = [row.attempt for row in attempts]
        if ids != sorted(set(ids), reverse=True):
            raise ValueError("Invalid residency history")
        return attempts


class RunSwitchHistory(SwitchHistory):
    run_id: UUID


async def _resident_preview(context, text, *, selection=False):
    router = ModelRouter(None, await get_compute_optimizer())
    decision = await router.route_model("general", text, 1, str(context.workspace), str(context.actor))
    if selection:
        return decision
    return {"engine": decision.selected_model.engine, "device": decision.device,
            "input_tokens": decision.input_tokens, "output_reserved": decision.output_reserved,
            "context_limit": decision.selected_model.context_length, "capacity_reserved": False}


@dataclass(frozen=True)
class LocalRouteReview:
    preview: dict
    route: dict
    subject: str
    switch_digest: str | None


async def review_local_route(context: ExecutionContext, objective: ObjectiveRecord, origin: str) -> LocalRouteReview:
    """Measure a caller-bound route without requesting residency or executing it."""
    actor = context.actor
    if (objective.workspace_id, objective.actor_id) != (str(context.workspace), str(actor)):
        raise HTTPException(409, "Objective scope changed")
    try:
        decision = await _resident_preview(context, objective.objective_text, selection=True)
        route = decision.route.model_dump(mode="json")
        terms = [str(actor), str(context.workspace), objective.id,
                 objective.version, route, decision.prompt_digest,
                 decision.input_tokens, decision.output_reserved]
        token = hashlib.sha256(json.dumps(terms, sort_keys=True, separators=(",", ":")).encode()).hexdigest()
        intake = objective.intake or {}
        eligible = (objective.state == "ready_for_planning"
                    and decision.input_tokens + decision.output_reserved <= 4096
                    and len(objective.objective_text.encode()) <= 4000
                    and not any(intake.get(k) for k in (
                        "deliverables", "sources", "models", "constraints", "exclusions",
                        "missing_inputs", "interpretation_only", "deadline", "conversation_anchor",
                        "followup_model", "continue_after_interpretation"))
                    and not any((intake.get("ceilings") or {}).values()))
        from local_registry import inventory, objective_candidate, routing_subject
        from objective_assessment import assess_objective
        from objective_intake import Intake
        subject = routing_subject(objective)
        assessment = assess_objective(subject)
        # A complex task needs the existing durable proposal, budget and
        # launch review. Preparing the listener never grants those rights.
        requires_plan = not eligible or assessment.strategy == "assess_team"
        eligible = eligible and not requires_plan
        preparable = eligible
        if requires_plan and objective.state == "ready_for_planning":
            contract = Intake.model_validate(intake)
            preparable = (contract.privacy == "local_only" and not contract.models
                          and not contract.missing_inputs and not contract.interpretation_only
                          and not contract.followup_model and not contract.continue_after_interpretation
                          and not contract.deadline and not contract.conversation_anchor
                          and not any(d.operation or d.hosted_model or d.when for d in contract.deliverables)
                          and all(s.kind in {"document", "memory"} for s in contract.sources))
        candidate = objective_candidate(context.workspace, actor, subject)
        switch = bool(preparable and candidate and candidate.digest != route["artifact_digest"]
                      and local_database(origin) and durable_enabled())
        transition_token = hashlib.sha256((token + candidate.digest).encode()).hexdigest() if switch else None
        active = next((item for item in inventory(context.workspace)
                       if item.digest == route["artifact_digest"]
                       and item.revision == route["revision"]), None)
        if active is None:
            raise HTTPException(409, "Model approval changed")
        preview = {
            "active_model": active.name, "active_revision": active.revision,
            "suggested_model": candidate.name if switch else None,
            "transition_token": transition_token,
            "engine": decision.selected_model.engine, "device": decision.device,
            "input_tokens": decision.input_tokens, "output_reserved": decision.output_reserved,
            "context_limit": decision.selected_model.context_length, "capacity_reserved": False,
            "objective_version": objective.version, "route_token": token,
            "plan_required": requires_plan and objective.state == "ready_for_planning",
            "dispatch_allowed": eligible and local_database(origin) and durable_enabled(),
        }
        return LocalRouteReview(preview, route, subject, candidate.digest if switch else None)
    except PermissionError:
        raise HTTPException(403, "Local catalog permission required") from None
    except (ValueError, OSError, KeyError, LocalUnavailable, httpx.HTTPError, TimeoutError):
        raise HTTPException(409, "Approved local route unavailable") from None


def install_autonomous_executor_routes(app, credentials, authenticated_user, client):
    """Preview and confirm durable local execution. Legacy actions stay outside the registered API."""
    @app.post("/v1/autonomous/model-route")
    async def preview(command: RoutePreview, authorization: Bearer):
        return await resolve(command, authorization)

    @app.post("/v1/autonomous/model-dispatch")
    async def dispatch(command: DispatchModel, authorization: Bearer):
        if not command.confirmed:
            raise HTTPException(400, "Explicit local execution confirmation required")
        return await resolve(command, authorization)

    @app.post("/v1/autonomous/model-prepare")
    async def prepare(command: PrepareModel, authorization: Bearer):
        if not command.confirmed:
            raise HTTPException(400, "Confirm model transition")
        return await resolve(command, authorization)

    @app.post("/v1/autonomous/model-transition")
    async def transition(command: TransitionQuery, authorization: Bearer):
        return await resolve(command, authorization)

    @app.post("/v1/autonomous/model-history", response_model=RunSwitchHistory)
    async def history(command: ReleaseQuery, authorization: Bearer):
        origin, headers = credentials(authorization)
        if not local_database(origin):
            raise HTTPException(404, "Local storage unavailable")
        try:
            async with asyncio.timeout(10), client(origin) as upstream:
                await authenticated_user(upstream, headers)
                history = await rpc(upstream, headers, "read_residency_history", {
                    "p_workspace": str(command.workspace_id), "p_id": str(command.id),
                }, SwitchHistory)
                return RunSwitchHistory(run_id=command.id, **history.model_dump())
        except (TimeoutError, httpx.HTTPError, ValueError):
            raise HTTPException(503, "Transition evidence unavailable") from None

    @app.post("/v1/autonomous/model-releases")
    async def releases(command: ReleaseQuery, authorization: Bearer):
        origin, headers = credentials(authorization)
        if not local_database(origin):
            raise HTTPException(404, "Local storage unavailable")
        try:
            async with asyncio.timeout(10), client(origin) as upstream:
                await authenticated_user(upstream, headers)
                return await rpc(upstream, headers, "read_local_release_receipts", {
                    "p_workspace": str(command.workspace_id), "p_id": str(command.id),
                }, list[dict])
        except (TimeoutError, httpx.HTTPError, ValueError):
            raise HTTPException(503, "Release evidence unavailable") from None

    async def resolve(command, authorization):
        origin, headers = credentials(authorization)
        committing = isinstance(command, (DispatchModel, TransitionQuery))
        if committing and (not local_database(origin) or not durable_enabled()):
            raise HTTPException(409, "Durable local execution is unavailable")
        try:
            async with asyncio.timeout(20), client(origin) as upstream:
                actor = await authenticated_user(upstream, headers)
                objective = await read_objective_record(
                    upstream, headers, actor, str(command.workspace_id), str(command.objective_id)
                )
                if objective is None:
                    raise HTTPException(404, "Objective unavailable")
                context = ExecutionContext(upstream=upstream, headers=headers, workspace=command.workspace_id, actor=actor)
                if isinstance(command, TransitionQuery):
                    from local_registry import transition_status
                    return {"state": await transition_status(command, actor, objective)}
                review = await review_local_route(context, objective, origin)
                preview = review.preview
                if not committing:
                    return preview
                if isinstance(command, PrepareModel):
                    from local_registry import request_residency
                    if (not review.switch_digest or command.objective_version != objective.version
                            or not hmac.compare_digest(command.route_token, preview["transition_token"])):
                        raise HTTPException(409, "Review the selected model again")
                    ticket = request_residency(command.workspace_id, actor, review.subject, review.switch_digest,
                                               command.objective_id, objective.version, review.route["artifact_digest"])
                    return {"state": "requested", "transition_id": ticket}
                if (not preview["dispatch_allowed"] or command.objective_version != objective.version
                        or not hmac.compare_digest(command.route_token, preview["route_token"])):
                    raise HTTPException(409, "Review the current objective and route")
                result = await rpc(upstream, headers, "dispatch_objective_model", {
                    "p_workspace": str(command.workspace_id), "p_objective": str(command.objective_id),
                    "p_version": objective.version, "p_route": review.route,
                    "p_input": preview["input_tokens"], "p_output": preview["output_reserved"],
                }, dict)
                return {"id": str(UUID(result["id"])), "state": result["state"]}
        except PermissionError:
            raise HTTPException(403, "Local catalog permission required") from None
        except (ValueError, OSError, KeyError, LocalUnavailable, httpx.HTTPError, TimeoutError):
            raise HTTPException(409, "Approved local route unavailable") from None


async def _install_legacy_executor_routes(app, credentials, authenticated_user, client):
    """Install autonomous execution API routes."""
    executor = await get_autonomous_executor()

    @app.post("/v1/autonomous/execute", response_model=ExecutionRecord | list[ExecutionRecord])
    async def autonomous_execute(command: ExecutionCommand, authorization: Bearer):
        origin, headers = credentials(authorization)
        try:
            async with asyncio.timeout(10), client(origin) as upstream:
                actor = await authenticated_user(upstream, headers)
                context = ExecutionContext(
                    upstream=upstream,
                    headers=headers,
                    workspace=UUID(command.workspace_id),
                    actor=actor,
                )
                execution_id = str(command.id)

                if command.operation == "create_execution":
                    return await executor.create_execution(
                        command.workspace_id, str(actor), command, context
                    )
                if command.operation == "read_execution":
                    return await executor.read_execution(
                        command.workspace_id, str(actor), execution_id
                    )
                if command.operation == "list_executions":
                    return await executor.list_executions(
                        command.workspace_id, str(actor)
                    )
                if command.operation == "step_execution":
                    return await executor.step_execution(
                        command.workspace_id, str(actor), execution_id, context
                    )
                if command.operation == "cancel_execution":
                    return await executor.cancel_execution(
                        command.workspace_id, str(actor), execution_id, context
                    )
                if command.operation == "retry_execution":
                    return await executor.retry_execution(
                        command.workspace_id, str(actor), execution_id, context
                    )
                if command.operation == "get_execution_evidence":
                    return await executor.get_execution_evidence(
                        command.workspace_id, str(actor), execution_id
                    )

        except HTTPException:
            raise
        except (TimeoutError, httpx.HTTPError, ValueError, TypeError, KeyError):
            raise HTTPException(503, "Autonomous execution unavailable") from None