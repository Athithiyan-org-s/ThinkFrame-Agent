"""AAI Pipeline - Autonomous Adaptive Intelligence pipeline implementation.

Implements AAI-02 through AAI-04:
- AAI-02: Objective intake, root run contract, one-agent fast path
- AAI-03: Autonomous intent assessment, capability registry, structured plan proposals and validator
- AAI-04: Persist adaptive plan revisions, agent identities, dependency graph and shared root budget

All operations are caller-authenticated, workspace-scoped, and PostgreSQL-authoritative.
No Ollama dependency.
"""
import asyncio
from dataclasses import dataclass, field, replace
from datetime import datetime, timezone
from enum import StrEnum
from typing import Any, Literal, Optional
from uuid import UUID, uuid4

import httpx
from fastapi import HTTPException
from pydantic import BaseModel, ConfigDict, Field

from autonomous_executor_integrations import ExecutorIntegrations, get_executor_integrations
from objective_intake import Intake, ObjectiveRecord, read_objective as read_objective_record
from mcp_tools import list_mcp_tools


PERMISSION_UNAVAILABLE = "permission unavailable"


class IntentComplexity(StrEnum):
    simple = "simple"
    moderate = "moderate"
    complex = "complex"


class PlanStatus(StrEnum):
    draft = "draft"
    validated = "validated"
    executing = "executing"
    completed = "completed"
    failed = "failed"
    replanning = "replanning"


@dataclass(frozen=True)
class IntentAssessment:
    complexity: IntentComplexity
    required_capabilities: list[str]
    estimated_steps: int
    estimated_tokens: int
    estimated_vram_mb: int
    confidence: float
    reasoning: str


@dataclass(frozen=True)
class StructuredPlan:
    plan_id: str
    objective_id: str
    workspace_id: str
    actor_id: str
    steps: list[dict]
    dependencies: dict[str, list[str]]
    total_estimated_tokens: int
    total_estimated_vram_mb: int
    status: PlanStatus = PlanStatus.draft
    created_at: datetime = field(default_factory=lambda: datetime.now(timezone.utc))
    updated_at: datetime = field(default_factory=lambda: datetime.now(timezone.utc))


def runnable_plan(plan: StructuredPlan) -> bool:
    """Only explicitly optional work can remain unresolved in a runnable plan."""
    required = {s["id"] for s in plan.steps if s.get("arguments", {}).get("required", True) is not False}
    if not required:
        return False
    for step in plan.steps:
        if step["id"] in required and not required.issuperset(step.get("depends_on", [])):
            return False
        if step.get("executable", True) is True:
            if not step.get("capability") or step.get("source") not in ("rust", "mcp"):
                return False
        elif (step.get("executable") is not False or step["id"] in required
              or step.get("capability") is not None or step.get("source") != "unavailable"
              or step.get("estimated_tokens") != 0 or step.get("estimated_vram_mb") != 0):
            return False
    return True


@dataclass(frozen=True)
class PlanRevision:
    revision_id: str
    plan_id: str
    revision_number: int
    steps: list[dict]
    dependencies: dict[str, list[str]]
    changed_by: str
    change_reason: str
    created_at: datetime = field(default_factory=lambda: datetime.now(timezone.utc))


@dataclass(frozen=True)
class AgentIdentity:
    agent_id: str
    plan_id: str
    role: str
    capabilities: list[str]
    assigned_steps: list[str]
    budget_tokens: int
    budget_vram_mb: int
    created_at: datetime = field(default_factory=lambda: datetime.now(timezone.utc))


@dataclass(frozen=True)
class DependencyGraph:
    plan_id: str
    nodes: dict[str, dict]  # step_id -> {capability, arguments, depends_on}
    edges: list[tuple[str, str]]  # (from_step, to_step)
    topological_order: list[str]


@dataclass(frozen=True)
class RootBudget:
    budget_id: str
    plan_id: str
    total_tokens: int
    total_vram_mb: int
    allocated_tokens: int = 0
    allocated_vram_mb: int = 0
    shared_reserve_tokens: int = 0
    shared_reserve_vram_mb: int = 0


