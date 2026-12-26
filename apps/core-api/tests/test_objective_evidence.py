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
            row = dict(SCOPE, intake=intake, state="ready_for_planning", cancelled_at=None)
            if params["p_operation"] == "revise":
                assert params["p_version"] == 2
                row.update(intake=params["p_data"], version=3)
        elif name == "objective_source_options":
            row = dict(actor_id=ACTOR, workspace_id=WORKSPACE, sources=[])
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
