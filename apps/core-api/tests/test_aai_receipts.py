"""Dependency release must follow scoped step persistence."""
import asyncio
from dataclasses import replace
from types import SimpleNamespace
from uuid import uuid4

import pytest

from aai_execution import AAIExecutionEngine, ExecutionReceiptError
from aai_pipeline import AAIOrchestrator, PlanBuilder, PlanStatus, StructuredPlan
from durable_worker import JobFailure


class Ledger:
    parallel_limit = 2

    def __init__(self):
        self.workspace, self.actor = uuid4(), uuid4()
        self.events, self.drafts = [], []
        self.failed = None
        self.fault = None
        self.first_id = str(uuid4())
        self.delegation_id = str(uuid4())
        self.join_id = str(uuid4())
        self.joins = []
        self.reservations = []

    async def capability_fence(self, plan, resource, token, acquire):
        self.reservations.append((plan, resource, token, acquire))
        if self.fault == "busy":
            return False
        if self.fault == "claim_timeout" and acquire:
            raise JobFailure("AAI_FENCE_UNCONFIRMED")
        if self.fault == "release_timeout" and not acquire:
            raise JobFailure("AAI_FENCE_UNCONFIRMED")
        return True

    async def run_sandbox(self, step):
        self.events.append(("run", step["id"]))
        await asyncio.sleep(0)
        if self.failed == step["id"]:
            if self.fault == "raised":
                raise RuntimeError("private data")
            if self.fault == "lost":
                raise JobFailure("AAI_LEASE_LOST")
            if isinstance(self.fault, dict):
                return SimpleNamespace(**self.fault)
            return SimpleNamespace(success=False, result=None, error="private data")
        return SimpleNamespace(success=True, result={}, error=None)

    async def record_execution_step(self, **row):
        key = row["step_id"]
        self.events.append((row["status"], key))
        receipt = dict(step_id=self.first_id if key == "a" else str(uuid4()),
                       step_id_str=key, plan_id=row["plan_id"], status=row["status"], state="recorded")
        if key == "b":
            if self.fault == "ownership":
                raise JobFailure("AAI_LEASE_LOST")
            if self.fault == "duplicate":
                receipt["step_id"] = self.first_id
            if isinstance(self.fault, str) and self.fault in receipt:
                receipt[self.fault] = "foreign"
        return receipt

    async def record_delegation(self, **row):
        assert row["parent_step_id"] == "join" and row["child_steps"] == ["a", "b"]
        assert row["status"] == ("failed" if self.failed else "completed")
        assert ("run", "join") not in self.events
        assert self.events[-1] == ("completed", "b")
        return dict(delegation_id=self.delegation_id, plan_id=row["plan_id"],
                    delegation_id_str="foreign" if self.fault == "delegation" else row["delegation_id"],
                    state="recorded", delegation_type="synthesis")

    async def record_fan_in_result(self, **row):
        self.joins.append(row)
        assert row["delegation_id"] == self.delegation_id
        assert ("run", "join") not in self.events
        if self.fault == "join_timeout":
            raise TimeoutError
        if self.fault == "join_lease":
            raise JobFailure("AAI_LEASE_LOST")
        return dict(delegation_id="foreign" if self.fault == "join_scope" else self.delegation_id,
                    state="recorded", success=1 if self.fault == "join_success" else row["success"],
                    fan_in_id=self.delegation_id if self.fault == "join_duplicate" else self.join_id)

    async def record_deliverable_artifact(self, **row):
        self.drafts.append(row)
        return dict(artifact_id=str(uuid4()), status="draft",
                    content_digest="bad" if self.fault == "digest" else "a" * 64)


def execute(ledger):
    deps = {"a": [], "b": [], "join": ["a", "b"], "tail": ["join"]}
    steps = [dict(id=key, depends_on=parents, source="rust", capability="text_stats")
             for key, parents in deps.items()]
    plan = StructuredPlan(str(uuid4()), str(uuid4()), str(ledger.workspace), str(ledger.actor),
                          steps, deps, 0, 0, status=PlanStatus.validated)
    if ledger.fault == "draft":
        plan = replace(plan, status=PlanStatus.draft)
    if ledger.fault == "duplicate_edge":
        deps["join"].append("a")
    graph, budget, agents = AAIOrchestrator(ledger)._build_execution_objects(plan)
    if ledger.fault == "duplicate_agent":
        agents[1] = replace(agents[1], agent_id=agents[0].agent_id)
    if ledger.fault == "budget":
        budget = replace(budget, total_tokens=5)
    engine = AAIExecutionEngine(ledger)
    try:
        return asyncio.run(engine.execute_plan(plan, agents, graph, budget))
    finally:
        assert not engine._fence._fences


