"""Exercise the trusted worker's objective and planning RPC boundaries offline."""
import asyncio
import json
from types import SimpleNamespace
from uuid import uuid4

import httpx
import pytest

from aai_pipeline import AAIOrchestrator, PlanPersistence, PlanReceiptError, PlanStatus, StructuredPlan
from aai_worker import AAIRPC, read_worker_objective
from autonomous_executor_integrations import ExecutorIntegrations
from durable_worker import JobFailure


def read(changes):
    workspace, actor, objective = uuid4(), uuid4(), uuid4()

    worker = uuid4()
    job = SimpleNamespace(id=uuid4(), workspace_id=workspace, actor_id=actor, resource_id=objective, fence=1)

    def respond(request):
        assert request.url.path == "/rest/v1/rpc/read_claimed_aai_objective"
        assert json.loads(request.content) == dict(p_id=str(job.id), p_worker=str(worker), p_fence=1)
        if changes is None:
            return httpx.Response(200, content=b"null")
        row = dict(workspace_id=str(workspace), actor_id=str(actor), id=str(objective),
                   job_id=str(job.id), worker_id=str(worker), fence=job.fence, objective_version=3,
                   version=3, admitted_tools=["text_stats"], intake={"instructions": "Count these words"}, cancelled_at=None)
        row.update(changes)
        return httpx.Response(200, json=row)

    async def run():
        async with httpx.AsyncClient(base_url="https://example.test", transport=httpx.MockTransport(respond)) as client:
            return await read_worker_objective(AAIRPC(client, worker), job)
    return asyncio.run(run())


def test_scoped_retained_objective():
    assert read({}).version == 3
    assert read(None) is None


@pytest.mark.parametrize("changed", [
    {"job_id": str(uuid4())}, {"worker_id": str(uuid4())}, {"fence": True}, {"fence": 2},
    {"objective_version": 1}, {"objective_version": None}, {"objective_version": 3.0},
    {"actor_id": None}, {"workspace_id": str(uuid4())}, {"id": str(uuid4())},
    {"version": True}, {"version": None}, {"cancelled_at": "2026-12-21T00:00:00Z"},
    {"admitted_tools": None}, {"admitted_tools": ["text_stats", "text_stats"]},
    {"admitted_tools": ["render_media"]}, {"admitted_tools": [True]}, {"admitted_tools": "sha256"},
    {"intake": None}, {"intake": {"instructions": "    "}},
])
def test_invalid_scope_or_cancelled_objective_cannot_be_planned(changed):
    with pytest.raises(JobFailure) as failure:
        read(changed)
    assert not failure.value.retryable


@pytest.mark.parametrize("fault", [None, "structured_plan", "plan_revision", "dependency_graph",
                                   "root_budget", "agent_identity"])
def test_required_planning_receipts(fault):
    workspace, actor = uuid4(), uuid4()
    step = dict(id="first", capability="text_stats", depends_on=[], estimated_tokens=1)
    plan = StructuredPlan(str(uuid4()), str(uuid4()), str(workspace), str(actor),
                          [step], {"first": []}, 1, 0, status=PlanStatus.validated)
    revision = str(uuid4())
    receipts = {
        "structured_plan": dict(plan_id=str(uuid4()), plan_id_str=plan.plan_id,
                                workspace_id=str(workspace), actor_id=str(actor),
                                objective_id=plan.objective_id, status="validated"),
        "plan_revision": dict(revision_id=revision, revision_number=1),
        "dependency_graph": dict(graph_id=str(uuid4()), node_count=0),
        "root_budget": dict(budget_id=str(uuid4()), total_tokens=1, total_vram_mb=0),
        "agent_identity": dict(identity_id=str(uuid4()), role="text_stats",
                               agent_id=f"agent_{plan.plan_id[:8]}_0"),
    }
    calls = []

    def respond(request):
        name = request.url.path.split("/record_")[-1]
        calls.append(name)
        assert json.loads(request.content)["p_plan_id"] == plan.plan_id
        data = {"state": "recorded", "plan_id": plan.plan_id, **receipts[name]}
        if name == fault:
            data["plan_id_str" if name == "structured_plan" else "plan_id"] = str(uuid4())
        return httpx.Response(200, json=data)

    async def run():
        async with httpx.AsyncClient(base_url="https://example.test", transport=httpx.MockTransport(respond)) as client:
            scope = ExecutorIntegrations(client, {}, workspace, actor)
            store = PlanPersistence(scope, required=True)
            graph, budget, agents = AAIOrchestrator(scope)._build_execution_objects(plan)
            assert await store.save_plan(plan) == revision
            await store.save_dependency_graph(graph)
            await store.save_root_budget(budget)
            await store.save_agent_identities(plan, agents)
    if fault:
        with pytest.raises(PlanReceiptError):
            asyncio.run(run())
        assert calls[-1] == fault
    else:
        asyncio.run(run())
        assert calls == list(receipts)


