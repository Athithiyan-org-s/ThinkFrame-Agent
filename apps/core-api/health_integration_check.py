"""Synthetic health RPC acceptance against disposable GitHub-hosted Supabase only."""

import asyncio
import os
from datetime import UTC, datetime, timedelta
from uuid import uuid4

import httpx

from provider_health import HealthEvent, HealthScope, health_status, transition_health
from provider_health_store import RPCHealthStore
from quota_integration_check import require, require_disposable_origin


class DisposableHealthRPC:
    def __init__(self, client: httpx.AsyncClient):
        self.client = client

    async def call(self, name: str, parameters: dict[str, object]) -> object:
        require(name in ("read_ai_account_health", "compare_and_swap_ai_account_health"), "Unexpected health RPC")
        response = await self.client.post("/rest/v1/rpc/" + name, json=parameters)
        require(response.is_success, "Health RPC failed")
        return response.json()


async def main():
    origin = os.environ["SUPABASE_URL"]
    require_disposable_origin(origin)
    key = os.environ["CORE_TEST_SERVICE_KEY"]
    headers = {"apikey": key, "Authorization": "Bearer " + key}
    scope = HealthScope(provider_id="openrouter", account_id=uuid4())
    credential = uuid4()
    now = datetime.now(UTC) - timedelta(seconds=2)
    async with httpx.AsyncClient(base_url=origin, headers=headers, timeout=10, trust_env=False, follow_redirects=False) as client:
        response = await client.post("/rest/v1/ai_free_accounts", json={
            "id": str(scope.account_id), "provider_id": scope.provider_id,
            "credential_id": str(credential), "credential_verified_at": now.isoformat(),
            "credential_expires_at": (now + timedelta(hours=1)).isoformat(),
        })
        require(response.is_success, "Synthetic health account creation failed")
        first = transition_health(None, HealthEvent(scope=scope, credential_id=credential, observed_at=now, kind="healthy"), now=now)
        store = RPCHealthStore(DisposableHealthRPC(client))
        require(await store.read(scope) is None, "Unexpected initial health state")
        # Two independent HTTP writes for the initial revision. Exactly one wins.
        results = await asyncio.gather(
            store.compare_and_swap(scope, None, first),
            store.compare_and_swap(scope, None, first),
        )
        require(sorted(results) == [False, True], "Health initial CAS is not atomic")
        require(await store.read(scope) == first, "Health snapshot read differs")
        at = now + timedelta(seconds=1)
        failure = transition_health(first, HealthEvent(scope=scope, credential_id=credential, observed_at=at,
            kind="rate_limited", rate_limit_until=now + timedelta(minutes=10)), now=at)
        require(await store.compare_and_swap(scope, 1, failure), "Health transition failed")
    # A fresh client and adapter must observe the same durable state.
    async with httpx.AsyncClient(base_url=origin, headers=headers, timeout=10, trust_env=False, follow_redirects=False) as restarted:
        read = RPCHealthStore(DisposableHealthRPC(restarted))
        restored = await read.read(scope)
        require(restored == failure and health_status(restored, now=datetime.now(UTC)) == "rate_limited", "Persisted health lost on reconnect")
    print("Disposable health CAS, restart read and cooldown persistence passed")


if __name__ == "__main__":
    asyncio.run(main())