def test_parallel_wave_persisted_before_join():
    ledger = Ledger()
    result = execute(ledger)
    assert result["success"] and result["evaluation"]["recorded_steps"] == 4
    assert ledger.events[:5] == [("run", "a"), ("run", "b"), ("completed", "a"),
                                 ("completed", "b"), ("run", "join")]
    assert ledger.drafts[-1]["content"]["execution_complete"]
    assert result["evaluation"]["join_receipts"] == {"join": ledger.join_id}
    assert len(ledger.joins) == 1 and ledger.joins[0]["success"]
    children = ledger.joins[0]["child_results"]
    assert children[0] == {"step_id": "a", "receipt_id": ledger.first_id, "success": True}
    assert [c["step_id"] for c in children] == ["a", "b"]


def test_failure_blocks_descendants_but_records_independent_branch():
    ledger = Ledger()
    ledger.failed = "a"
    assert not execute(ledger)["success"]
    assert ledger.joins[0]["success"] is False
    assert ledger.events[2:] == [("failed", "a"), ("completed", "b"),
                                 ("skipped", "join"), ("skipped", "tail")]


@pytest.mark.parametrize("fault", ["step_id", "plan_id", "step_id_str", "status", "state", "duplicate", "ownership"])
def test_receipt_failure_stops_scheduling(fault):
    ledger = Ledger()
    ledger.fault = fault
    with pytest.raises(JobFailure if fault == "ownership" else ExecutionReceiptError):
        execute(ledger)
    assert ("run", "join") not in ledger.events and not ledger.drafts


def test_invalid_artifact_digest_prevents_final_synthesis():
    ledger = Ledger()
    ledger.fault = "digest"
    assert not execute(ledger)["success"]
    assert [item["artifact_kind"] for item in ledger.drafts] == ["intermediate"]


@pytest.mark.parametrize("fault", ["delegation", "join_scope", "join_success", "join_duplicate",
                                   "join_timeout", "join_lease"])
def test_join_requires_matching_receipts_and_lease(fault):
    ledger = Ledger()
    ledger.fault = fault
    with pytest.raises(JobFailure if fault == "join_lease" else ExecutionReceiptError):
        execute(ledger)
    assert [event for event in ledger.events if event[0] == "run"] == [("run", "a"), ("run", "b")]
    assert len(ledger.joins) == (0 if fault == "delegation" else 1)
    assert not ledger.drafts


@pytest.mark.parametrize("fault", ["draft", "duplicate_edge", "duplicate_agent", "budget"])
def test_invalid_plan_cannot_start_tools(fault):
    ledger = Ledger()
    ledger.fault = fault
    with pytest.raises(ValueError):
        execute(ledger)
    assert not ledger.events and not ledger.drafts


def test_conditional_tools_need_released_specialist_evidence():
    builder = PlanBuilder(None, None)
    task = {"operation": {"action": "tool", "tool": "text_stats", "input": "fixture"}}
    registered = {"text_stats": {"source": "rust"}}
    assert builder._resolve_deliverable_capability(task, registered)[0] == "text_stats"
    task["when"] = {"node": "prior", "field": "kind", "op": "equals", "value": "workflow_run"}
    assert builder._resolve_deliverable_capability(task, registered)[0] is None


@pytest.mark.parametrize("failure, code", [
    (None, "AAI_TOOL_FAILED"),
    ("raised", "AAI_TOOL_FAILED"),
    (dict(success=1, result={}), "AAI_INVALID_TOOL_RESULT"),
    (dict(success=True, result=None), "AAI_INVALID_TOOL_RESULT"),
    (dict(success=True, result={}, error="private data"), "AAI_INVALID_TOOL_RESULT"),
    (dict(success=True, result={"tokens_used": True}), "AAI_INVALID_TOOL_USAGE"),
    (dict(success=True, result={"vram_used_mb": -1}), "AAI_INVALID_TOOL_USAGE"),
    (dict(success=True, result={"tokens_used": 2**31}), "AAI_INVALID_TOOL_USAGE"),
    (dict(success=True, result={"tokens_used": 1}), "AAI_STEP_BUDGET_EXCEEDED"),
    (dict(success=True, result={"vram_used_mb": 1}), "AAI_STEP_BUDGET_EXCEEDED"),
])
def test_untrusted_or_over_budget_result_cannot_release_join(failure, code):
    ledger = Ledger()
    ledger.failed, ledger.fault = "a", failure
    outcome = execute(ledger)
    first = outcome["results"][0]
    assert not outcome["success"] and first.error == code and first.result is None
    assert ("run", "join") not in ledger.events
    assert "private data" not in repr((ledger.drafts, outcome))
    if code == "AAI_STEP_BUDGET_EXCEEDED":
        assert first.tokens_used + first.vram_used_mb == 1