@pytest.mark.parametrize("fault", [None, "job_id", "worker_id", "job_fence", "resource_id",
                                   "execution_id", "fence_id", "state", "busy", "lost"])
def test_capability_fence_binds_attempt_and_token(fault):
    worker, job = uuid4(), SimpleNamespace(id=uuid4(), fence=1)
    plan, token, resource = str(uuid4()), str(uuid4()), "capability:text_stats"

    def respond(request):
        assert request.url.path == "/rest/v1/rpc/manage_aai_capability_fence"
        payload = json.loads(request.content)
        assert payload == dict(p_id=str(job.id), p_worker=str(worker), p_fence=1,
                               p_plan=plan, p_resource=resource, p_token=token, p_acquire=True)
        row = dict(job_id=str(job.id), worker_id=str(worker), job_fence=1,
                   resource_id=resource, execution_id=plan, fence_id=token, state="acquired")
        if fault == "lost":
            return httpx.Response(503)
        if fault == "busy":
            row.update(state="busy", fence_id=None)
        elif fault:
            row[fault] = True if fault == "job_fence" else "foreign"
        return httpx.Response(200, json=row)

    async def run():
        async with httpx.AsyncClient(base_url="https://example.test", transport=httpx.MockTransport(respond)) as client:
            return await AAIRPC(client, worker).capability_fence(job, plan, resource, token, True)

    if fault in (None, "busy"):
        assert asyncio.run(run()) is (fault is None)
    else:
        with pytest.raises(JobFailure, match="AAI_FENCE_UNCONFIRMED"):
            asyncio.run(run())


@pytest.mark.parametrize("changed", [None, {"valid": 1}, {"state": "failed"},
                                     {"validation_id": "bad"}, {"plan_id": str(uuid4())}])
def test_worker_validation_receipt_required(changed):
    plan = SimpleNamespace(plan_id=str(uuid4()))

    async def record(**params):
        return dict(state="recorded", valid=True, validation_id=str(uuid4()),
                    plan_id=params["plan_id"]) | (changed or {})

    planner = AAIOrchestrator(SimpleNamespace(record_plan_validation=record), require_persistence=True)
    call = planner._record_plan_validation(plan, {"valid": True})
    if changed:
        with pytest.raises(PlanReceiptError):
            asyncio.run(call)
    else:
        asyncio.run(call)


@pytest.mark.parametrize("fault", ["actor", "workspace", "execution_scope", "no_outputs"])
def test_worker_does_not_infer_tool_authority_or_cross_scope(fault):
    scope = SimpleNamespace(workspace=uuid4(), actor=uuid4())
    objective = SimpleNamespace(workspace_id=str(scope.workspace), actor_id=str(scope.actor),
                                intake={"instructions": "search and process data"})
    if fault == "actor":
        objective.actor_id = str(uuid4())
    if fault == "workspace":
        objective.workspace_id = str(uuid4())
    args = (str(scope.workspace), str(scope.actor))
    if fault == "execution_scope":
        scope.workspace = uuid4()
    worker = AAIOrchestrator(scope, require_persistence=True)
    if fault == "no_outputs":
        result = asyncio.run(worker.prepare_execution(objective, *args))
        assert result == {"status": "limited", "reason": "tool_review_required"}
    else:
        with pytest.raises(PlanReceiptError, match="AAI_OBJECTIVE_SCOPE_MISMATCH"):
            asyncio.run(worker.prepare_execution(objective, *args))


@pytest.mark.parametrize(("parents", "complexity"), [
    ([[]], "simple"), ([[], []], "moderate"), ([[], ["a"]], "moderate"),
    ([[], ["a"], ["a"]], "complex"), ([[], [], ["a", "b"]], "complex"),
])
def test_explicit_tool_preview_uses_structure_without_privileged_persistence(parents, complexity):
    async def denied(**fields):
        raise PermissionError()

    scope = SimpleNamespace(record_intent_assessment=denied)
    objective = SimpleNamespace(id=str(uuid4()), workspace_id=str(uuid4()), actor_id=str(uuid4()),
                                objective_text="analyze implement debug design")
    outputs = [dict(id=key, after=after, required=True, operation=dict(action="tool", tool="text_stats"))
               for key, after in zip("abc", parents)]
    context, intent = asyncio.run(AAIOrchestrator(scope)._assess_intent(objective, outputs))
    assert not context and intent.complexity.value == complexity
    assert intent.required_capabilities == ["text_stats"] and intent.estimated_steps == len(outputs)
    assert intent.estimated_tokens == intent.estimated_vram_mb == 0


