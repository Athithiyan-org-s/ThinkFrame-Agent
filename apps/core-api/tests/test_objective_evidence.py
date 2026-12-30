"""Caller-authorized planning paths using the existing PostgREST contracts."""
import asyncio
from hashlib import sha256
import json
from uuid import uuid4

from fastapi import HTTPException
from fastapi.testclient import TestClient
import httpx
import pytest

from main import create_app
from objective_planning import specialist_capacity, workload_for
from offline_api import rpc

WORKSPACE, ACTOR, ROOT, ANCHOR, TURN, THREAD, DOC, RECEIPT = [str(uuid4()) for _ in range(8)]
SCOPE = dict(workspace_id=WORKSPACE, actor_id=ACTOR, id=ROOT, version=2)
REQUEST = dict(workspace_id=WORKSPACE, id=ROOT)
PATH = "/v1/intelligence/objectives"
CONTENT = "Private source text"
DIGEST = sha256(CONTENT.encode()).hexdigest()
TURN_REF = dict(kind="conversation_turn", id=TURN, version=ANCHOR + "/" + THREAD, digest=DIGEST)
HIT = dict(document_id=DOC, revision="b"*64, ordinal=0, start_character=0, content=CONTENT)


@pytest.fixture
def service(monkeypatch):
    monkeypatch.setenv("SUPABASE_URL", "http://127.0.0.1:54321")
    monkeypatch.setenv("SUPABASE_PUBLIC_KEY", "sb_publishable_fixture")
    intake = dict(instructions="Summarize sources", surface="chat", conversation_anchor=ANCHOR, ceilings={})
    choice = dict(reference=dict(TURN_REF), created_at="2026-01-01T00:00:00Z")
    proof = dict(SCOPE, receipts=[RECEIPT])
    calls = []

    def respond(request):
        assert request.headers["authorization"] == "Bearer fixture"
        name = request.url.path.split("/")[-1]
        if name == "user":
            return httpx.Response(200, json={"id": ACTOR})
        if name == "workspace_members":
            return httpx.Response(200, json=[dict(workspace_id=WORKSPACE, user_id=ACTOR, status="active", role="member")])
        params = json.loads(request.content)
        assert params["p_workspace"] == WORKSPACE
        calls.append((name, params))
        if name == "objective_intake":
            assert params["p_id"] == ROOT
            row = dict(SCOPE, intake=intake, state="ready_for_planning", cancelled_at=None, execution_authorized=False)
            row.update(proof.get("live_intake", {}))
            if params["p_operation"] == "revise":
                assert params["p_version"] == 2
                row.update(intake=params["p_data"], version=3)
        elif name == "objective_plan_review":
            assert params["p_operation"] == "read"
            row = dict(SCOPE, execution_authorized=False, proposals=[proof["proposal"]])
        elif name == "objective_apply_compaction":
            assert params["p_id"] == ROOT and params["p_version"] == 2 and params["p_digest"] == DIGEST
            row = dict(SCOPE, execution_authorized=False, state="ready_for_planning",
                       compaction_request=params["p_request"], compaction_proposal=params["p_proposal"],
                       intake=dict(intake, sources=params["p_sources"] or proof["saved"]))
            row.update(version=3, **proof.get("override", {}))
        elif name == "objective_source_options":
            row = dict(actor_id=ACTOR, workspace_id=WORKSPACE, sources=[])
        elif name == "objective_candidate_review":
            return httpx.Response(404)
        elif name == "objective_turn_choices":
            assert params["p_id"] == ROOT and params["p_version"] == 2
            row = dict(SCOPE, choices=[choice])
        elif name == "check_workspace_execution_entitlement":
            row = dict(workspace_id=WORKSPACE, actor_id=ACTOR, feature="knowledge", allowed=True,
                       durable_required=False, execution_granted=False, state="unmanaged")
        elif name == "search_knowledge_documents":
            assert params["p_query"] == "source"
            row = [HIT]
        elif name == "read_knowledge_references":
            row = dict(schema="thinkframe.knowledge-references.v1", actor_id=ACTOR, workspace_id=WORKSPACE,
                       private_only=False, memories=[], documents=[dict(
                           HIT, workspace_id=WORKSPACE, author_id=ACTOR, visibility="private", title="Private",
                           content_digest=DIGEST, end_character=len(CONTENT), created_at="2026-01-01T00:00:00Z",
                           expires_at="2099-01-01T00:00:00Z")])
        else:
            assert name == "retain_objective_citations" and params["p_version"] == 2
            assert params["p_embedding"] is None and params["p_sources"][0]["digest"] == DIGEST
            assert CONTENT not in request.content.decode()
            row = proof
        return httpx.Response(200, json=row)

    with TestClient(create_app(httpx.MockTransport(respond)), headers={"Authorization": "Bearer fixture"}) as api:
        yield api, intake, choice, proof, calls


def test_only_current_thread_choices(service):
    api, _, choice, *_ = service
    response = api.post(PATH, json=dict(REQUEST, operation="read"))
    assert response.status_code == 200 and response.json()["execution_authorized"] is False
    assert json.loads(response.json()["reference_choices"][0]["reference"]) == TURN_REF
    choice["reference"]["version"] = ROOT + "/" + THREAD
    assert not api.post(PATH, json=dict(REQUEST, operation="read")).json().get("reference_choices")


def search(api):
    return api.post(PATH, json=dict(REQUEST, operation="source_options",
                                    discovery=dict(method="text", query="source", confirmed=True, version=2)))


def test_text_search_retains_exact_reference_without_exporting_content(service):
    api, _, _, _, calls = service
    result = search(api)
    assert result.status_code == 200 and CONTENT not in result.text
    ref = result.json()["sources"][0]
    assert ref["retrieval"]["receipt_id"] == RECEIPT and ref["digest"] == DIGEST
    assert result.json()["execution_authorized"] is False
    assert [name for name, _ in calls].count("retain_objective_citations") == 1


