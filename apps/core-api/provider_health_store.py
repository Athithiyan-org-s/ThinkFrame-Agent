"""Privileged RPC adapter for account health snapshots; no network or keys here."""

import json
from typing import Protocol

from provider_health import AccountHealth, HealthError, HealthScope


class TrustedHealthRPC(Protocol):
    async def call(self, name: str, parameters: dict[str, object]) -> object: ...


_COLUMNS = frozenset({
    "account_id", "provider_id", "credential_id", "revision", "observed_at",
    "last_successful", "failures", "circuit_until", "rate_limit_until",
    "rate_limit_unknown", "review_reason",
})


def _decode(raw: object, scope: HealthScope) -> AccountHealth:
    if type(raw) is not dict or set(raw) != _COLUMNS:
        raise HealthError("HEALTH_SNAPSHOT_INVALID")
    try:
        value = dict(raw)
        value["scope"] = {"account_id": value.pop("account_id"), "provider_id": value.pop("provider_id")}
        state = AccountHealth.model_validate_json(json.dumps(value, allow_nan=False), strict=True)
    except (ValueError, TypeError, OverflowError, RecursionError):
        raise HealthError("HEALTH_SNAPSHOT_INVALID") from None
    if state.scope != scope:
        raise HealthError("HEALTH_SCOPE_MISMATCH")
    return state


class RPCHealthStore:
    """Injected trusted RPC boundary, never a public route or credential resolver."""

    def __init__(self, rpc: TrustedHealthRPC):
        self._rpc = rpc

    async def read(self, scope: HealthScope) -> AccountHealth | None:
        scope = HealthScope.model_validate(scope.model_dump())
        raw = await self._rpc.call("read_ai_account_health", {
            "p_account_id": str(scope.account_id), "p_provider_id": scope.provider_id,
        })
        return None if raw is None else _decode(raw, scope)

    async def compare_and_swap(self, scope: HealthScope, expected_revision: int | None, updated: AccountHealth) -> bool:
        scope = HealthScope.model_validate(scope.model_dump())
        state = AccountHealth.model_validate(updated.model_dump())
        if state.scope != scope:
            raise HealthError("HEALTH_SCOPE_MISMATCH")
        if expected_revision is not None and (type(expected_revision) is not int or not 1 <= expected_revision < 2**53 - 1):
            raise HealthError("HEALTH_REVISION_INVALID")
        expected = expected_revision if expected_revision is not None else 0
        if state.revision != expected + 1:
            raise HealthError("HEALTH_REVISION_INVALID")
        value = state.model_dump(mode="json")
        value.update(value.pop("scope"))
        result = await self._rpc.call("compare_and_swap_ai_account_health", {
            "p_account_id": str(scope.account_id), "p_expected_revision": expected, "p_snapshot": value,
        })
        if type(result) is str and result in ("SAVED", "CONFLICT"):
            return result == "SAVED"
        raise HealthError("HEALTH_WRITE_OUTCOME_UNKNOWN")