def test_optional_unbound_output_does_not_add_inferred_required_tools():
    async def record(**params):
        assert params["required_capabilities"] == ["sha256"]
        return dict(state="recorded", assessment_id=str(uuid4()), workspace_id=objective.workspace_id,
                    actor_id=objective.actor_id, objective_id=objective.id,
                    estimated_steps=2, complexity="moderate")

    scope = SimpleNamespace(record_intent_assessment=record)
    objective = SimpleNamespace(id=str(uuid4()), workspace_id=str(uuid4()), actor_id=str(uuid4()),
                                objective_text="research code, write report and generate video")
    outputs = [dict(id="a", after=[], required=True, operation=dict(action="tool", tool="sha256")),
               dict(id="b", after=[], required=False)]
    worker = AAIOrchestrator(scope, require_persistence=True)
    _, intent = asyncio.run(worker._assess_intent(objective, outputs))
    assert intent.required_capabilities == ["sha256"] and intent.estimated_tokens == 0


@pytest.mark.parametrize("change", [
    {}, {"node_count": 1}, {"edge_count": True}, {"workspace_id": str(uuid4())},
    {"actor_id": str(uuid4())}, {"edge_count": None}, {"graph_id": None},
    {"legacy": True}, {"legacy": True, "node_count": 2},
])
def test_graph_receipts_verify_scoped_counts_and_legacy_shape(change):
    from aai_pipeline import DependencyGraph
    graph = DependencyGraph(str(uuid4()), {"a": {}, "b": {}}, [("a", "b")], ["a", "b"])
    workspace, actor = uuid4(), uuid4()
    legacy = change.get("legacy", False)

    async def record(**fields):
        receipt = dict(graph_id=str(uuid4()), plan_id=fields["plan_id"], state="recorded", node_count=1)
        if not legacy:
            receipt.update(workspace_id=str(workspace), actor_id=str(actor), node_count=2, edge_count=1)
        for key, value in change.items():
            if value is None:
                del receipt[key]
            elif key != "legacy":
                receipt[key] = value
        return receipt

    scope = SimpleNamespace(workspace=workspace, actor=actor, record_dependency_graph=record)
    save = PlanPersistence(scope, required=True).save_dependency_graph(graph)
    if change.keys() - {"legacy"}:
        with pytest.raises(PlanReceiptError):
            asyncio.run(save)
    else:
        assert asyncio.run(save) == graph.plan_id


@pytest.mark.parametrize("kind,field", [
    (kind, field)
    for kind, fields in (
        ("budget", ["budget_key", "allocated_tokens", "allocated_vram_mb",
                    "shared_reserve_tokens", "shared_reserve_vram_mb"]),
        ("agent", ["assigned_steps", "capabilities", "budget_tokens", "budget_vram_mb"]),
    )
    for field in [None, "workspace_id", "actor_id", "partial", *fields]
])
def test_scoped_worker_allocations(kind, field):
    workspace, actor = uuid4(), uuid4()
    step = dict(id="first", capability="text_stats", depends_on=[], estimated_tokens=1)
    plan = StructuredPlan(str(uuid4()), str(uuid4()), str(workspace), str(actor),
                          [step], {"first": []}, 2, 3, status=PlanStatus.validated)

    def respond(request):
        payload = json.loads(request.content)
        row = {k[2:]: v for k, v in payload.items() if k not in {"p_id", "p_workspace", "p_actor"}}
        row.update(state="recorded", workspace_id=payload["p_workspace"], actor_id=payload["p_actor"])
        if kind == "budget":
            row.update(budget_key=row["budget_id"], budget_id=str(uuid4()))
        else:
            row["identity_id"] = str(uuid4())
        if field == "partial":
            del row["actor_id"]
        elif field:
            row[field] = {int: True, list: ["other"], str: str(uuid4())}[type(row[field])]
        return httpx.Response(200, json=row)

    async def run():
        async with httpx.AsyncClient(base_url="https://example.test", transport=httpx.MockTransport(respond)) as client:
            scope = ExecutorIntegrations(client, {}, workspace, actor)
            store = PlanPersistence(scope, required=True)
            _, budget, agents = AAIOrchestrator(scope)._build_execution_objects(plan)
            if kind == "budget":
                assert await store.save_root_budget(budget) == budget.budget_id
            else:
                assert await store.save_agent_identities(plan, agents) == [agents[0].agent_id]

    if field:
        with pytest.raises(PlanReceiptError):
            asyncio.run(run())
    else:
        asyncio.run(run())