@pytest.mark.parametrize("change", [{"id": DOC}, {"actor_id": TURN}, {"version": 2.0},
                                    {"receipts": ["0"*32]}, {"receipts": []}, {"receipts": [True]}])
def test_invalid_citation_receipts(service, change):
    api, _, _, proof, _ = service
    proof.update(change)
    assert search(api).status_code == 409


def test_scoped_capacity_and_group_input_do_not_open_arbitrary_rpcs():
    entry = dict(alias="worker", revision="v2", state="available", free_slots=1, fresh=True, hold=False,
                 observed_at="2026-01-01T00:00:00Z", active_leases=0, own_pending=0, own_running=0, private=CONTENT)
    snapshot = dict(workspace_id=WORKSPACE, actor_id=ACTOR, items=[entry])
    def respond(request):
        if request.url.path.endswith("/objective_group_input"):
            return httpx.Response(200, json={})
        assert request.url.path.endswith("/objective_specialist_capacity")
        return httpx.Response(200, json=snapshot)

    async def check():
        async with httpx.AsyncClient(base_url="https://example.test", transport=httpx.MockTransport(respond)) as client:
            async def load():
                return await specialist_capacity(client, {}, WORKSPACE, ACTOR)
            result = workload_for({"deployment": dict(alias="worker", revision="v2")}, await load())
            assert result["free_slots"] == 1 and "private" not in result
            for key, bad in (("fresh", False), ("hold", True), ("free_slots", True), ("free_slots", 0)):
                old, entry[key] = entry[key], bad
                assert not await load()
                entry[key] = old
            snapshot.update(actor_id=TURN)
            assert not await load()
            params = dict(p_root=ROOT, p_workspace=WORKSPACE, p_graph_digest=DIGEST, p_node="work_1")
            assert await rpc(client, {}, "objective_group_input", params, dict) == {}
            with pytest.raises(HTTPException):
                await rpc(client, {}, "arbitrary_function", {}, dict)
    asyncio.run(check())


def contract():
    return dict(instructions="Summarize the findings", surface="agent_studio",
                deliverables=[dict(id=key, outcome="Summarize " + key, completion="Cite the source",
                                   required=key != "extra") for key in ("overview", "first", "extra", "second")],
                sources=[dict(kind="document", id=DOC, ordinal=0, version=HIT["revision"], digest=DIGEST),
                         dict(kind="memory", id=TURN, version="2026-01-01T00:00:00Z", digest=DIGEST)])


def test_group_assignment_preserves_exact_evidence_and_does_not_launch(service):
    from objective_intake import Intake
    from objective_planning import plan_tasks, reviewed_operations
    api, intake, _, _, calls = service
    intake.pop("conversation_anchor")
    intake.update(contract())
    result = api.post(PATH, json=dict(REQUEST, operation="read")).json()
    review = result["evidence_review"]
    assert [t["id"] for t in review["targets"]] == ["work_1", "work_3"]
    assert [s["selected"] for s in review["sources"]] == ["", ""]
    assert plan_tasks(Intake.model_validate(intake), ROOT, can_delegate=True)["strategy"] == "direct"
    calls.clear()
    response = api.post(PATH, json=dict(REQUEST, operation="revise", intake=result["intake"], version=2,
                                        request_id=str(uuid4()), source_assignments=["work_3", "work_1"]))
    assert response.status_code == 200
    assert [name for name, _ in calls] == ["objective_intake"]
    updated = response.json()
    assert updated["execution_authorized"] is False
    assert updated["intake"]["sources"] == [dict(intake["sources"][0], assigned_to="work_3"),
                                              dict(intake["sources"][1], assigned_to="work_1")]
    scoped = Intake.model_validate(updated["intake"])
    plan = plan_tasks(scoped, ROOT, can_delegate=True)
    assert plan["strategy"] == "parallel"
    graph = reviewed_operations(plan, scoped, 256, False, False, set())
    assert [n["id"] for n in graph["tasks"]] == ["work_1", "work_2", "work_3", "finish"]
    assert [t["inputs"]["exact_sources"] for t in plan["tasks"]] == [[], [TURN], [], [DOC], []]
    assert plan_tasks(scoped, ROOT, can_delegate=False)["tasks"][0]["inputs"]["exact_sources"] == []


@pytest.mark.parametrize("targets", [["work_2", "work_3"], ["work_0", "work_1"], ["work_1"], ["finish", "work_3"]])
def test_unknown_optional_or_incomplete_group_is_rejected_before_write(service, targets):
    api, *_, calls = service
    response = api.post(PATH, json=dict(REQUEST, operation="revise", intake=contract(), version=2,
                                        request_id=str(uuid4()), source_assignments=targets))
    assert response.status_code == 400 and not calls


@pytest.mark.parametrize("change", [dict(instructions="Answer directly"), dict(ceilings={"local_output_tokens": 32}),
                                    dict(interpretation_only=True), dict(sources=[TURN_REF], conversation_anchor=ANCHOR)])
def test_no_group_review_for_incompatible_contracts(change):
    from objective_intake import Intake
    from objective_planning import evidence_targets
    assert not evidence_targets(Intake.model_validate({**contract(), **change}), ROOT)


def test_compatibility_assignments_escape_labels_and_keep_source_order():
    from web_ai import evidence_fields
    html = evidence_fields(dict(targets=[dict(id="work_1", label="<unsafe>")],
                                sources=[dict(label="A & B", selected="work_1"), dict(label="B", selected="")]))
    assert "<unsafe>" not in html and "&lt;unsafe&gt;" in html and "A &amp; B" in html
    assert html.index("target_0") < html.index("target_1")
    assert html.count('value="work_1" selected') == 1


