"""Synthetic concurrent quota checks against disposable hosted-runner Supabase only."""

import asyncio
import os
import secrets
import tomllib
from datetime import UTC, datetime, timedelta
from pathlib import Path
from uuid import UUID, uuid4

import httpx

from execution_policy import AccountEvidence, ModelEvidence, QuotaCoordinator
from provider_contracts import CredentialReference, ExecutionRequest, Message, ModelReference, TokenUsage


def require(condition: bool, message: str):
    if not condition:
        raise RuntimeError(message)


def require_disposable_origin(origin: str) -> None:
    # Use the checked-in local project configuration, not a caller-supplied port.
    config_path = Path(__file__).resolve().parents[2] / "supabase" / "config.toml"
    with config_path.open("rb") as config_file:
        config = tomllib.load(config_file)
    api = config.get("api", {})
    port = api.get("port")
    require(
        config.get("project_id") == "ai-agent-platform"
        and api.get("enabled") is True
        and type(port) is int and 1 <= port <= 65535
        and os.getenv("GITHUB_ACTIONS") == "true"
        and os.getenv("RUNNER_ENVIRONMENT") == "github-hosted"
        and origin == f"http://127.0.0.1:{port}",
        "Refusing quota fixtures outside disposable loopback CI",
    )


class DisposableRPC:
    def __init__(self, client: httpx.AsyncClient):
        self.client = client

    async def call(self, name: str, parameters: dict[str, object]) -> str:
        require(name in ("reserve_ai_free_execution", "transition_ai_free_execution"), "Unexpected RPC")
        response = await self.client.post("/rest/v1/rpc/" + name, json=parameters)
        require(response.is_success, "Quota RPC failed")
        return response.json()


