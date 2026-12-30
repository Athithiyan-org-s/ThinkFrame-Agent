import json
from uuid import uuid4

import httpx
import pytest
from fastapi.testclient import TestClient

from main import create_app

WORKSPACE, ACTOR, ROOT, PROPOSAL = [str(uuid4()) for _ in range(4)]
SCOPE = dict(workspace_id=WORKSPACE, actor_id=ACTOR, id=ROOT)
PARAMS = dict(p_workspace=WORKSPACE, p_id=ROOT)
PATH = "/v1/intelligence/objectives"
READ = dict(operation="plans", workspace_id=WORKSPACE, id=ROOT)


@pytest.fixture
def service(monkeypatch):
    monkeypatch.setenv("SUPABASE_URL", "http://127.0.0.1:54321")
    monkeypatch.setenv("SUPABASE_PUBLIC_KEY", "sb_publishable_fixture")
    proposal = dict(id=PROPOSAL, intake_version=2, state="accepted", digest="a"*64, plan={"routes": []})
    usage = dict(SCOPE, proposal_id=PROPOSAL, observed_at="2026-12-26T10:00:00+00:00",
                 known_attempts=2, timed_attempts=1, recorded_worker_ms=0, lease_ms=800, open_holds=2,
                 open_speech_holds=1, closed_hold_ms=None, measured_cpu_ms=None, gpu_utilization=None,
                 result_json_bytes=91, specialist_json_bytes=10, media_bytes=18, checkpoint_bytes=13,
                 caption_revision_bytes=17, media_reserved_bytes=30, media_limit_bytes=80)
    calls = []
    trace, prior = {}, []

    def respond(request):
        assert request.headers["authorization"] == "Bearer fixture"
        name = request.url.path.split("/")[-1]
        if name == "user":
            return httpx.Response(200, json={"id": ACTOR})
        if name == "workspace_members":
            return httpx.Response(200, json=[dict(workspace_id=WORKSPACE, user_id=ACTOR, status="active", role="member")])
        params = json.loads(request.content)
        calls.append(name)
        if name == "objective_plan_review":
            assert params["p_operation"] == "read"
            row = dict(SCOPE, execution_authorized=False, proposals=prior + [proposal])
        elif name == "objective_evidence_usage":
            assert params == dict(PARAMS, p_proposal=PROPOSAL, p_digest=proposal["digest"])
            row = trace
        else:
            assert name == "objective_retained_usage" and params == PARAMS
            row = usage
        return httpx.Response(200, json=row)

    with TestClient(create_app(httpx.MockTransport(respond)), headers={"Authorization": "Bearer fixture"}) as api:
        yield api, proposal, usage, calls, trace, prior


def read(api):
    response = api.post(PATH, json=READ)
    assert response.status_code == 200, response.text
    history = response.json()
    assert history["execution_authorized"] is False
    return history["proposals"][-1]


def test_usage_is_scoped_separate_and_read_only(service):
    api, proposal, usage, calls = service[:4]
    result = read(api)
    assert result["plan"] == proposal["plan"]
    assert result["resource_observation"]["recorded_worker_ms"] == 0
    notes = " ".join(result["review_notes"])
    assert "Lease time 800 ms" in notes and "closed holds unknown" in notes
    assert "0 ms recorded worker time" in notes and "30 of 80 bytes" in notes
    usage.update(timed_attempts=0, recorded_worker_ms=None, media_reserved_bytes=None, media_limit_bytes=None)
    assert "worker time unknown" in " ".join(read(api)["review_notes"])
    assert calls == ["objective_plan_review", "objective_retained_usage"] * 2


@pytest.mark.parametrize("change", [
    {field: str(uuid4())} for field in ("actor_id", "id", "workspace_id", "proposal_id")
] + [dict(timed_attempts=3), dict(recorded_worker_ms=None), dict(open_speech_holds=3),
     dict(lease_ms=True), dict(open_holds=-1), dict(media_limit_bytes=None), dict(media_limit_bytes=10),
     dict(observed_at="2026-12-26"), dict(observed_at=42), dict(measured_cpu_ms=1), dict(prompt="secret")])