@pytest.mark.parametrize("change", [dict(version=15), dict(intake_history=[{}]*6), dict(intake_history=True),
                                    dict(execution={"id": ROOT}), dict(state="cancelled")])
def test_review_respects_revision_limits(change):
    from objective_intake import project
    row = dict(SCOPE, intake=contract(), state="ready_for_planning")
    row.update(change)
    assert "evidence_review" not in project(row, actor=ACTOR, workspace=WORKSPACE, objective_id=ROOT)


def test_unchanged_assignments_do_not_consume_a_revision(service):
    api, *_, calls = service
    intake = contract()
    for source in intake["sources"]:
        source["assigned_to"] = "work_1"
    response = api.post(PATH, json=dict(REQUEST, operation="revise", intake=intake, version=2,
                                        request_id=str(uuid4()), source_assignments=["work_1", "work_1"]))
    assert response.status_code == 400 and not calls


@pytest.mark.parametrize(("conditional", "medium"), [(False, None), (True, None), (True, "video"), (False, "audio"), (False, "image")])
def test_scoped_proposal_measures_only_coordinator_and_checks_capacity(monkeypatch, conditional, medium):
    from datetime import datetime
    from types import SimpleNamespace
    from uuid import UUID
    import hybrid_routes
    import knowledge_lifecycle
    import neural_media
    import objective_planning as planning
    from objective_intake import Intake

    data = contract()
    if conditional:
        data["deliverables"][2].update(after=["first"], when=dict(node="first", field="text", op="contains", value="detail"))
        data["deliverables"][3].update(after=["first"])
    catalog = []
    allow_media = True
    if medium:
        data["deliverables"][1]["outcome"] = f"Summarize the retained {medium} observations"
        ref = dict(kind=medium + "_extraction", id=ANCHOR, version="c"*64, digest=DIGEST)
        catalog.append(ref)
        data["sources"].append(dict(ref, assigned_to="work_1"))
    for source, node in zip(data["sources"][:2], ["work_1", "work_3"], strict=True):
        source["assigned_to"] = node
    worker = dict(alias="worker", revision="v2", state="available", free_slots=1, fresh=True, hold=False,
                  observed_at="2026-01-01T00:00:00Z", active_leases=0, own_pending=0, own_running=0)
    scope = dict(workspace_id=WORKSPACE, actor_id=ACTOR)
    measured = []
    content = CONTENT
    expansion = ""
    extra_preview = {}
    allow_knowledge = True
    launch = {}

    def respond(request):
        params = json.loads(request.content)
        assert params["p_workspace"] == WORKSPACE
        name = request.url.path.split("/")[-1]
        if name == "objective_source_options":
            return httpx.Response(200, json=dict(scope, sources=catalog))
        if name == "read_objective_launch":
            return httpx.Response(200, json=launch)
        if name == "preview_objective_knowledge":
            assert params["p_id"] == ROOT and params["p_version"] == 2
            prompt = params["p_prompt"] + expansion
            return httpx.Response(200, json=dict(SCOPE, input=prompt, digest=sha256(prompt.encode()).hexdigest(), **extra_preview))
        if name == "intelligence_inventory":
            assert params["p_hosted"] is False
            return httpx.Response(200, json=scope)
        assert name == "objective_specialist_capacity"
        return httpx.Response(200, json=dict(scope, items=[worker]))

    async def capacity(*args):
        policy = dict(features=dict(agents=True, knowledge=allow_knowledge, media=allow_media, tools=True, workflows=True),
                      state="unmanaged", revision=None)
        return dict(execution_policy=policy, denied=["neural_media"], listeners=[])

    async def references(*args, **kwargs):
        ref = SimpleNamespace(content=content, content_digest=sha256(content.encode()).hexdigest(),
                              created_at=datetime.fromisoformat(contract()["sources"][1]["version"]))
        return SimpleNamespace(documents=[ref], memories=[ref])

    async def candidates(body, actor, prompt, inventory, local):
        assert CONTENT not in prompt
        measured.append(prompt)
        return [dict(model="worker", deployment=dict(alias="worker", revision="v2", device="cpu"),
                     state="eligible", decision=DIGEST, context=4096,
                     context_input_bound=90, reason="measured", slots=1)]

    async def registry(*args):
        return {}

    monkeypatch.setattr(neural_media, "capacity_view", capacity)
    monkeypatch.setattr(knowledge_lifecycle, "exact_references", references)
    monkeypatch.setattr(planning, "enabled", lambda: True)
    monkeypatch.setattr(planning, "supporting_capabilities", registry)
    monkeypatch.setattr(hybrid_routes, "media_capabilities", lambda *args: [])
    monkeypatch.setattr(hybrid_routes, "local_candidates", candidates)

    async def check():
        nonlocal content, expansion, allow_knowledge, allow_media
        async with httpx.AsyncClient(base_url="https://example.test", transport=httpx.MockTransport(respond)) as client:
            async def propose():
                return await planning.propose_intake(client, {}, UUID(ACTOR), UUID(WORKSPACE), UUID(ROOT),
                                                     2, Intake.model_validate(data), [])
            plan = await propose()
            assert plan["blockers"] == []
            assert plan["routes"][0]["state"] == "eligible"
            assert plan["execution_authorized"] is False and not plan["hosted_routes"]
            assert CONTENT not in json.dumps(plan, default=str)
            assert plan["context_digest"] == sha256(measured[0].encode()).hexdigest()
            from copy import deepcopy
            if conditional:
                assert plan["route_graph"]["tasks"][1]["when"]["node"] == "work_1"
                assert plan["route_graph"]["tasks"][-1]["after"] == ["work_2", "work_3"]
                for key in ("when", "after"):
                    changed = deepcopy(plan)
                    changed["route_graph"]["tasks"][1].pop("when")
                    if key == "after":
                        changed["route_graph"]["tasks"][1]["after"] = []
                    with pytest.raises(ValueError, match="condition changed"):
                        planning.operation_contracts(changed)
            for index in (0, 2, -1):
                changed = deepcopy(plan)
                changed["tasks"][index]["inputs"]["exact_sources"] = [DOC]
                with pytest.raises(ValueError, match="assignment changed"):
                    planning.operation_contracts(changed)
            from objective_intake import Launch
            command = Launch.model_validate(dict(REQUEST, operation="launch_preview", proposal_id=RECEIPT,
                                                 digest=DIGEST, seconds=30))
            launch.update(SCOPE, proposal_id=RECEIPT, digest=DIGEST, admitted=False,
                          intake=data, answers=[], intake_version=2, plan=deepcopy(plan),
                          expires_at="2099-01-01T00:00:00Z")

            async def preview():
                return await planning.finalize_direct_route(client, {}, UUID(ACTOR), command, Intake)

            result = await preview()
            assert result["routes"][0]["processor"] == "cpu" and result["execution_authorized"] is False
            assert CONTENT not in result["prompt"] and result["job"] is None
            if not medium:
                # Earlier plans still load, but a live oversized assignment
                # must prevent a coordinator launch even with no stored sizes.
                groups = {"work_1": {"positions": [1], "bytes": 1980},
                          "work_3": {"positions": [2], "bytes": 600}}
                extra_preview["assigned_groups"] = groups
                with pytest.raises(HTTPException, match="specialist evidence sizes"):
                    await preview()
                groups["work_1"]["bytes"] = 620
                launch["plan"]["specialist_minimum_bytes"] = planning.specialist_input_sizes(
                    groups, Intake.model_validate(data).sources, plan["route_graph"])
                groups["work_1"]["bytes"] += 1
                with pytest.raises(HTTPException, match="specialist evidence sizes"):
                    await preview()
                extra_preview.clear()
                with pytest.raises(HTTPException, match="current source assignments"):
                    await preview()
                launch["plan"].pop("specialist_minimum_bytes")
            for key, bad in (("assigned_to", "work_3"), ("ordinal", 1), ("version", "0" * 64)):
                row = launch["plan"]["sources"][0]
                old, row[key] = row[key], bad
                with pytest.raises(HTTPException, match="assignments changed"):
                    await preview()
                row[key] = old
            if medium:
                assert plan["tasks"][1]["inputs"]["exact_sources"] == [DOC, ANCHOR]
                assert ANCHOR not in measured[0] and ANCHOR not in result["prompt"]
                assert plan["sources"][-1]["assigned_to"] == "work_1"
                catalog.clear()
                with pytest.raises(HTTPException, match="current retained extraction"):
                    await preview()
                assert "exact_source_review_required" in (await propose())["blockers"]
                catalog.append(ref)
                allow_media = False
                with pytest.raises(HTTPException, match="retained media"):
                    await preview()
                assert "workspace_restricts_media" in (await propose())["blockers"]
                allow_media = True
                data["sources"][-1]["assigned_to"] = "work_3"
                assert "review_retained_media_assignments" in (await propose())["blockers"]
                data["sources"][-1]["assigned_to"] = "work_1"
                data["deliverables"][1]["outcome"] = f"Generate a new {medium}"
                assert "review_retained_media_assignments" in (await propose())["blockers"]
                return
            expansion = "\n\n" + CONTENT
            with pytest.raises(HTTPException, match="isolated evidence"):
                await preview()
            assert "exact_source_review_required" in (await propose())["blockers"]
            expansion = ""
            allow_knowledge = False
            assert "workspace_restricts_knowledge" in (await propose())["blockers"]
            with pytest.raises(HTTPException, match="no longer allows"):
                await planning.require_current_proposal(client, {}, WORKSPACE, ACTOR, plan, await capacity())
            allow_knowledge = True
            assert len(measured) == 2
            worker.update(fresh=False)
            stale = await propose()
            assert "no_eligible_local_route" in stale["blockers"]
            assert stale["routes"][0]["state"] == "blocked"
            data.update(instructions="Answer directly")
            assert "required_local_evidence_graph_missing" in (await propose())["blockers"]
            assert len(measured) == 3

            # A new ungrouped proposal may suggest a split, but only when every
            # reference fits and there is a real required output for each group.
            from objective_intake import review_notes
            data.update(contract())
            content = "é" * 200
            for source in data["sources"]:
                source.update(digest=sha256(content.encode()).hexdigest())
            split = await propose()
            groups = split["compaction"]["groups"]
            assert [(g["assigned_to"], g["positions"]) for g in groups] == [("work_1", [1]), ("work_3", [2])]
            assert any("second (work_3)" in note for note in review_notes(split))
            assert split["compaction"]["requires_revision"] and not split["execution_authorized"]
            stage = planning.retained_compaction(WORKSPACE, ROOT, 2, split)
            assert stage["groups"] == groups and stage["peak_group_bytes"] == 602
            with pytest.raises(ValueError):
                planning.retained_compaction(WORKSPACE, ROOT, 3, split)
            data["deliverables"][3]["required"] = False
            assert not (await propose()).get("compaction", {}).get("groups")

            data.update(contract())
            content = "é" * 350
            for source, target in zip(data["sources"], ("work_1", "work_3"), strict=True):
                source.update(assigned_to=target, digest=sha256(content.encode()).hexdigest())
            extra_preview["assigned_groups"] = {"work_1": {"positions": [1], "bytes": 1920},
                                                 "work_3": {"positions": [2], "bytes": 700}}
            monkeypatch.setattr(planning, "enabled", lambda: False)
            blocked = await propose()
            assert "specialist_evidence_exceeds_route_limit" in blocked["blockers"]
            assert "required_local_evidence_graph_missing" not in blocked["blockers"]
            assert blocked["routes"] == [] and not blocked["execution_authorized"]
            assert blocked["specialist_minimum_bytes"]["work_1"] > 2000
            assert blocked["specialist_minimum_bytes"]["work_3"] < 2000
            assert not blocked["tasks"][0]["inputs"]["exact_sources"]
            assert "suggestion" in blocked["sources"][0] and "suggestion" not in blocked["sources"][1]
            review = planning.retained_compaction(WORKSPACE, ROOT, 2, blocked)
            assert [item["position"] for item in review["ranges"]] == [1]
            blocked["sources"][1]["suggestion"] = blocked["sources"][0]["suggestion"]
            with pytest.raises(ValueError, match="fitting group"):
                planning.retained_compaction(WORKSPACE, ROOT, 2, blocked)
            assert any("work_1" in note and "smaller group" in note for note in review_notes(blocked))
            extra_preview.clear()
            data.update(contract())
            # Worker availability alone must not cause omissions. The
            # private database can still measure the full text for review.
            data.update(instructions="Review the source", deliverables=[])
            data["sources"] = data["sources"][:1]
            content = "é" * 550
            data["sources"][0]["digest"] = sha256(content.encode()).hexdigest()
            expansion = "z" * 1200
            available = await propose()
            assert "local_text_unavailable" in available["blockers"]
            assert "compaction" not in available
            assert available["context_measurement"]["input_bytes"] == 1200 + len(data["instructions"])
            assert any("References and formatting add 1200 bytes" in note for note in review_notes(available))
            expansion = "z" * 2000
            oversized = await propose()
            assert "context_payload_exceeds_route_limit" in oversized["blockers"]
            assert oversized["compaction"]["method"] == "utf8_prefix_review_v1"
            assert not oversized["execution_authorized"]
            assert expansion not in json.dumps(oversized, default=str)
    asyncio.run(check())