def test_tool_lease_loss_aborts_wave_before_publication():
    ledger = Ledger()
    ledger.failed, ledger.fault = "a", "lost"
    with pytest.raises(JobFailure):
        execute(ledger)
    assert not ledger.joins and not ledger.drafts
    # Drain an already authorized sibling. Never release the join.
    assert ledger.events == [("run", "a"), ("run", "b"), ("completed", "b")]


@pytest.mark.parametrize("fault, code", [
    ("busy", "AAI_RESOURCE_BUSY"),
    ("claim_timeout", "AAI_FENCE_UNCONFIRMED"),
    ("release_timeout", "AAI_RELEASE_UNCONFIRMED"),
])
def test_reservation_required_before_dispatch_and_completion(fault, code):
    ledger = Ledger()
    ledger.fault = fault
    with pytest.raises(JobFailure) as exc:
        execute(ledger)
    assert exc.value.code == code and exc.value.retryable is (fault == "busy")
    assert bool(ledger.events) is (fault == "release_timeout")
    if fault == "busy":
        assert len(ledger.reservations) == 1
    else:
        claim, release = ledger.reservations
        assert claim[:3] == release[:3] and claim[-1] and not release[-1]


@pytest.mark.parametrize(("slots", "vram", "expected"), [
    (1, 0, [["a", "b", "c", "join", "tail"]]),
    (2, 0, [["a", "c", "join", "tail"], ["b"]]),
    (4, 0, [["a", "join", "tail"], ["b"], ["c"]]),
    (4, 128, [["a", "b", "c", "join", "tail"]]),
])
def test_team_reuses_identity_across_waves_and_accounts_once(slots, vram, expected):
    ledger = Ledger()
    ledger.parallel_limit = slots
    deps = {"a": [], "b": [], "c": [], "join": ["a", "b", "c"], "tail": ["join"]}
    steps = [dict(id=k, depends_on=parents, source="rust", capability="text_stats",
                  estimated_tokens=2, estimated_vram_mb=vram) for k, parents in deps.items()]
    plan = StructuredPlan(str(uuid4()), str(uuid4()), str(ledger.workspace), str(ledger.actor),
                          steps, deps, 10, vram, status=PlanStatus.validated)
    graph, budget, agents = AAIOrchestrator(ledger)._build_execution_objects(plan)
    assert [a.assigned_steps for a in agents] == expected
    assert sum(a.budget_tokens for a in agents) == budget.allocated_tokens == 10
    assert budget.allocated_vram_mb == vram
    assert budget.shared_reserve_tokens == budget.shared_reserve_vram_mb == 0
    engine = AAIExecutionEngine(ledger)
    for forged in (replace(budget, shared_reserve_tokens=1), replace(budget, allocated_vram_mb=True)):
        with pytest.raises(ValueError):
            asyncio.run(engine.execute_plan(plan, agents, graph, forged))
    assert not ledger.reservations


def test_specialists_do_not_cross_authority_boundaries():
    ledger = Ledger()
    deps = {"a": [], "b": ["a"], "c": ["b"]}
    steps = [dict(id=k, depends_on=parents, source="mcp" if k == "b" else "rust",
                  capability="sha256" if k == "c" else "text_stats") for k, parents in deps.items()]
    plan = StructuredPlan(str(uuid4()), str(uuid4()), str(ledger.workspace), str(ledger.actor),
                          steps, deps, 0, 0, status=PlanStatus.validated)
    graph, budget, agents = AAIOrchestrator(ledger)._build_execution_objects(plan)
    assert [a.assigned_steps for a in agents] == [["a"], ["b"], ["c"]]
    forged = [replace(agents[0], assigned_steps=["a", "b"]), agents[2]]
    with pytest.raises(ValueError):
        asyncio.run(AAIExecutionEngine(ledger).execute_plan(plan, forged, graph, budget))
    assert not ledger.reservations