def test_refuse_partial_or_unbound_receipts(service, change):
    api, proposal, usage, _ = service[:4]
    usage.update(change)
    proposal["resource_observation"] = {"forged": True}
    result = read(api)
    assert "resource_observation" not in result
    assert result["review_notes"][-1] == "Resource observations unavailable."
    assert "91 bytes" not in str(result)


def test_unadmitted_or_inactive_proposal(service):
    api, proposal, usage, calls = service[:4]
    usage.clear()
    assert "resource_observation" not in read(api)
    for state in ("superseded", "awaiting_review", "expired", "cancelled", "rejected"):
        proposal.update(state=state)
        assert "resource_observation" not in read(api)
    assert calls.count("objective_retained_usage") == 1


@pytest.fixture
def evidence(service):
    from objective_planning import compaction_digest
    api, proposal, _, calls, trace, prior = service
    source = dict(id=str(uuid4()), kind="document", version="d"*64, digest="e"*64, ordinal=0,
                  state="retained_exact_reference", characters=800, encoded_bytes=1602)
    excerpt = dict(start=0, end=525, digest="b"*64)
    original = dict(source, suggestion=excerpt)
    stage = dict(method="utf8_prefix_review_v1", requires_revision=True,
                 digest=compaction_digest(WORKSPACE, ROOT, 1, [original]))
    prior.append(dict(id=str(uuid4()), state="superseded", revision=1, intake_version=1, applied_version=2,
                      plan=dict(compaction=stage, sources=[original])))
    proposal["plan"].update(sources=[dict(source, excerpt=excerpt.copy())], context_digest="c"*64)
    prompt = dict(state="settled", input_tokens=900, output_tokens=38, output_reserved=60)
    trace.update(SCOPE, proposal_id=PROPOSAL, digest=proposal["digest"], intake_version=2,
                 edits=[dict(proposal_id=prior[0]["id"], applied_version=2)],
                 receipts=[dict(node="root", positions=[1], prompt=prompt)])
    return api, proposal, calls, trace, prior


def test_applied_excerpts_link_to_real_settlements(evidence):
    api, proposal, calls, trace, _ = evidence
    result = read(api)
    assert result["plan"] == proposal["plan"]
    assert result["evidence_usage"]["edits"] == trace["edits"]
    assert "900 input and 38 output tokens settled" in result["evidence_summary"]
    assert "reviewed excerpts retained from plan 1" in " ".join(result["review_notes"])
    assert read(api) == result
    assert calls == ["objective_plan_review", "objective_retained_usage", "objective_evidence_usage"] * 2


@pytest.mark.parametrize("state", ["reserved", "published", "preflight", "dispatched", "uncertain", None])
def test_groups_exclude_unsettled_and_missing_prompts(evidence, state):
    api, proposal, _, trace, prior = evidence
    prior.clear()
    trace["edits"].clear()
    first = proposal["plan"]["sources"][0]
    first.update(assigned_to="work_3")
    proposal["plan"]["sources"].extend([dict(first, id=str(uuid4()), assigned_to=target)
                                        for target in ("work_1", "work_3")])
    trace["receipts"][0].update(node="work_3", positions=[1, 3])
    prompt = dict(state=state, input_tokens=210, output_reserved=83, output_tokens=None) if state else None
    trace["receipts"].append(dict(node="work_1", positions=[2], prompt=prompt))
    result = read(api)
    assert "1 of 2 prompts settled" in result["evidence_summary"]
    assert "900 input and 38 output tokens settled" in result["evidence_summary"]
    assert ("observed output unknown" if state else "no current prompt receipt") in " ".join(result["review_notes"])


@pytest.mark.parametrize("invalid", ["wrong_edit", "replaced", "excerpt", "scope", "version", "digest",
                                      "unknown", "unsettled", "overrun", "node", "positions", "duplicate", "raw"])