def test_compaction_counts_original_positions_not_groups():
    from objective_planning import multi_stage_compaction
    observations = [dict(id=DOC, kind="document", encoded_bytes=n) for n in (50, 50, 70, 30, 500)]
    stages = asyncio.run(multi_stage_compaction(observations, max_stage_bytes=500))
    assert [s["groups"][0]["positions"] for s in stages] == [[1, 2], [3, 4]]
    assert [s["stage_bytes"] for s in stages] == [500, 500]
    assert [[row["position"] for row in s["omitted"]] for s in stages] == [[3, 4, 5], [5]]
    assert all(s["requires_revision"] for s in stages)


@pytest.mark.parametrize("strategy,expected", [("size", [3, 1]), ("intent", [4, 3]), ("dependency", [4, 1])])
def test_weighted_groups_keep_identity_and_report_unmeasured_and_oversized(strategy, expected):
    from objective_planning import weighted_multi_stage_compaction
    observations = [dict(id=DOC, kind="document", encoded_bytes=n, intent=i, after=["a"] * deps)
                    for n, i, deps in [(10, "c", 2), (5000, "a", 4), (20, "b", 1), (5, "a", 3), (None, "d", 0)]]
    result = asyncio.run(weighted_multi_stage_compaction(observations, 225, 2, strategy))
    assert result["total_stages"] == 2
    assert [s["groups"][0]["positions"][0] for s in result["stages"]] == expected
    assert [row["position"] for row in result["omitted"]] == sorted(set(range(1, 6)) - set(expected))
    assert [row["encoded_bytes"] for row in observations] == [10, 5000, 20, 5, None]