async def main():
    origin = os.environ["SUPABASE_URL"]
    require_disposable_origin(origin)
    key = os.environ["CORE_TEST_SERVICE_KEY"]
    headers = {"apikey": key, "Authorization": "Bearer " + key}
    async with httpx.AsyncClient(base_url=origin, headers=headers, timeout=10, trust_env=False, follow_redirects=False) as client:
        email = f"quota-{uuid4()}@example.test"
        password = secrets.token_urlsafe(32)
        created = await client.post("/auth/v1/admin/users", json={"email": email, "password": password, "email_confirm": True})
        require(created.is_success, "Synthetic quota user creation failed")
        user_id = UUID(created.json()["id"])
        memberships = await client.get("/rest/v1/workspace_members", params={"select": "workspace_id", "user_id": f"eq.{user_id}", "role": "eq.owner", "status": "eq.active"})
        require(memberships.is_success and len(memberships.json()) == 1, "Missing synthetic owner workspace")
        workspace_id = UUID(memberships.json()[0]["workspace_id"])
        now = datetime.now(UTC) - timedelta(seconds=1)
        account_id, credential_id = uuid4(), uuid4()
        model_id = "fixture/concurrent:free"
        expiry = now + timedelta(hours=1)
        account = AccountEvidence(account_id=account_id, provider_id="openrouter", enabled=True, free_only_confirmed=True,
                                  no_payment_required=True, paid_overage_disabled=True, auto_topup_disabled=True,
                                  verified_at=now, expires_at=expiry, credential_id=credential_id, credential_verified_at=now,
                                  credential_expires_at=expiry)
        model = ModelEvidence(account_id=account_id, provider_id="openrouter", model_id=model_id, catalog_discovered_at=now,
                              zero_price_candidate=True, access_class="limited_free", enabled=True, callable_verified=True,
                              pricing_zero=True, terms_approved=True, data_policy_approved=True, verified_at=now, expires_at=expiry)
        snapshot = {"discoveredAt": now.isoformat(), "totalDiscovered": 1, "zeroPriceCandidates": 1, "verifiedHostedFree": 0,
                    "models": [{"providerId": "openrouter", "providerModelId": model_id, "displayName": "Synthetic quota fixture",
                                "inputModalities": ["text"], "outputModalities": ["text"], "contextWindow": 8192, "accessClass": "unknown",
                                "catalogZeroPriceCandidate": True, "discoveredAt": now.isoformat(), "evidenceUrl": "https://openrouter.ai/api/v1/models",
                                "verificationStatus": "unknown", "freeEligible": False, "commercialUse": "unknown", "paymentMethodRequired": "unknown"}]}
        response = await client.post("/rest/v1/rpc/store_ai_catalog_snapshot", json={"p_catalog": snapshot})
        require(response.is_success, "Synthetic catalog storage failed")
        account_row = account.model_dump(mode="json", exclude={"account_id", "gemini_project"})
        account_row.update(id=str(account_id), quota_start=now.isoformat(), quota_end=expiry.isoformat(), quota_limit=2)
        response = await client.post("/rest/v1/ai_free_accounts", json=account_row)
        require(response.is_success, "Synthetic quota account creation failed")
        model_row = model.model_dump(mode="json", exclude={"provider_id", "catalog_discovered_at", "zero_price_candidate"})
        model_row.update(endpoint="https://openrouter.ai/api/v1/chat/completions", evidence_url="https://openrouter.ai/collections/free-models")
        response = await client.post("/rest/v1/ai_model_free_evidence", json=model_row)
        require(response.is_success, "Synthetic model evidence creation failed")
        request = ExecutionRequest(request_id=uuid4(), workspace_id=workspace_id, user_id=user_id,
                                   model=ModelReference(provider_id="openrouter", model_id=model_id),
                                   messages=(Message(role="user", content="synthetic test only"),), max_output_tokens=16,
                                   credential=CredentialReference(account_id=account_id, credential_id=credential_id, provider_id="openrouter"))
        coordinator = QuotaCoordinator(DisposableRPC(client))
        duplicates = await asyncio.gather(*(coordinator.reserve(request, account, model) for _ in range(2)))
        require(sorted(result.code for result in duplicates) == ["ALREADY_RESERVED", "RESERVED"], "Concurrent duplicate reservation mismatch")
        require(not any(result.executable for result in duplicates), "Reservation must not authorize execution")
        distinct = await asyncio.gather(*(coordinator.reserve(request.model_copy(update={"request_id": uuid4()}), account, model) for _ in range(2)))
        require(sorted(result.code for result in distinct) == ["FREE_CAPACITY_EXHAUSTED", "RESERVED"], "Concurrent account cap mismatch")
        claims = await asyncio.gather(*(coordinator.transition(request, "claim") for _ in range(2)))
        require(sorted(result.code for result in claims) == ["ALREADY_CLAIMED", "CLAIMED"], "Duplicate claim mismatch")
        require(not any(result.executable for result in claims), "Claim must not authorize execution")
        require((await coordinator.transition(request, "cancel")).code == "AMBIGUOUS", "Post-claim cancellation not conservative")
        require((await coordinator.transition(request, "claim")).code == "INVALID_STATE", "Ambiguous request replayed")
        reconciliation_id = uuid4()
        usage = TokenUsage(3, 2, 5, "zero_reported")
        require((await coordinator.transition(request, "reconcile", usage=usage, reconciliation_id=reconciliation_id)).code == "SETTLED", "Synthetic reconciliation failed")
        require((await coordinator.transition(request, "reconcile", usage=usage, reconciliation_id=reconciliation_id)).code == "ALREADY_SETTLED", "Reconciliation not idempotent")
        account_result = await client.get("/rest/v1/ai_free_accounts", params={"id": f"eq.{account_id}", "select": "quota_used"})
        require(account_result.is_success and account_result.json() == [{"quota_used": 2}], "Account cap changed during lifecycle")
        row = await client.get("/rest/v1/ai_free_quota_reservations", params={"request_id": f"eq.{request.request_id}", "select": "execution_state,input_tokens,output_tokens,total_tokens,cost_status"})
        require(row.is_success and row.json() == [{"execution_state": "settled", "input_tokens": 3, "output_tokens": 2, "total_tokens": 5, "cost_status": "zero_reported"}], "Durable usage record mismatch")
    # Exercise actual caller-authenticated reporting over the same durable rows,
    # without forwarding the synthetic service key into the private API.
    from main import create_app

    public_key = os.environ["SUPABASE_PUBLIC_KEY"]
    async with httpx.AsyncClient(base_url=origin, headers={"apikey": public_key},
                                timeout=10, trust_env=False, follow_redirects=False) as caller:
        session = await caller.post("/auth/v1/token", params={"grant_type": "password"},
                                    json={"email": email, "password": password})
        require(session.is_success, "Synthetic quota owner sign-in failed")
        bearer = {"Authorization": "Bearer " + session.json()["access_token"]}
    os.environ["PYTHON_USAGE_READS_ENABLED"] = "true"
    try:
        async with httpx.AsyncClient(transport=httpx.ASGITransport(app=create_app()),
                                    base_url="http://testserver", timeout=10) as core:
            path = f"/v1/workspaces/{workspace_id}/usage"
            filters = {"from_reserved_at": (now - timedelta(minutes=1)).isoformat(),
                       "to_reserved_at": (datetime.now(UTC) + timedelta(minutes=1)).isoformat(),
                       "limit": 1}
            first = await core.get(path, headers=bearer, params=filters)
            require(first.status_code == 200, "Durable scoped usage HTTP read failed")
            report = first.json()
            require(report["counts"]["total"] == 2 and report["counts"]["settled"] == 1
                    and report["counts"]["reserved"] == 1 and report["quota_limit"] is None
                    and report["settled_usage"] == {"input_tokens": "3", "output_tokens": "2",
                    "total_tokens": "5", "cost_status": "zero_reported"}, "Usage accounting projection mismatch")
            cursor = report["next_cursor"]
            require(cursor is not None and len(report["history"]) == 1, "Usage cursor missing")
            second = await core.get(path, headers=bearer, params={**filters,
                "before_reserved_at": cursor["reserved_at"], "before_id": cursor["id"]})
            require(second.status_code == 200, "Second usage page failed")
            next_report = second.json()
            require(next_report["next_cursor"] is None and len(next_report["history"]) == 1
                    and next_report["history"][0]["request_id"] != report["history"][0]["request_id"],
                    "Usage page repeated a reservation")
            records = report["history"] + next_report["history"]
            require({record["execution_state"] for record in records} == {"reserved", "settled"}
                    and all(record["total_tokens"] is None and record["cost_status"] == "unknown"
                            for record in records if record["execution_state"] == "reserved"),
                    "Unconfirmed reservation reported as settled usage")
    finally:
        os.environ["PYTHON_USAGE_READS_ENABLED"] = "false"
    print("Disposable actual caller-scoped reservation accounting, settlement and keyset pagination passed.")
    print("Disposable PostgreSQL concurrent reservation, claim, cap and usage reconciliation checks passed.")


if __name__ == "__main__":
    asyncio.run(main())
