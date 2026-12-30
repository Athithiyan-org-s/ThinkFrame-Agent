"""Invitation RPC denials retain safe HTTP status and caller scoping."""

import asyncio
import json
from uuid import UUID

import httpx
import pytest
from fastapi import HTTPException

from account_data import AccountData, Caller
from invitation_service import InvitationFailure, respond_invitation

TOKEN = "a" * 43
CALLER = Caller(UUID("10000000-0000-4000-8000-000000000001"), "synthetic-access")
WORKSPACE = "20000000-0000-4000-8000-000000000002"


def fixture(operation, response):
    calls = []

    def upstream(request):
        calls.append(request)
        assert request.method == "POST"
        assert request.url.path == f"/rest/v1/rpc/{operation}_workspace_invitation"
        assert request.headers["Authorization"] == "Bearer synthetic-access"
        assert request.headers["apikey"] == "sb_publishable_synthetic"
        assert json.loads(request.content) == {"invitation_token": TOKEN}
        return response

    api = AccountData(lambda: ("http://127.0.0.1:55433", "sb_publishable_synthetic"),
                      httpx.MockTransport(upstream))
    return api, calls


@pytest.mark.parametrize("operation", ["accept", "reject"])
@pytest.mark.parametrize("status", [400, 401, 403])
def test_invitation_denials_are_not_disclosed_or_reclassified(operation, status):
    api, calls = fixture(operation, httpx.Response(status, json={
        "code": "42501", "message": "private recipient and token details"}))
    with pytest.raises(HTTPException) as exc:
        asyncio.run(respond_invitation(api, CALLER, TOKEN, operation))
    assert exc.value.status_code == status
    assert "private recipient" not in exc.value.detail
    if status in (400, 403):
        verb = "accepted" if operation == "accept" else "rejected"
        assert exc.value.detail == f"Invitation is invalid or cannot be {verb} by this account."
    assert len(calls) == 1


def test_membership_conflict_preserves_public_code():
    api, calls = fixture("accept", httpx.Response(409, json={"code": "PT409"}))
    with pytest.raises(InvitationFailure) as exc:
        asyncio.run(respond_invitation(api, CALLER, TOKEN, "accept"))
    assert exc.value.status_code == 409
    assert exc.value.code == "WORKSPACE_MEMBERSHIP_EXISTS"
    assert len(calls) == 1


@pytest.mark.parametrize("operation", ["accept", "reject"])
def test_expiry_and_success_keep_existing_semantics(operation):
    api, calls = fixture(operation, httpx.Response(200, json=None, content=b"null"))
    with pytest.raises(HTTPException) as exc:
        asyncio.run(respond_invitation(api, CALLER, TOKEN, operation))
    assert exc.value.status_code == 410
    assert len(calls) == 1
    api, calls = fixture(operation, httpx.Response(200, json=WORKSPACE))
    assert asyncio.run(respond_invitation(api, CALLER, TOKEN, operation)) == WORKSPACE
    assert len(calls) == 1


@pytest.mark.parametrize("operation", ["accept", "reject"])
def test_invalid_token_does_not_reach_rpc(operation):
    api, calls = fixture(operation, httpx.Response(200, json=WORKSPACE))
    with pytest.raises(HTTPException) as exc:
        asyncio.run(respond_invitation(api, CALLER, "invalid", operation))
    assert exc.value.status_code == 400
    assert calls == []