class PartialLedger(Ledger):
    def __init__(self):
        super().__init__()
        self.records = []

    async def get_all_capabilities(self):
        return [dict(name=tool, source="rust") for tool in ("text_stats", "sha256")]

    async def evaluate_capability_eligibility(self, capability):
        return {"eligible": capability == "text_stats"}

    async def record_execution_step(self, **row):
        self.records.append(row)
        return await super().record_execution_step(**row)


def requested(key, tool="text_stats", **fields):
    return dict(id=key, outcome="Result " + key, completion="Check " + key,
                operation=dict(action="tool", tool=tool, input="example"), **fields)


def build(ledger, outputs):
    planner = AAIOrchestrator(ledger)
    objective = SimpleNamespace(intake=dict(surface="agent_studio", instructions="Count", deliverables=outputs))
    items = planner._extract_deliverables(objective)
    return asyncio.run(PlanBuilder(ledger, ledger).build_plan(
        str(uuid4()), str(ledger.workspace), str(ledger.actor),
        SimpleNamespace(estimated_tokens=100, estimated_vram_mb=128, reasoning="test"), [], items))


@pytest.mark.parametrize("branch", [
    requested("extra", "sha256", required=False),
    requested("extra", "media_info", required=False) | {
        "operation": {"action": "tool", "tool": "media_info", "input": "89504e470d0a1a0a"}},
    requested("extra", required=False, after=["b"], when={"node": "b", "field": "kind", "op": "exists"}),
])
def test_optional_branch_and_its_descendants_are_never_dispatched(branch):
    ledger = PartialLedger()
    planner = AAIOrchestrator(ledger)
    plan = build(ledger, [requested("a"), requested("b", after=["a"]), branch,
                          requested("child", after=["extra"], required=False),
                          requested("other", after=["b"], required=False)])
    assert planner._plan_is_executable(plan)
    plan = replace(plan, status=PlanStatus.validated)
    graph, budget, agents = planner._build_execution_objects(plan)
    assert len(agents) == 1 and agents[0].assigned_steps == ["a", "b", "other"]
    assert budget.allocated_tokens == budget.total_tokens == 0
    result = asyncio.run(AAIExecutionEngine(ledger).execute_plan(plan, agents, graph, budget, objective_version=4))
    assert all(row["content"]["objective_version"] == 4 for row in ledger.drafts)
    assert {row["step_id"] for row in ledger.drafts[:-1] if row["content"]["required"]} == {"a", "b"}
    assert {r["deliverable_id"] for r in ledger.drafts[-1]["content"]["deliverable_outcomes"]
            if r["required"]} == {"a", "b"}
    assert not result["success"] and result["evaluation"]["required_complete"]
    assert result["evaluation"]["failed_steps"] == 0 and result["evaluation"]["skipped_steps"] == 2
    assert [key for event, key in ledger.events if event == "run"] == ["a", "b", "other"]
    assert [r[1] for r in ledger.reservations] == ["capability:text_stats"] * 2
    skipped = [r for r in ledger.records if r["status"] == "skipped"]
    assert [r["error"] for r in skipped] == ["OPTIONAL_UNAVAILABLE", "DEPENDENCY_BLOCKED"]
    assert all(not r["arguments"] and not r["agent_id"] and not r["capability"] for r in skipped)
    final = ledger.drafts[-1]["content"]
    assert not final["execution_complete"] and final["steps_succeeded"] == 3
    assert sum(s["step_status"] == "skipped" for s in final["deliverable_outcomes"]) == 2


def test_required_work_is_not_silently_dropped():
    from aai_pipeline import PlanReceiptError
    ledger = PartialLedger()
    task = dict(id="need", outcome="Unresolved", completion="Check")
    plan = build(ledger, [requested("a"), task])
    planner = AAIOrchestrator(ledger)
    assert not planner._plan_is_executable(plan)
    with pytest.raises(PlanReceiptError):
        build(ledger, [requested("a", required=False), requested("b", after=["a"])])
    with pytest.raises(PlanReceiptError):
        build(ledger, [requested("a"), None])
    assert not ledger.events


