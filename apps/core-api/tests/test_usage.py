"""Synthetic accounting RPC tests; database authorization is verified separately."""

import asyncio
import copy
import json
from pathlib import Path
from uuid import UUID

import httpx
import pytest
from fastapi import HTTPException
from fastapi.testclient import TestClient
from main import create_app

from usage import read_workspace_usage

FIXTURE = json.loads((Path(__file__).resolve().parents[3] / "packages/contracts/fixtures/usage-summary.json").read_text())
BASE = FIXTURE["summary"]
USER = UUID(FIXTURE["user_id"])
WORKSPACE = UUID(BASE["workspace_id"])
ORG = UUID(BASE["organization_id"])
HEADERS = {"apikey": "sb_publishable_fixture", "Authorization": "Bearer synthetic-usage"}


def execute(body=None, roles=("owner", "owner"), status=200, api=False, query=None, **overrides):
    calls = []
    role_iter = iter(roles)

    def handler(request):
        calls.append(request.url.path)
        assert request.headers["apikey"] == HEADERS["apikey"]
        assert request.headers["authorization"] == HEADERS["Authorization"]
        if request.url.path == "/auth/v1/user":
            return httpx.Response(200, json={"id": str(USER)})
        if request.url.path == "/rest/v1/workspace_members":
            assert request.url.params["user_id"] == f"eq.{USER}"
            return httpx.Response(200, json=[{
                "workspace_id": str(WORKSPACE), "user_id": str(USER),
                "status": "active", "role": next(role_iter),
            }])
        assert request.url.path == "/rest/v1/rpc/read_ai_workspace_usage"
        assert request.method == "POST"
        assert json.loads(request.content) == {
            "p_workspace_id": str(WORKSPACE), "p_organization_id": str(ORG),
            "p_from": BASE["from_reserved_at"], "p_to": BASE["to_reserved_at"],
            "p_limit": overrides.get("limit", 25),
            "p_before_reserved_at": overrides.get("before_reserved_at"),
            "p_before_id": overrides.get("before_id"),
        }
        return httpx.Response(status, json=BASE if body is None else body)

    args = {"from_reserved_at": BASE["from_reserved_at"], "to_reserved_at": BASE["to_reserved_at"], "limit": 25, **overrides}

    async def run():
        async with httpx.AsyncClient(base_url="https://example.test", transport=httpx.MockTransport(handler)) as client:
            return await read_workspace_usage(client, HEADERS, USER, WORKSPACE, ORG, **args)

    if api:
        with TestClient(create_app(httpx.MockTransport(handler)), headers={"Authorization": HEADERS["Authorization"]}) as client:
            return client.get(f"/v1/workspaces/{WORKSPACE}/usage", params=query if query is not None else {**args, "organization_id": str(ORG)}), calls
    return asyncio.run(run()).model_dump(mode="json"), calls


def test_usage_matches_shared_contract():
    result, calls = execute()
    assert result == BASE
    assert calls == ["/rest/v1/workspace_members", "/rest/v1/rpc/read_ai_workspace_usage", "/rest/v1/workspace_members"]
    assert result["quota_limit"] is None


def test_empty_has_known_counts_but_no_settlement():
    empty = copy.deepcopy(BASE)
    empty.update(counts={key: 0 for key in BASE["counts"]}, settled_usage=None, history=[])
    assert execute(body=empty)[0] == empty


def test_keyset_and_known_next_cursor():
    first = copy.deepcopy(BASE)
    first["history"] = first["history"][:1]
    record = first["history"][0]
    first["next_cursor"] = {"reserved_at": record["reserved_at"], "id": record["request_id"]}
    assert execute(body=first, limit=1)[0] == first
    second = copy.deepcopy(BASE)
    second["history"] = second["history"][1:]
    assert execute(body=second, limit=1, before_reserved_at=record["reserved_at"],
                   before_id=record["request_id"])[0] == second


@pytest.mark.parametrize("roles", [("member", "owner"), ("owner", "viewer")])
def test_current_role_is_required(roles):
    with pytest.raises(HTTPException) as failure:
        execute(roles=roles)
    assert failure.value.status_code == 403


@pytest.mark.parametrize("options", [
    {"limit": 0}, {"limit": 101}, {"from_reserved_at": "invalid"},
    {"to_reserved_at": "2027-03-01T00:00:00Z"}, {"before_id": FIXTURE["foreign_id"]},
])
def test_invalid_filters(options):
    with pytest.raises(HTTPException) as failure:
        execute(**options)
    assert failure.value.status_code == 400


@pytest.mark.parametrize("status", [401, 403, 400])
def test_rpc_denial_is_not_zero_or_fallback(status):
    with pytest.raises(HTTPException) as failure:
        execute(status=status)
    assert failure.value.status_code == status


@pytest.mark.parametrize("mutation", [
    lambda b: b.update(workspace_id=FIXTURE["foreign_id"]),
    lambda b: b.update(organization_id=FIXTURE["foreign_id"]),
    lambda b: b.update(quota_limit=100),
    lambda b: b["counts"].update(total=3),
    lambda b: b.update(settled_usage=None),
    lambda b: b["history"][1].update(total_tokens="0"),
    lambda b: b["history"][1].update(cost_status="zero_reported"),
    lambda b: b["history"][0].update(credential_id=FIXTURE["foreign_id"]),
    lambda b: b["history"].reverse(),
    lambda b: b["history"].pop(),
    lambda b: b["settled_usage"].update(total_tokens="1"),
])
def test_malformed_or_private_data_fails_closed(mutation):
    invalid = copy.deepcopy(BASE)
    mutation(invalid)
    with pytest.raises(ValueError):
        execute(body=invalid)


def test_usage_private_endpoint(monkeypatch):
    monkeypatch.setenv("SUPABASE_URL", "https://example.test")
    monkeypatch.setenv("SUPABASE_PUBLIC_KEY", HEADERS["apikey"])
    monkeypatch.setenv("PYTHON_USAGE_READS_ENABLED", "true")
    response, calls = execute(api=True)
    assert response.status_code == 200
    assert response.json() == BASE
    assert response.headers["Cache-Control"] == "no-store"
    assert calls[0] == "/auth/v1/user"


def test_usage_endpoint_default_off(monkeypatch):
    monkeypatch.delenv("PYTHON_USAGE_READS_ENABLED", raising=False)
    response, calls = execute(api=True)
    assert response.status_code == 404
    assert not calls


def test_usage_endpoint_denies_ambiguous_filters(monkeypatch):
    monkeypatch.setenv("SUPABASE_URL", "https://example.test")
    monkeypatch.setenv("SUPABASE_PUBLIC_KEY", HEADERS["apikey"])
    monkeypatch.setenv("PYTHON_USAGE_READS_ENABLED", "true")
    response, calls = execute(api=True, query=[
        ("from_reserved_at", BASE["from_reserved_at"]),
        ("to_reserved_at", BASE["to_reserved_at"]),
        ("limit", "1"), ("limit", "2"),
    ])
    assert response.status_code == 400
    assert not calls