def test_compaction_review_tracks_unicode_omissions_per_visible_revision():
    from copy import deepcopy
    from types import SimpleNamespace
    from objective_intake import scoped_plan
    from objective_planning import compaction_digest

    source = contract()["sources"][0]
    source.update(state="retained_exact_reference", characters=800, encoded_bytes=1602,
                  suggestion=dict(start=0, end=525, digest=sha256(("é" * 525).encode()).hexdigest()))
    record = dict(method="utf8_prefix_review_v1", requires_revision=True,
                  digest=compaction_digest(WORKSPACE, ROOT, 2, [source]))
    plan = dict(sources=[source], compaction=record)
    original = deepcopy(plan)
    stale = deepcopy(plan)
    stale["sources"][0]["suggestion"]["end"] = 500
    rows = [dict(state="superseded", plan=plan, intake_version=2),
            dict(state="awaiting_review", plan=stale, intake_version=2),
            dict(state="expired", plan=None, compaction_review=record)]
    result = scoped_plan(dict(SCOPE, execution_authorized=False, proposals=rows), ACTOR, SimpleNamespace(**REQUEST))
    assert not result["execution_authorized"] and plan == original
    assert rows[0]["compaction_review"]["ranges"] == [dict(position=1, kept=525, omitted=275)]
    assert "omits 275" in rows[0]["review_notes"][0]
    assert "compaction_review" not in rows[1] and "compaction_review" not in rows[2]
    assert "unavailable" in rows[1]["review_notes"][0]
    assert not any("add excerpt" in note for note in rows[1]["review_notes"])


@pytest.mark.parametrize("positions", [[2], [1, 2], [True], []])
def test_rejected_compaction_replay_even_with_recomputed_digest(positions):
    from objective_planning import compaction_digest, retained_compaction
    data = contract()
    sources = data["sources"]
    for item in sources:
        item.update(state="retained_exact_reference", encoded_bytes=400)
    groups = [dict(positions=positions, assigned_to="work_1", estimated_bytes=600),
              dict(positions=[2], assigned_to="work_3", estimated_bytes=600)]
    record = dict(method="complete_local_groups_v1", requires_revision=True, groups=groups, omitted=[],
                  digest=compaction_digest(WORKSPACE, ROOT, 2, sources, groups))
    with pytest.raises(ValueError, match="Incomplete source grouping"):
        retained_compaction(WORKSPACE, ROOT, 2, dict(sources=sources, requirements=data["deliverables"], compaction=record))