class IntentAssessor:
    """Assesses objective intent and determines complexity and requirements."""

    def __init__(self, integrations: ExecutorIntegrations):
        self._integrations = integrations

    async def assess(
        self,
        objective_text: str,
        context: list[dict],
    ) -> IntentAssessment:
        """Assess the intent and complexity of an objective."""
        # No intent_assessment handler is registered. Derive a bounded
        # estimate locally without sending objective text or memory to tools.
        complexity = self._heuristic_complexity(objective_text)
        required_caps = self._infer_capabilities(objective_text, complexity)
        weight = list(IntentComplexity).index(complexity) + 1
        return IntentAssessment(
            complexity=complexity,
            required_capabilities=required_caps,
            estimated_steps=len(required_caps) + 2,
            estimated_tokens=500 * weight,
            estimated_vram_mb=1024 * weight,
            confidence=0.7,
            reasoning=f"Heuristic assessment based on objective text analysis",
        )

    @staticmethod
    def tool_complexity(outputs: list[dict]) -> IntentComplexity:
        """Classify coordination in the reviewed DAG independently of prompt wording."""
        if len(outputs) == 1:
            return IntentComplexity.simple
        parents = set()
        for output in outputs:
            after = output["after"]
            if len(after) > 1 or parents.intersection(after):
                return IntentComplexity.complex  # fan-in or fan-out
            parents.update(after)
        return IntentComplexity.moderate

    def _heuristic_complexity(self, text: str) -> IntentComplexity:
        """Heuristic complexity assessment based on keywords."""
        text_lower = text.lower()
        
        complex_keywords = ["analyze", "research", "design", "architect", "implement", "optimize", 
                           "refactor", "debug", "integrate", "deploy", "orchestrate"]
        moderate_keywords = ["create", "build", "develop", "write", "generate", "summarize",
                            "compare", "evaluate", "review", "plan", "organize"]
        
        complex_score = sum(1 for kw in complex_keywords if kw in text_lower)
        moderate_score = sum(1 for kw in moderate_keywords if kw in text_lower)
        
        if complex_score >= 2:
            return IntentComplexity.complex
        elif moderate_score >= 2 or complex_score >= 1:
            return IntentComplexity.moderate
        return IntentComplexity.simple

    def _infer_capabilities(self, text: str, complexity: IntentComplexity) -> list[str]:
        """Infer required capabilities from objective text."""
        text_lower = text.lower()
        capabilities = []
        
        capability_keywords = {
            "research": ["research", "investigate", "find", "search", "discover"],
            "analysis": ["analyze", "evaluate", "assess", "compare", "review"],
            "coding": ["implement", "code", "program", "develop", "refactor", "debug"],
            "data_analysis": ["data", "statistics", "visualize", "chart", "graph", "dataset"],
            "document": ["write", "document", "report", "summarize", "create"],
            "media": ["image", "video", "audio", "generate", "edit", "process"],
            "web": ["web", "api", "http", "scrape", "crawl", "fetch"],
            "planning": ["plan", "strategize", "organize", "schedule", "orchestrate"],
        }
        
        for cap, keywords in capability_keywords.items():
            if any(kw in text_lower for kw in keywords):
                capabilities.append(cap)
        
        # Add complexity-based defaults
        if complexity == IntentComplexity.complex:
            capabilities.extend(["planning", "analysis"])
        elif complexity == IntentComplexity.moderate:
            capabilities.append("analysis")
        
        return list(dict.fromkeys(capabilities))


class CapabilityRegistry:
    """Registry of available capabilities with dynamic discovery."""

    def __init__(self, integrations: ExecutorIntegrations):
        self._integrations = integrations

    async def get_all_capabilities(self) -> list[dict]:
        """Get all available capabilities from all sources."""
        all_caps = []

        # The in-process MCP tool server is the authoritative capability
        # source. Remote connector/provider/worker discovery RPCs are not
        # present in the authoritative schema, so they are not fabricated;
        # the registry reports only capabilities it can actually enumerate.
        try:
            mcp_tools = await list_mcp_tools()
            for t in mcp_tools:
                if t.status.value != 'available':
                    continue
                category = getattr(t, "category", None)
                all_caps.append({
                    "name": t.tool_id,
                    "display_name": t.name,
                    "description": t.description,
                    "category": getattr(category, "value", str(category)) if category is not None else "",
                    "source": "mcp",
                })
        except Exception:
            pass

        # Sandbox tools are available only inside a fenced worker.
        from pathlib import Path
        from tool_registry import CAPABILITIES, SOCKET, enabled
        if (enabled() and callable(getattr(self._integrations, "run_sandbox", None))
                and Path(SOCKET).is_socket()):
            all_caps.extend(
                {"name": name, "description": cap.description,
                 "category": "sandbox", "source": "rust"}
                for name, cap in CAPABILITIES.items() if cap.agent_grant
            )
        return all_caps

    async def find_capabilities_for_task(self, required_caps: list[str]) -> dict[str, list[dict]]:
        """Find available capabilities matching required capabilities."""
        all_caps = await self.get_all_capabilities()
        matches = {}
        
        for req_cap in required_caps:
            matches[req_cap] = [
                cap for cap in all_caps
                # Descriptive keyword overlap is not authority to execute a
                # write tool. Rust inputs require an explicit deliverable.
                if cap.get("source") == "mcp" and cap.get("name") == req_cap
            ]
        
        return matches


class PlanReceiptError(Exception):
    """The worker cannot confirm a planning decision or acknowledgement."""


def capability_granted(reply: dict) -> bool:
    """Only an explicit denial can remove an optional step from the plan."""
    if (not isinstance(reply, dict) or type(reply.get("eligible")) is not bool
            or not isinstance(reply.get("reason", ""), str)):
        raise PlanReceiptError()
    return reply["eligible"]


def validation_decision(reply: dict, flag: str, details: str) -> bool:
    if not isinstance(reply, dict) or type(reply.get(flag)) is not bool:
        raise PlanReceiptError()
    problems = reply.get(details, [])
    if (not isinstance(problems, list) or not all(isinstance(item, str) for item in problems)
            or reply[flag] and problems):
        raise PlanReceiptError()
    return reply[flag]