def test_independent_successor_can_run_before_slow_sibling_finishes():
    class Overlap(PartialLedger):
        async def run_sandbox(self, step):
            if step["id"] == "slow":
                await asyncio.wait_for(released.wait(), timeout=1)
            if step["id"] == "child":
                assert ("completed", "fast") in self.events
                released.set()
            return await super().run_sandbox(step)

    released = asyncio.Event()
    ledger = Overlap()
    plan = replace(build(ledger, [requested("slow"), requested("fast"),
                                  requested("child", after=["fast"])]), status=PlanStatus.validated)
    graph, budget, agents = AAIOrchestrator(ledger)._build_execution_objects(plan)
    assert [a.assigned_steps for a in agents] == [["slow"], ["fast", "child"]]
    result = asyncio.run(AAIExecutionEngine(ledger).execute_plan(plan, agents, graph, budget))
    assert result["success"] and released.is_set()
    assert ledger.events.index(("run", "child")) < ledger.events.index(("completed", "slow"))


def test_minimum_specialist_chains_include_indirect_dependencies():
    ledger = Ledger()
    ledger.parallel_limit = 4
    deps = {"a": [], "b": [], "bridge": ["a"], "shared": ["a", "b"], "exclusive": ["bridge"]}
    steps = [dict(id=k, depends_on=parents, source="rust", estimated_tokens=1,
                  capability="sha256" if k == "bridge" else "text_stats") for k, parents in deps.items()]
    plan = StructuredPlan(str(uuid4()), str(uuid4()), str(ledger.workspace), str(ledger.actor),
                          steps, deps, 5, 0, status=PlanStatus.validated)
    _, budget, agents = AAIOrchestrator(ledger)._build_execution_objects(plan)
    assert [a.assigned_steps for a in agents] == [["a", "exclusive"], ["b", "shared"], ["bridge"]]
    assert budget.allocated_tokens == 5


def test_optional_tail_does_not_outrank_required_path():
    ledger = PartialLedger()
    ledger.parallel_limit = 1
    plan = replace(build(ledger, [requested("short"), requested("start"),
                                  requested("finish", after=["start"]),
                                  requested("extra", after=["short"], required=False),
                                  requested("tail", after=["extra"], required=False)]), status=PlanStatus.validated)
    graph, budget, agents = AAIOrchestrator(ledger)._build_execution_objects(plan)
    asyncio.run(AAIExecutionEngine(ledger).execute_plan(plan, agents, graph, budget))
    assert [k for event, k in ledger.events if event == "run"] == ["start", "short", "finish", "extra", "tail"]


def test_receipts_use_monotonic_integer_milliseconds(monkeypatch):
    ledger = PartialLedger()
    plan = replace(build(ledger, [requested("measure")]), status=PlanStatus.validated)
    graph, budget, agents = AAIOrchestrator(ledger)._build_execution_objects(plan)
    ticks = iter([10**18, 10**18 + 6_999_999])
    monkeypatch.setattr("aai_execution.monotonic_ns", lambda: next(ticks))
    asyncio.run(AAIExecutionEngine(ledger).execute_plan(plan, agents, graph, budget))
    assert ledger.records[0]["execution_time_ms"] == 6


@pytest.mark.parametrize("fault", ["missing_agent", "missing_step", "duplicate_step", "foreign_step", "inverted"])
def test_execution_rejects_incomplete_assignment_or_inconsistent_graph_before_fences(fault):
    ledger = PartialLedger()
    plan = replace(build(ledger, [requested("a"), requested("b"), requested("c", after=["a"])]),
                   status=PlanStatus.validated)
    graph, budget, agents = AAIOrchestrator(ledger)._build_execution_objects(plan)
    if fault == "missing_agent":
        agents.pop()
    else:
        order = {"missing_step": ["a", "c"], "duplicate_step": ["a", "b", "b", "c"],
                 "foreign_step": ["a", "d", "c"], "inverted": ["c", "a", "b"]}[fault]
        graph = replace(graph, topological_order=order)
    with pytest.raises(ValueError, match="graph or budget"):
        asyncio.run(AAIExecutionEngine(ledger).execute_plan(plan, agents, graph, budget))
    assert not ledger.reservations and not ledger.events and not ledger.drafts


@pytest.mark.parametrize("deps", [{}, {"a": [], "b": ["a", "a"]}])
def test_plan_validation_rejects_invalid_edges_before_remote_checks(deps):
    from aai_pipeline import PlanValidator
    plan = SimpleNamespace(steps=[dict(id=k, depends_on=v) for k, v in deps.items()], dependencies=deps)
    result = asyncio.run(PlanValidator(None).validate(plan))
    assert not result["valid"] and result["errors"] == ["Invalid dependency references"]