def test_conditional_assignment_requires_a_surviving_synthesis_path(service):
    api, intake, _, _, calls = service
    intake.pop("conversation_anchor")
    intake.update(contract())
    items = intake["deliverables"]
    items[2].update(after=["first"], when=dict(node="first", field="kind", op="exists"))
    assert "evidence_review" not in api.post(PATH, json=dict(REQUEST, operation="read")).json()
    cmd = dict(REQUEST, operation="revise", intake=intake, version=2, request_id=str(uuid4()),
               source_assignments=["work_3", "work_1"])
    calls.clear()
    assert api.post(PATH, json=cmd).status_code == 400 and not calls
    items[3]["after"] = ["first"]
    result = api.post(PATH, json=cmd)
    assert result.status_code == 200
    assert result.json()["intake"]["deliverables"][2]["when"] == items[2]["when"]
    assert [t["id"] for t in result.json()["evidence_review"]["targets"]] == ["work_1", "work_3"]
    assert not result.json()["execution_authorized"]


@pytest.fixture
def compaction(service, monkeypatch):
    from datetime import datetime
    from types import SimpleNamespace
    import knowledge_lifecycle
    from objective_intake import Intake
    from objective_planning import compaction_digest
    api, intake, _, proof, calls = service
    intake.clear()
    intake.update(contract())
    proof["text"] = "é" * 200

    async def references(*args, **kwargs):
        ref = SimpleNamespace(content=proof["text"], content_digest=sha256(proof["text"].encode()).hexdigest(),
                              created_at=datetime.fromisoformat(intake["sources"][1]["version"]))
        return SimpleNamespace(documents=[ref], memories=[ref])

    monkeypatch.setattr(knowledge_lifecycle, "exact_references", references)

    def setup(prefix=False):
        if prefix:
            proof["text"] = "é" * 300
        text = proof["text"]
        for source in intake["sources"]:
            source.update(digest=sha256(text.encode()).hexdigest())
        data = Intake.model_validate(intake)
        sources = [dict(s.model_dump(mode="json"), state="retained_exact_reference",
                        characters=len(text), encoded_bytes=len(text.encode()) + 2) for s in data.sources]
        if prefix:
            for s in sources:
                s.update(suggestion=dict(start=0, end=262, digest=sha256(text[:262].encode()).hexdigest()))
            record = dict(method="utf8_prefix_review_v1", requires_revision=True,
                          digest=compaction_digest(WORKSPACE, ROOT, 2, sources))
        else:
            groups = [dict(assigned_to=target, positions=[pos], estimated_bytes=602)
                      for pos, target in enumerate(["work_1", "work_3"], 1)]
            record = dict(method="complete_local_groups_v1", groups=groups, omitted=[], requires_revision=True,
                          digest=compaction_digest(WORKSPACE, ROOT, 2, sources, groups))
        plan = dict(compaction=record, sources=sources, requirements=data.model_dump()["deliverables"])
        proof["proposal"] = dict(id=RECEIPT, digest=DIGEST, intake_version=2, revision=1,
                                 plan=plan, state="awaiting_review", can_compact=True)
    setup()
    command = dict(REQUEST, operation="apply_compaction", request_id=str(uuid4()), proposal_id=RECEIPT,
                   version=2, digest=DIGEST, confirmed=True)
    return api, intake, proof, calls, command, setup


@pytest.mark.parametrize("prefix", [False, True])
def test_apply_evidence_is_an_exact_edit_with_receipt_and_safe_replay(compaction, prefix):
    api, intake, proof, calls, command, setup = compaction
    setup(prefix)
    def review():
        return api.post(PATH, json=dict(REQUEST, operation="plans")).json()["proposals"][0]
    assert review()["compaction_action"]
    saved = api.post(PATH, json=command)
    assert saved.status_code == 200 and not saved.json()["execution_authorized"]
    assert saved.json()["version"] == 3 and saved.json()["intake"]["instructions"] == intake["instructions"]
    proof["saved"] = saved.json()["intake"]["sources"]
    if prefix:
        excerpt = dict(start=0, end=262, digest=sha256(("é"*262).encode()).hexdigest())
        assert proof["saved"] == [dict(s, excerpt=excerpt) for s in intake["sources"]]
    else:
        assert proof["saved"] == [dict(s, assigned_to=t) for s, t in zip(intake["sources"], ["work_1", "work_3"])]
    assert calls[-1][0] == "objective_apply_compaction" and proof["text"] not in str(calls)
    proof["proposal"].update(state="superseded", applied_version=3)
    row = review()
    assert "compaction_action" not in row and "Saved as intake version 3" in row["review_notes"][0]
    assert api.post(PATH, json=command).json() == saved.json()
    assert calls[-1][1]["p_sources"] is None


@pytest.mark.parametrize("change", ["text", "position", "confirmation", "version", "digest", "state", "missing", "foreign"])
def test_changed_compaction_never_reaches_write(compaction, change):
    api, intake, proof, calls, command, _ = compaction
    if change == "text":
        proof["text"] = "ê" * 200
    elif change == "position":
        intake["sources"].reverse()
    elif change == "confirmation":
        command["confirmed"] = False
    elif change == "version":
        command["version"] = 1
    elif change == "digest":
        command["digest"] = "0" * 64
    elif change == "state":
        proof["proposal"]["state"] = "rejected"
    elif change == "missing":
        proof["proposal"].pop("can_compact")
    else:
        command["proposal_id"] = str(uuid4())
    assert api.post(PATH, json=command).status_code in (400, 409)
    assert not any(name == "objective_apply_compaction" for name, _ in calls)