class PlanBuilder:
    """Builds structured plans from intent assessments."""

    def __init__(self, integrations: ExecutorIntegrations, capability_registry: CapabilityRegistry):
        self._integrations = integrations
        self._capability_registry = capability_registry

    async def build_plan(
        self,
        objective_id: str,
        workspace_id: str,
        actor_id: str,
        intent: IntentAssessment,
        context: list[dict],
        deliverables: list | None = None,
    ) -> StructuredPlan:
        """Build a structured plan from the objective's real source information.

        When the retained objective carries requested deliverables, one plan
        step is built per deliverable (real decomposition, real dependency
        graph from the deliverable ``after`` ordering). Each step's capability
        is resolved against the real capability registry; a step whose
        capability cannot be resolved is explicitly marked unavailable rather
        than being given a fabricated identifier. Without deliverables, the
        prior intent-capability matching is used as a fallback.
        """
        steps: list[dict] = []

        if deliverables:
            steps = await self._build_deliverable_steps(deliverables, intent)
            deps = {step["id"]: step["depends_on"] for step in steps}
        else:
            # Fallback: intent-capability matching against real capabilities.
            cap_matches = await self._capability_registry.find_capabilities_for_task(
                intent.required_capabilities
            )
            step_counter = 0
            for cap_name, matches in cap_matches.items():
                if not matches:
                    continue
                best_match = matches[0]
                step_id = f"step_{step_counter}"
                step_counter += 1
                steps.append({
                    "id": step_id,
                    "name": f"{cap_name}_{step_counter}",
                    "capability": best_match.get("name", cap_name),
                    "source": best_match.get("source", "unknown"),
                    "executable": True,
                    "unavailable_reason": None,
                    "arguments": self._generate_arguments(cap_name, intent, context),
                    "depends_on": [],
                    "estimated_tokens": intent.estimated_tokens // max(1, len(cap_matches)),
                    "estimated_vram_mb": intent.estimated_vram_mb // max(1, len(cap_matches)),
                })
            for i in range(1, len(steps)):
                steps[i]["depends_on"] = [steps[i-1]["id"]]
            deps = {step["id"]: step["depends_on"] for step in steps}

        total_tokens = sum(s["estimated_tokens"] for s in steps)
        total_vram = max(s["estimated_vram_mb"] for s in steps) if steps else 0

        return StructuredPlan(
            plan_id=str(uuid4()),
            objective_id=objective_id,
            workspace_id=workspace_id,
            actor_id=actor_id,
            steps=steps,
            dependencies=deps,
            total_estimated_tokens=total_tokens,
            total_estimated_vram_mb=total_vram,
            status=PlanStatus.draft,
        )

    async def _build_deliverable_steps(
        self, deliverables: list, intent: IntentAssessment
    ) -> list[dict]:
        """Build one explicitly-scoped plan step per requested deliverable."""
        registry_caps = await self._capability_registry.get_all_capabilities()
        registered = {str(c.get("name")): c for c in registry_caps if c.get("name")}
        count = max(1, len(deliverables))
        steps: list[dict] = []
        unavailable = set()
        for deliverable in deliverables:
            deliverable_id = deliverable["id"]
            outcome = deliverable.get("outcome", "")
            completion = deliverable.get("completion", "")
            capability, source, reason = self._resolve_deliverable_capability(
                deliverable, registered
            )
            parents = deliverable.get("after", [])
            if unavailable.intersection(parents):
                capability, source, reason = None, "unavailable", "dependency unavailable"
            elif capability and deliverable.get("required") is False:
                # Only an explicit denial can skip an optional tool. Transport
                # failures must still stop planning. Eligibility is checked
                # again at validation and dispatch for every runnable step.
                grant = await self._integrations.evaluate_capability_eligibility(capability)
                if not capability_granted(grant):
                    capability, source, reason = None, "unavailable", PERMISSION_UNAVAILABLE
            if capability is None:
                unavailable.add(deliverable_id)
            steps.append({
                "id": str(deliverable_id),
                "name": str(outcome)[:80],
                "capability": capability,
                "source": source,
                "executable": capability is not None,
                "unavailable_reason": reason,
                "arguments": {
                    "outcome": outcome,
                    "completion": completion,
                    "required": bool(deliverable.get("required", True)),
                    "operation": deliverable.get("operation"),
                    "objective_context": intent.reasoning,
                },
                "depends_on": list(parents),
                "estimated_tokens": max(1, intent.estimated_tokens // count) if capability and source != "rust" else 0,
                "estimated_vram_mb": 0 if source in {"rust", "unavailable"} else max(1, intent.estimated_vram_mb // count),
            })
        return steps

    def _resolve_deliverable_capability(
        self, deliverable: dict, registered: dict
    ) -> tuple:
        """Resolve a deliverable to a real registered capability, or report why
        none exists. Only registered tool identities are ever returned; an
        unresolvable deliverable yields an explicit unavailable reason so an
        unsupported plan is never mistaken for an executable one.
        """
        # A draft tool output is not a released graph outcome. Never drop a
        # conditional predicate and run the optional branch unconditionally.
        if deliverable.get("when") is not None:
            return None, "unavailable", "requires a released specialist outcome"
        operation = deliverable.get("operation")
        if isinstance(operation, dict) and operation.get("action") == "tool":
            tool = operation.get("tool")
            if tool and registered.get(str(tool), {}).get("source") == "rust":
                return str(tool), "rust", None
            if tool:
                return None, "unavailable", (
                    f"operation tool '{tool}' is not a registered executable capability"
                )
        return None, "unavailable", (
            "deliverable has no registered executable capability bound"
        )

    def _generate_arguments(self, capability: str, intent: IntentAssessment, context: list[dict]) -> dict:
        """Generate arguments for a capability based on intent."""
        return {
            "objective_context": intent.reasoning,
            "complexity": intent.complexity.value,
            "context_summary": str(context)[:500],
        }


class PlanValidator:
    """Validates structured plans."""

    def __init__(self, integrations: ExecutorIntegrations):
        self._integrations = integrations

    async def validate(self, plan: StructuredPlan) -> dict:
        """Validate a structured plan."""
        validation_results = {
            "valid": True,
            "errors": [],
            "warnings": [],
        }

        from graphlib import CycleError, TopologicalSorter

        ids = [step["id"] for step in plan.steps]
        if (not ids or len(ids) != len(set(ids)) or set(ids) != set(plan.dependencies)
                or any(len(parents) != len(set(parents)) for parents in plan.dependencies.values())
                or any(step.get("depends_on", []) != plan.dependencies[step["id"]]
                       for step in plan.steps)
                or any(dep not in plan.dependencies
                       for deps in plan.dependencies.values() for dep in deps)):
            return {"valid": False, "errors": ["Invalid dependency references"], "warnings": []}
        try:
            TopologicalSorter(plan.dependencies).prepare()
        except CycleError:
            return {"valid": False, "errors": ["Cyclic plan dependencies"], "warnings": []}

        # Check for cycles
        cycle_result = await self._integrations.validate_dependency_graph(plan.steps)
        if not validation_decision(cycle_result, "valid", "errors"):
            validation_results["valid"] = False
            validation_results["errors"].extend(cycle_result.get("errors") or ["Invalid plan dependencies"])

        # Check capability eligibility
        for step in plan.steps:
            cap_name = step.get("capability")
            if cap_name:
                eligibility = await self._integrations.evaluate_capability_eligibility(cap_name)
                if not capability_granted(eligibility):
                    validation_results["valid"] = False
                    validation_results["errors"].append(
                        f"Capability '{cap_name}' not eligible: {eligibility.get('reason', 'unknown')}"
                    )

        # Check resource compatibility
        if plan.total_estimated_vram_mb > 4096:  # RTX 3050 4GB limit
            validation_results["warnings"].append(
                f"Plan VRAM estimate ({plan.total_estimated_vram_mb}MB) exceeds GPU limit (4096MB)"
            )

        # Check runtime compatibility
        runtime_check = await self._integrations.check_runtime_compatibility({
            "steps": plan.steps,
            "total_vram_mb": plan.total_estimated_vram_mb,
        })
        if not validation_decision(runtime_check, "compatible", "reasons"):
            validation_results["valid"] = False
            validation_results["errors"].extend(runtime_check.get("reasons") or ["Incompatible runtime"])

        return validation_results


class PlanPersistence:
    """Persists plan revisions and metadata."""

    def __init__(self, integrations: ExecutorIntegrations, *, required: bool = False):
        self.required = required
        self._integrations = integrations

    def _confirm(self, receipt, row_key, **expected):
        if not self.required:
            return
        if (not isinstance(receipt, dict) or receipt.get("state") != "recorded"
                or not isinstance(receipt.get(row_key), str)
                or any(type(receipt.get(k)) is not type(v) or receipt[k] != v
                       for k, v in expected.items())):
            raise PlanReceiptError()
        try:
            if not UUID(receipt[row_key]).int:
                raise PlanReceiptError()
        except ValueError:
            raise PlanReceiptError() from None

    async def save_plan(self, plan: StructuredPlan, intent: Optional["IntentAssessment"] = None) -> str:
        """Save a plan (creates initial revision) through the authoritative RPCs.

        Records the structured plan together with its originating intent and
        the initial revision. Worker execution requires persistence. User-scoped planning
        may proceed when privileged persistence is unavailable.
        """
        intent_dict = None
        if intent is not None:
            intent_dict = {
                "complexity": getattr(intent.complexity, "value", str(intent.complexity)),
                "required_capabilities": intent.required_capabilities,
                "estimated_steps": intent.estimated_steps,
                "estimated_tokens": intent.estimated_tokens,
                "estimated_vram_mb": intent.estimated_vram_mb,
                "confidence": intent.confidence,
                "reasoning": intent.reasoning,
            }
        try:
            receipt = await self._integrations.record_structured_plan(
                objective_id=plan.objective_id,
                plan_id=plan.plan_id,
                steps=plan.steps,
                dependencies=plan.dependencies,
                total_estimated_tokens=plan.total_estimated_tokens,
                total_estimated_vram_mb=plan.total_estimated_vram_mb,
                status=getattr(plan.status, "value", str(plan.status)),
                intent=intent_dict,
            )
            self._confirm(receipt, "plan_id", plan_id_str=plan.plan_id, workspace_id=plan.workspace_id,
                          actor_id=plan.actor_id, objective_id=plan.objective_id, status=plan.status.value)
        except Exception:
            if self.required:
                raise

        revision = PlanRevision(
            revision_id=str(uuid4()),
            plan_id=plan.plan_id,
            revision_number=1,
            steps=plan.steps,
            dependencies=plan.dependencies,
            changed_by="system",
            change_reason="Initial plan creation",
        )
        try:
            receipt = await self._integrations.record_plan_revision(
                plan_id=plan.plan_id,
                revision_number=revision.revision_number,
                steps=revision.steps,
                dependencies=revision.dependencies,
                changed_by=revision.changed_by,
                change_reason=revision.change_reason,
            )
            self._confirm(receipt, "revision_id", plan_id=plan.plan_id, revision_number=revision.revision_number)
        except Exception:
            if self.required:
                raise
        return receipt["revision_id"] if self.required else revision.revision_id

    async def save_revision(
        self,
        plan: StructuredPlan,
        revision_number: int,
        changed_by: str,
        change_reason: str,
    ) -> PlanRevision:
        """Save a plan revision through the authoritative RPC."""
        revision = PlanRevision(
            revision_id=str(uuid4()),
            plan_id=plan.plan_id,
            revision_number=revision_number,
            steps=plan.steps,
            dependencies=plan.dependencies,
            changed_by=changed_by,
            change_reason=change_reason,
        )
        try:
            receipt = await self._integrations.record_plan_revision(
                plan_id=plan.plan_id,
                revision_number=revision_number,
                steps=plan.steps,
                dependencies=plan.dependencies,
                changed_by=changed_by,
                change_reason=change_reason,
            )
            self._confirm(receipt, "revision_id", plan_id=plan.plan_id, revision_number=revision.revision_number)
        except Exception:
            if self.required:
                raise
        return replace(revision, revision_id=receipt["revision_id"]) if self.required else revision

    def _confirm_allocation(self, receipt, row_key, *, legacy, **allocation):
        if not self.required:
            return
        # 14300 echoed only totals or agent names. During a rolling upgrade
        # never treat a partial scoped reply as an old acknowledgement.
        if isinstance(receipt, dict) and set(receipt) == {"state", row_key, *legacy}:
            self._confirm(receipt, row_key, **legacy)
        else:
            self._confirm(receipt, row_key, **legacy, workspace_id=str(self._integrations.workspace),
                          actor_id=str(self._integrations.actor), **allocation)

    async def save_agent_identities(
        self,
        plan: StructuredPlan,
        agents: list[AgentIdentity],
    ) -> list[str]:
        """Save agent identities for a plan through the authoritative RPC."""
        agent_ids = []
        for agent in agents:
            try:
                receipt = await self._integrations.record_agent_identity(
                    plan_id=plan.plan_id,
                    agent_id=agent.agent_id,
                    role=agent.role,
                    capabilities=agent.capabilities,
                    assigned_steps=agent.assigned_steps,
                    budget_tokens=agent.budget_tokens,
                    budget_vram_mb=agent.budget_vram_mb,
                )
                self._confirm_allocation(
                    receipt, "identity_id",
                    legacy=dict(plan_id=plan.plan_id, agent_id=agent.agent_id, role=agent.role),
                    capabilities=agent.capabilities, assigned_steps=agent.assigned_steps,
                    budget_tokens=agent.budget_tokens, budget_vram_mb=agent.budget_vram_mb,
                )
            except Exception:
                if self.required:
                    raise
            agent_ids.append(agent.agent_id)
        return agent_ids

    async def save_dependency_graph(self, graph: DependencyGraph) -> str:
        """Save dependency graph through the authoritative RPC."""
        try:
            receipt = await self._integrations.record_dependency_graph(
                plan_id=graph.plan_id,
                nodes=graph.nodes,
                edges=[list(edge) for edge in graph.edges],
                topological_order=graph.topological_order,
            )
            if self.required:
                if isinstance(receipt, dict) and set(receipt) == {"graph_id", "state", "plan_id", "node_count"}:
                    # The original 14300 RPC put the edge count under node_count.
                    # Accept only its exact shape during a rolling upgrade.
                    expected = {"node_count": len(graph.edges)}
                else:
                    expected = dict(workspace_id=str(self._integrations.workspace),
                                    actor_id=str(self._integrations.actor),
                                    node_count=len(graph.nodes), edge_count=len(graph.edges))
                self._confirm(receipt, "graph_id", plan_id=graph.plan_id, **expected)
        except Exception:
            if self.required:
                raise
        return graph.plan_id

    async def save_root_budget(self, budget: RootBudget) -> str:
        """Save root budget through the authoritative RPC."""
        try:
            receipt = await self._integrations.record_root_budget(
                plan_id=budget.plan_id,
                budget_id=budget.budget_id,
                total_tokens=budget.total_tokens,
                total_vram_mb=budget.total_vram_mb,
                allocated_tokens=budget.allocated_tokens,
                allocated_vram_mb=budget.allocated_vram_mb,
                shared_reserve_tokens=budget.shared_reserve_tokens,
                shared_reserve_vram_mb=budget.shared_reserve_vram_mb,
            )
            self._confirm_allocation(
                receipt, "budget_id",
                legacy=dict(plan_id=budget.plan_id, total_tokens=budget.total_tokens,
                            total_vram_mb=budget.total_vram_mb),
                budget_key=budget.budget_id, allocated_tokens=budget.allocated_tokens,
                allocated_vram_mb=budget.allocated_vram_mb, shared_reserve_tokens=budget.shared_reserve_tokens,
                shared_reserve_vram_mb=budget.shared_reserve_vram_mb,
            )
        except Exception:
            if self.required:
                raise
        return budget.budget_id


def _chain_slots(keys: list[str], ancestors: dict[str, set[str]], width: int) -> dict[str, int]:
    """Reuse an identity along a chain, folding excess chains into the slot limit."""
    if width == 1:
        return dict.fromkeys(keys, 0)

    # Maximum matching on reachability gives a minimum chain cover. Paths
    # may cross other specialists. Only endpoints in this scope share a slot.
    successor = {}
    # Prefer nearer ancestors, breaking ties in the original plan order.
    candidates = sorted(keys, key=lambda k: -len(ancestors[k]))

    def attach(child, visited):
        for parent in candidates:
            if parent not in ancestors[child] or parent in visited:
                continue
            visited.add(parent)
            if parent not in successor or attach(successor[parent], visited):
                successor[parent] = child
                return True
        return False

    for key in keys:
        attach(key, set())
    predecessor = {child: parent for parent, child in successor.items()}
    slots = {}
    count = 0
    for key in keys:
        if key in predecessor:
            slots[key] = slots[predecessor[key]]
        else:
            slots[key] = count % width
            count += 1
    return slots


class AAIOrchestrator:
    """Orchestrates the AAI pipeline for objectives."""

    def __init__(self, integrations: ExecutorIntegrations, *, require_persistence: bool = False):
        self._integrations = integrations
        self._intent_assessor = IntentAssessor(integrations)
        self._capability_registry = CapabilityRegistry(integrations)
        self._plan_builder = PlanBuilder(integrations, self._capability_registry)
        self._plan_validator = PlanValidator(integrations)
        self._plan_persistence = PlanPersistence(integrations, required=require_persistence)

    async def process_objective(
        self,
        objective_id: str,
        workspace_id: str,
        actor_id: str,
        *, include_assignments: bool = False,
    ) -> dict:
        """Process an objective through the full AAI pipeline.

        Reads the retained objective through the authoritative user-scoped
        intake RPC. The durable worker uses prepare_execution separately.
        """
        objective = await read_objective_record(
            self._integrations.client, self._integrations.headers,
            self._integrations.actor, workspace_id, objective_id
        )
        if not objective:
            raise HTTPException(404, "Objective unavailable")
        return await self.process_objective_with_intake(
            objective, workspace_id, actor_id, include_assignments=include_assignments
        )

    async def process_objective_with_intake(
        self,
        objective: "ObjectiveRecord",
        workspace_id: str,
        actor_id: str,
        *, include_assignments: bool = False,
    ) -> dict:
        """Run the AAI pipeline for an already-read retained objective.

        Separating the objective read from the pipeline lets the user-scoped
        path and the trusted service-role worker path share one implementation
        rather than duplicating it.
        """
        if (objective.workspace_id, objective.actor_id) != (workspace_id, actor_id):
            raise HTTPException(409, "Objective scope changed")
        if objective.state != "ready_for_planning" or not objective.intake:
            raise HTTPException(409, "Review the current objective")
        deliverables = self._extract_deliverables(objective)
        if not deliverables:
            return await self._review_text_route(objective)

        context, intent = await self._assess_intent(objective, deliverables)
        plan = await self._plan_builder.build_plan(
            objective_id=str(objective.id),
            workspace_id=workspace_id,
            actor_id=actor_id,
            intent=intent,
            context=context,
            deliverables=deliverables,
        )

        validation = await self._plan_validator.validate(plan)
        await self._record_plan_validation(plan, validation)

        if not validation["valid"]:
            return {
                "error": "Plan validation failed",
                "plan_id": plan.plan_id,
                "validation": validation,
            }

        # An unsupported or empty plan is never treated as a successful
        # executable plan; it yields an explicit, actionable limitation.
        if not self._plan_is_executable(plan):
            return {
                "status": "limited",
                "reason": "no_executable_plan",
                "plan_id": plan.plan_id,
                "detail": self._plan_limitation_detail(plan),
                "intent": {
                    "complexity": getattr(intent.complexity, "value", str(intent.complexity)),
                    "required_capabilities": intent.required_capabilities,
                    "estimated_steps": intent.estimated_steps,
                },
            }

        plan = replace(plan, status=PlanStatus.validated)
        dep_graph, budget, agents = self._build_execution_objects(plan)

        await self._plan_persistence.save_plan(plan, intent)
        await self._plan_persistence.save_dependency_graph(dep_graph)
        await self._plan_persistence.save_root_budget(budget)
        await self._plan_persistence.save_agent_identities(plan, agents)

        summary = {
            "status": "planned",
            "plan_id": plan.plan_id,
            "intent": {
                "complexity": intent.complexity.value,
                "required_capabilities": intent.required_capabilities,
                "estimated_steps": intent.estimated_steps,
            },
            "plan": {
                "steps": len(plan.steps),
                "unavailable": self._plan_limitation_detail(plan),
                "total_tokens": plan.total_estimated_tokens,
                "total_vram_mb": plan.total_estimated_vram_mb,
            },
            "agents": len(agents),
            "budget": {
                "total_tokens": budget.total_tokens,
                "total_vram_mb": budget.total_vram_mb,
            },
        }

        if include_assignments:
            # Pass structure to the executor without copying tool inputs into evidence.
            summary["plan"]["steps"] = [
                {key: step[key] for key in ("id", "capability", "depends_on")}
                for step in plan.steps if step.get("executable") is not False
            ]
            summary["agents"] = [
                {"member_id": agent.agent_id, "role": agent.role,
                 "capabilities": agent.capabilities, "assigned_steps": agent.assigned_steps}
                for agent in agents
            ]
        return summary

    async def prepare_execution(
        self,
        objective: "ObjectiveRecord",
        workspace_id: str,
        actor_id: str,
    ) -> dict:
        """Plan, validate and persist, returning the execution bundle for the
        trusted worker - or an explicit limitation/clarification state.

        The worker executes only a ``planned`` bundle (a validated plan whose
        required steps resolve to registered capabilities). A ``limited``
        bundle carries actionable capability-limitation detail; a ``failed``
        bundle carries authoritative validation errors. No bundle fabricates an
        executable plan.
        """
        scope = (workspace_id, actor_id)
        if (scope != (objective.workspace_id, objective.actor_id)
                or scope != (str(self._integrations.workspace), str(self._integrations.actor))):
            raise PlanReceiptError("AAI_OBJECTIVE_SCOPE_MISMATCH")
        deliverables = self._extract_deliverables(objective)
        if not deliverables:
            return {"status": "limited", "reason": "tool_review_required"}
        context, intent = await self._assess_intent(objective, deliverables)

        plan = await self._plan_builder.build_plan(
            objective_id=str(objective.id),
            workspace_id=workspace_id,
            actor_id=actor_id,
            intent=intent,
            context=context,
            deliverables=deliverables,
        )

        validation = await self._plan_validator.validate(plan)
        await self._record_plan_validation(plan, validation)

        if not validation["valid"]:
            return {
                "status": "failed",
                "error": "Plan validation failed",
                "plan_id": plan.plan_id,
                "validation": validation,
            }

        if not self._plan_is_executable(plan):
            return {
                "status": "limited",
                "reason": "no_executable_plan",
                "plan_id": plan.plan_id,
                "detail": self._plan_limitation_detail(plan),
            }

        plan = replace(plan, status=PlanStatus.validated)
        dep_graph, budget, agents = self._build_execution_objects(plan)

        await self._plan_persistence.save_plan(plan, intent)
        await self._plan_persistence.save_dependency_graph(dep_graph)
        await self._plan_persistence.save_root_budget(budget)
        await self._plan_persistence.save_agent_identities(plan, agents)

        return {
            "status": "planned",
            "plan": plan,
            "dependency_graph": dep_graph,
            "agents": agents,
            "budget": budget,
            "intent": {
                "complexity": getattr(intent.complexity, "value", str(intent.complexity)),
                "required_capabilities": intent.required_capabilities,
            },
        }

    async def _assess_intent(self, objective, outputs):
        """Keep saved tool inputs independent of personal memory and keyword inference."""
        context = []
        required = [item for item in outputs if item["required"]]
        if required and all((item.get("operation") or {}).get("action") == "tool" for item in required):
            names = list(dict.fromkeys(item["operation"]["tool"] for item in required))
            intent = IntentAssessment(
                complexity=self._intent_assessor.tool_complexity(outputs),
                required_capabilities=names, estimated_steps=len(outputs),
                estimated_tokens=0, estimated_vram_mb=0, confidence=1.0,
                reasoning="Explicit tool inputs and dependency order from saved objective.",
            )
        else:
            intent = await self._intent_assessor.assess(objective.objective_text, context)
        try:
            receipt = await self._integrations.record_intent_assessment(
                objective_id=str(objective.id),
                complexity=getattr(intent.complexity, "value", str(intent.complexity)),
                required_capabilities=intent.required_capabilities,
                estimated_steps=intent.estimated_steps,
                estimated_tokens=intent.estimated_tokens,
                estimated_vram_mb=intent.estimated_vram_mb,
                confidence=intent.confidence,
                reasoning=intent.reasoning,
            )
            self._plan_persistence._confirm(
                receipt, "assessment_id", workspace_id=objective.workspace_id, actor_id=objective.actor_id,
                objective_id=str(objective.id), complexity=intent.complexity.value,
                estimated_steps=intent.estimated_steps,
            )
        except (ValueError, RecursionError):
            if self._plan_persistence.required:
                raise PlanReceiptError("AAI_INVALID_ASSESSMENT") from None
        except Exception:
            # Only the caller-scoped preview can proceed without a service-role write.
            if self._plan_persistence.required:
                raise
        return context, intent

    async def _record_plan_validation(self, plan, validation) -> None:
        """Worker plans need evidence of validation even when planning is limited."""
        valid = validation.get("valid") is True
        try:
            receipt = await self._integrations.record_plan_validation(
                plan_id=plan.plan_id, valid=valid,
                errors=validation.get("errors", []), warnings=validation.get("warnings", []),
            )
            self._plan_persistence._confirm(receipt, "validation_id", plan_id=plan.plan_id, valid=valid)
        except Exception:
            if self._plan_persistence.required:
                raise

    def _extract_deliverables(self, objective) -> list:
        """Return the retained objective's requested deliverables (real source)."""
        intake = objective.intake or {}
        if "deliverables" not in intake:
            return []
        # A partial plan must never quietly discard malformed work or turn
        # a required dependency into an optional one. Revalidate the stored
        # contract before resolving any of its capabilities.
        try:
            checked = Intake.model_validate(intake)
        except (ValueError, TypeError, RecursionError):
            raise PlanReceiptError("AAI_INVALID_INTAKE") from None
        return [item.model_dump(mode="json") for item in checked.deliverables]

    def _plan_is_executable(self, plan) -> bool:
        return runnable_plan(plan)

    def _plan_limitation_detail(self, plan) -> list:
        """Actionable per-step capability-limitation detail for a non-executable
        plan."""
        return [
            {"step": s.get("id"), "reason": s.get("unavailable_reason")}
            for s in plan.steps
            if not s.get("executable", True)
        ]

    def _build_execution_objects(self, plan):
        """Build the dependency graph, root budget and agent identities for a
        validated plan."""
        dep_graph = DependencyGraph(
            plan_id=plan.plan_id,
            nodes={step["id"]: step for step in plan.steps},
            edges=[(dep, step_id) for step_id, deps in plan.dependencies.items() for dep in deps],
            topological_order=self._topological_sort(plan.dependencies),
        )
        slots = max(1, min(4, getattr(self._integrations, "parallel_limit", 1)))
        ancestors = {}
        scopes = {}
        for key in dep_graph.topological_order:
            parents = plan.dependencies[key]
            ancestors[key] = set(parents).union(*(ancestors[parent] for parent in parents))
            step = dep_graph.nodes[key]
            if step.get("executable") is not False:
                scope = (step.get("source"), step["capability"])
                scopes.setdefault(scope, []).append(key)

        assignments = {}
        for scope, keys in scopes.items():
            # The single device lock already serializes a GPU-only specialist.
            width = 1 if all(dep_graph.nodes[k].get("estimated_vram_mb") for k in keys) else slots
            for key, slot in _chain_slots(keys, ancestors, width).items():
                assignments[key] = (scope, slot)
        groups = {}
        for key in dep_graph.topological_order:
            if key in assignments:
                groups.setdefault(assignments[key], []).append(dep_graph.nodes[key])

        agents = []
        for i, ((scope, _), steps) in enumerate(groups.items()):
            capability = scope[1]
            agents.append(AgentIdentity(
                agent_id=f"agent_{plan.plan_id[:8]}_{i}",
                plan_id=plan.plan_id,
                role=capability,
                capabilities=[capability],
                assigned_steps=[s["id"] for s in steps],
                budget_tokens=sum(s.get("estimated_tokens", 0) for s in steps),
                budget_vram_mb=max(s.get("estimated_vram_mb", 0) for s in steps),
            ))
        allocated = sum(a.budget_tokens for a in agents)
        peak = max((a.budget_vram_mb for a in agents), default=0)
        budget = RootBudget(
            budget_id=str(uuid4()),
            plan_id=plan.plan_id,
            total_tokens=plan.total_estimated_tokens,
            total_vram_mb=plan.total_estimated_vram_mb,
            allocated_tokens=allocated,
            allocated_vram_mb=peak,
            shared_reserve_tokens=plan.total_estimated_tokens - allocated,
            shared_reserve_vram_mb=plan.total_estimated_vram_mb - peak,
        )
        return dep_graph, budget, agents

    async def _review_text_route(self, objective: ObjectiveRecord) -> dict:
        """A plan can supply a review token. Only confirmed model dispatch can use it."""
        from autonomous_executor import ExecutionContext, review_local_route
        from local_run_contracts import local_database

        scope = self._integrations
        origin = str(scope.client.base_url)
        if not local_database(origin):
            raise HTTPException(404, "Private model review unavailable")
        try:
            Intake.model_validate(objective.intake)
        except ValueError:
            raise HTTPException(409, "Refresh the retained objective") from None
        context = ExecutionContext(scope.client, scope.headers, scope.workspace, scope.actor)
        review = await review_local_route(context, objective, origin)
        return {
            "status": "plan_required" if review.preview["plan_required"] else "review_required",
            "objective_id": objective.id,
            "fast_path": not review.preview["plan_required"],
            "execution_authorized": False,
            "preview": review.preview,
        }

    def _topological_sort(self, dependencies: dict[str, list[str]]) -> list[str]:
        """Topological sort of dependency graph."""
        from graphlib import TopologicalSorter

        # The mapping contains predecessors, not outgoing edges. Reject
        # undeclared predecessors instead of creating implicit work items.
        if any(dep not in dependencies for deps in dependencies.values() for dep in deps):
            raise ValueError("Unknown plan dependency")
        return list(TopologicalSorter(dependencies).static_order())


async def get_aai_orchestrator(
    client: httpx.AsyncClient,
    headers: dict,
    workspace: UUID,
    actor: UUID,
) -> AAIOrchestrator:
    """Create an AAIOrchestrator instance."""
    integrations = await get_executor_integrations(client, headers, workspace, actor)
    return AAIOrchestrator(integrations)


async def process_objective_aai(
    client: httpx.AsyncClient,
    headers: dict,
    workspace: UUID,
    actor: UUID,
    objective_id: str,
) -> dict:
    """Process an objective through the full AAI pipeline."""
    integrations = await get_executor_integrations(client, headers, workspace, actor)
    orchestrator = AAIOrchestrator(integrations)
    return await orchestrator.process_objective(str(objective_id), str(workspace), str(actor))