def test_invalid_trace_does_not_discard_resource_observation(evidence, invalid):
    api, proposal, _, trace, prior = evidence
    receipt = trace["receipts"][0]
    proposal.update(evidence_usage={"forged": True}, evidence_summary="forged")
    if invalid == "wrong_edit":
        prior[0]["applied_version"] = 3
    elif invalid == "replaced":
        proposal["plan"]["sources"][0]["id"] = str(uuid4())
    elif invalid == "excerpt":
        proposal["plan"]["sources"][0]["excerpt"]["end"] = 12
    elif invalid == "scope":
        trace["workspace_id"] = str(uuid4())
    elif invalid == "version":
        trace["intake_version"] = 3
    elif invalid == "digest":
        trace["digest"] = "f"*64
    elif invalid == "unknown":
        trace.clear()
    elif invalid == "unsettled":
        receipt["prompt"]["state"] = "uncertain"
    elif invalid == "overrun":
        receipt["prompt"]["output_tokens"] = 61
    elif invalid == "node":
        receipt["node"] = "work_1"
    elif invalid == "positions":
        receipt["positions"] = [True]
    elif invalid == "duplicate":
        trace["receipts"].append(receipt)
    else:
        receipt["prompt"]["text"] = "private"
    result = read(api)
    assert "evidence_summary" not in result and "evidence_usage" not in result
    assert result["resource_observation"]["lease_ms"] == 800
    assert result["review_notes"][-1] == "Local evidence measurements unavailable."


def test_split_then_excerpt_revisions_reach_only_their_reviewed_prompts(service):
    from objective_planning import compaction_digest, complete_evidence_groups

    api, proposal, _, _, trace, prior = service
    original = [dict(kind="document", id=str(uuid4()), version="d"*64, digest="e"*64, ordinal=0,
                     state="retained_exact_reference", characters=300, encoded_bytes=602) for _ in range(2)]
    groups = complete_evidence_groups(original, ["work_1", "work_3"])
    requirements = [dict(id=name, required=name != "extra") for name in ("overview", "first", "extra", "second")]
    split = dict(method="complete_local_groups_v1", requires_revision=True, groups=groups, omitted=[],
                 digest=compaction_digest(WORKSPACE, ROOT, 1, original, groups))
    prior.append(dict(id=str(uuid4()), state="superseded", revision=1, intake_version=1, applied_version=2,
                      plan=dict(compaction=split, sources=original, requirements=requirements)))
    excerpt = dict(start=0, end=262, digest="b"*64)
    assigned = [dict(src, assigned_to=g["assigned_to"], suggestion=excerpt) for src, g in zip(original, groups)]
    stage = dict(method="utf8_prefix_review_v1", requires_revision=True,
                 digest=compaction_digest(WORKSPACE, ROOT, 2, assigned))
    prior.append(dict(id=str(uuid4()), state="superseded", revision=2, intake_version=2, applied_version=3,
                      plan=dict(compaction=stage, sources=assigned)))
    proposal.update(intake_version=3, revision=3)
    proposal["plan"].update(context_digest="c"*64, sources=[
        dict(src, assigned_to=g["assigned_to"], excerpt=excerpt) for src, g in zip(original, groups)])
    trace.update(SCOPE, proposal_id=PROPOSAL, digest=proposal["digest"], intake_version=3,
                 edits=[dict(proposal_id=p["id"], applied_version=p["applied_version"]) for p in prior],
                 receipts=[dict(node=g["assigned_to"], positions=g["positions"], prompt=dict(
                     state="settled", input_tokens=320, output_tokens=11, output_reserved=40)) for g in groups])
    result = read(api)
    assert "640 input and 22 output tokens settled" in result["evidence_summary"]
    notes = " ".join(result["review_notes"])
    assert "source assignments retained from plan 1" in notes and "reviewed excerpts retained from plan 2" in notes
    trace["edits"].reverse()
    assert "evidence_summary" not in read(api)
    trace["edits"].reverse()
    for src, receipt, target in zip(proposal["plan"]["sources"], trace["receipts"], ["work_3", "work_1"]):
        src["assigned_to"] = receipt["node"] = target
    assert "evidence_summary" not in read(api)