def test_changed_compaction_receipt_fails_without_retry(compaction):
    api, _, proof, calls, command, _ = compaction
    proof["override"] = dict(compaction_request=str(uuid4()))
    assert api.post(PATH, json=command).status_code == 502
    assert [name for name, _ in calls].count("objective_apply_compaction") == 1


@pytest.mark.parametrize(("kind", "limit"), [("document", 4), ("memory", 2), ("image_extraction", 6)])
def test_group_packing_respects_reference_limits_even_when_bytes_fit(kind, limit):
    from objective_planning import multi_stage_compaction
    observations = [dict(id=str(uuid4()), kind=kind, encoded_bytes=1) for _ in range(limit + 1)]
    stages = asyncio.run(multi_stage_compaction(observations, max_stage_bytes=2000))
    assert [s["groups"][0]["positions"] for s in stages] == [list(range(1, limit + 1)), [limit + 1]]
    assert stages[-1]["omitted"] == []


def test_oversubscribed_memory_group_requires_redistribution_before_saving(service):
    api, _, _, _, calls = service
    data = contract()
    data["sources"] = [dict(data["sources"][1], id=str(uuid4())) for _ in range(3)]
    cmd = dict(REQUEST, operation="revise", intake=data, version=2, request_id=str(uuid4()),
               source_assignments=["work_1"] * 3)
    assert api.post(PATH, json=cmd).status_code == 400 and not calls
    cmd["source_assignments"][-1] = "work_3"
    result = api.post(PATH, json=cmd)
    assert result.status_code == 200
    assert [s["assigned_to"] for s in result.json()["intake"]["sources"]] == cmd["source_assignments"]


def test_retained_media_requires_explicit_coverage_for_each_output_and_domain():
    from objective_intake import Intake
    from objective_planning import retained_media_coverage
    data = contract()
    data["sources"] = [dict(kind="video_extraction", id=TURN, version=DIGEST, digest=DIGEST, assigned_to="work_1")]
    data["deliverables"][1]["outcome"] = "Compare the retained video and audio observations"
    assert retained_media_coverage(Intake.model_validate(data)) is None
    data["sources"].append(dict(kind="audio_extraction", id=DOC, version=DIGEST, digest=DIGEST, assigned_to="work_1"))
    assert retained_media_coverage(Intake.model_validate(data)) == {"video", "audio"}
    data["deliverables"][0]["outcome"] = "Describe the retained video"
    assert retained_media_coverage(Intake.model_validate(data)) is None


def test_complete_split_retries_overflow_without_changing_earlier_reviews():
    from objective_planning import complete_evidence_groups, compaction_digest, retained_compaction

    # Sequential packing takes three bins. Two required nodes can keep all
    # sources, without delegating anything to the optional second node.
    targets = ["work_1", "work_3"]
    sources = [dict(kind="document", id=str(uuid4()), state="retained_exact_reference",
                    encoded_bytes=size) for size in (400, 400, 250, 250)]
    groups = complete_evidence_groups(sources, targets)
    assert groups == [dict(assigned_to="work_1", positions=[1, 3], estimated_bytes=1050),
                      dict(assigned_to="work_3", positions=[2, 4], estimated_bytes=1050)]
    plan = dict(sources=sources, requirements=contract()["deliverables"], compaction=dict(
        method="complete_local_groups_v1", groups=groups, omitted=[], requires_revision=True,
        digest=compaction_digest(WORKSPACE, ROOT, 2, sources, groups)))
    assert retained_compaction(WORKSPACE, ROOT, 2, plan)["groups"] == groups
    # A valid earlier three-way split retains the same digest and positions.
    original = complete_evidence_groups(sources, targets + ["work_4"])
    assert [g["positions"] for g in original] == [[1], [2, 3], [4]]
    plan["compaction"]["groups"][0]["positions"] = [1, 2]
    plan["compaction"]["digest"] = compaction_digest(WORKSPACE, ROOT, 2, sources, groups)
    with pytest.raises(ValueError):
        retained_compaction(WORKSPACE, ROOT, 2, plan)


def test_complete_split_can_use_all_required_destinations_but_never_drops_an_item():
    from objective_planning import complete_evidence_groups

    refs = [dict(kind="document", encoded_bytes=500) for _ in range(5)]
    targets = ["work_1", "work_3", "work_4", "work_8", "work_11"]
    assert not complete_evidence_groups(refs, targets[:-1])
    assert [g["assigned_to"] for g in complete_evidence_groups(refs, targets)] == targets
    for size in (851, None, True, 0):
        assert not complete_evidence_groups([*refs[:-1], dict(kind="document", encoded_bytes=size)], targets)


def test_split_search_respects_memory_caps_even_when_bytes_fit():
    from objective_planning import complete_evidence_groups

    sources = [dict(kind="memory", encoded_bytes=s) for s in (400, 400, 1, 1)]
    result = complete_evidence_groups(sources, ["work_1", "work_3"])
    assert [g["positions"] for g in result] == [[1, 3], [2, 4]]
    assert not complete_evidence_groups(sources + sources[:1], ["work_1", "work_3"])


@pytest.mark.parametrize("text,count", [
    ("🌏" * 990, 1), ("தமிழ்" * 180, 2), ("\n" * 900, 1), ('"' * 900, 1),
    ("abc\\\t🌏é" * 125, 12), ("x" * 87, 12), ("é" * 262, 2), ("é" * 263, 2),
])
def test_suggested_prefix_fits_escaped_json_without_cutting_unicode(text, count):
    from objective_planning import suggested_prefix
    limit = 1050 // count
    suggestion = suggested_prefix(text, count)

    def size(value):
        return len(json.dumps(value, ensure_ascii=False).encode()) - 2

    if size(text) <= limit:
        assert suggestion is None
    else:
        end = suggestion["end"]
        assert 0 < end < len(text)
        assert size(text[:end]) <= limit < size(text[:end + 1])
        assert suggestion == dict(start=0, end=end, digest=sha256(text[:end].encode()).hexdigest())


def test_compaction_uses_measured_token_pressure_across_candidates():
    from objective_planning import measured_context_overflow
    full = dict(input_tokens=900, output_ceiling=128, context=1024)
    fits = dict(full, input_tokens=896)
    assert measured_context_overflow([full], None)
    assert measured_context_overflow([fits], 895)
    assert not measured_context_overflow([full, fits], None)
    assert not measured_context_overflow([fits, full], 896)
    assert not measured_context_overflow([{}, dict(full, input_tokens=True)], None)
    assert not measured_context_overflow([dict(full, output_ceiling=1024)], None)


@pytest.mark.parametrize("scope,prompt,total,expected", [
    ("coordinator", 600, 600, "Assigned sources are measured separately"),
    ("root", 100, 2000, "0 bytes remaining. References and formatting add 1900 bytes"),
    ("root", 100, 2170, "170 bytes over limit"),
    ("coordinator", 500, 600, None), ("root", 100, True, None), ("root", 400, 100, None),
])
def test_review_displays_only_consistent_prompt_sizes(scope, prompt, total, expected):
    from objective_intake import review_notes
    plan = dict(context_measurement=dict(scope=scope, prompt_bytes=prompt, input_bytes=total, limit_bytes=2000),
                complexity=dict(input_bytes=total), context_digest=DIGEST)
    lines = review_notes(plan)
    if expected:
        assert any(expected in line for line in lines)
    else:
        assert not lines
    plan["context_digest"] = None
    assert not review_notes(plan)


@pytest.mark.parametrize("change", ["same", "foreign", "duplicate", "admitted", "missing"])
def test_concurrent_evidence_save_requires_exact_receipt(compaction, change):
    api, intake, proof, calls, command, _ = compaction
    proof["saved"] = [dict(s, assigned_to=t) for s, t in zip(intake["sources"], ["work_1", "work_3"])]
    receipt = dict(request_id=command["request_id"], previous_version=2, intake=intake, clarifications=[])
    live = proof["live_intake"] = dict(version=3, intake_history=[receipt], intake=dict(intake, sources=proof["saved"]))
    if change == "foreign":
        receipt["request_id"] = str(uuid4())
    elif change == "duplicate":
        live["intake_history"].append(receipt)
    elif change == "admitted":
        live["execution"] = {"id": ROOT}
    elif change == "missing":
        live.pop("intake_history")
    response = api.post(PATH, json=command)
    checks = [params for name, params in calls if name == "objective_apply_compaction"]
    if change == "same":
        assert response.status_code == 200 and response.json()["version"] == 3
        assert len(checks) == 1 and checks[0]["p_sources"] is None
    else:
        assert response.status_code == 409 and not checks


@pytest.mark.parametrize("error,status", [
    (b'{"code":"22023","message":"Evidence too large"}', 413),
    (b'{"code":"22023","message":"Full evidence exceeds context limit"}', 413),
    (b'{"code":"22023","message":"Invalid source range"}', 400),
    (b'{"code":"42501","message":"Evidence too large"}', 400),
    (b'{"code":"22023","message":"Evidence too large","message":"unknown"}', 400),
    (b"private" * 300, 400), (b"private", 400), (b"[]", 400),
])
def test_knowledge_preview_classifies_only_confirmed_payload_limits(error, status):
    async def check():
        transport = httpx.MockTransport(lambda _: httpx.Response(400, content=error))
        async with httpx.AsyncClient(base_url="https://example.test", transport=transport) as client:
            for method in ("preview_objective_knowledge", "objective_intake"):
                with pytest.raises(HTTPException) as exc:
                    await rpc(client, {}, method, {}, dict)
                assert exc.value.status_code == (status if method == "preview_objective_knowledge" else 400)
                assert "private" not in exc.value.detail
    asyncio.run(check())


def test_specialist_measurement_matches_nested_json_and_omits_private_inputs():
    from types import SimpleNamespace
    from graph_routing import base_model_payload, canonical
    from objective_planning import specialist_input_sizes

    node = dict(action="local", id="work_1", objective="Read தமிழ்")
    evidence = dict(assigned_evidence='Private "text"\nதமிழ்', group_digest=DIGEST)
    groups = {"work_1": dict(positions=[1], bytes=len(canonical(evidence).encode()))}
    sources = [SimpleNamespace(assigned_to="work_1")]
    sizes = specialist_input_sizes(groups, sources, dict(tasks=[node]))
    assert sizes == {"work_1": len(canonical({**base_model_payload(node, []), **evidence}).encode())}
    assert "Private" not in str(sizes)


@pytest.mark.parametrize("groups", [
    {}, {"work_2": {"positions": [1], "bytes": 400}}, {"work_1": None},
    {"work_1": {"positions": [True], "bytes": 400}},
    {"work_1": {"positions": [2], "bytes": 400}},
    {"work_1": {"positions": [1], "bytes": True}},
    {"work_1": {"positions": [1], "bytes": -1}},
    {"work_1": {"positions": [1], "bytes": 1, "assigned_evidence": "private"}},
])
def test_changed_group_size_contract_is_rejected(groups):
    from types import SimpleNamespace
    from objective_planning import specialist_input_sizes
    with pytest.raises(HTTPException, match="current"):
        specialist_input_sizes(groups, [SimpleNamespace(assigned_to="work_1")],
                               {"tasks": [dict(id="work_1", action="local", objective="Read")]})
