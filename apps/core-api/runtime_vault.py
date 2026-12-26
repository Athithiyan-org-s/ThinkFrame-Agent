"""Claim-bound Gemini Vault broker; no provider requests or live grant."""

import asyncio
import json
import os
from worker_secret import worker_secret
import re
from collections.abc import Awaitable, Callable
from dataclasses import dataclass, field
from datetime import UTC, datetime, timedelta
from typing import Literal
from urllib.parse import unquote, urlsplit
from uuid import UUID

from pydantic import SecretStr

from provider_contracts import ExecutionRequest

_SQL = "select private.claim_ai_gemini_vault_credential($1::uuid,$2::uuid,$3::uuid,$4::text,$5::uuid,$6::uuid,$7::bigint)"
ClaimQuery = Callable[[UUID, UUID, UUID, str, UUID, UUID, int], Awaitable[object]]


class RuntimeVaultError(Exception):
    def __init__(self, code: str):
        self.code = code
        super().__init__(code)


@dataclass(frozen=True, slots=True)
class ClaimedCredential:
    request_id: UUID
    claimed_until: datetime
    secret: SecretStr = field(repr=False)
    executable: Literal[False] = False


def _connection_options(dsn: str) -> dict:
    parsed = urlsplit(dsn)
    username = unquote(parsed.username or "")
    if (parsed.scheme not in ("postgres", "postgresql") or not parsed.hostname
            or re.fullmatch(r"[a-zA-Z0-9.-]+", parsed.hostname) is None
            or re.fullmatch(r"thinkframe_runtime_login(?:_[a-z0-9_]+)?(?:\.[a-z0-9]+)?", username) is None
            or not parsed.password or parsed.query or parsed.fragment
            or re.fullmatch(r"/[a-zA-Z0-9_-]+", parsed.path) is None):
        raise ValueError("Invalid runtime broker connection")
    return {"host": parsed.hostname, "port": parsed.port or 5432, "user": username,
            "password": unquote(parsed.password), "database": parsed.path[1:],
            "ssl": "verify-full", "timeout": 3, "command_timeout": 3,
            "statement_cache_size": 0, "server_settings": {"application_name": "thinkframe_runtime_broker"}}


async def _claim_sql(request_id, account_id, credential_id, model_id, workspace_id, user_id, ceiling):
    import asyncpg

    if os.getenv("PYTHON_VAULT_RUNTIME_ENABLED") != "true":
        raise RuntimeVaultError("LIVE_EXECUTION_DISABLED")
    connection = await asyncpg.connect(**_connection_options(worker_secret("AI_RUNTIME_BROKER_DSN")))
    try:
        return await connection.fetchval(_SQL, request_id, account_id, credential_id,
                                         model_id, workspace_id, user_id, ceiling)
    finally:
        await connection.close(timeout=1)


class RuntimeVaultBroker:
    """One SQL claim/credential release, bound to the entire scoped reservation.

    A successful response is not permission to dispatch. A timeout or malformed
    response may mean the claim committed: never retry or use a catalog key.
    The production SQL connector has a dedicated default-off configuration.
    """

    def __init__(self, query: ClaimQuery | None = None, *, clock: Callable[[], datetime] = lambda: datetime.now(UTC)):
        self._query = query
        self._clock = clock

    async def claim(self, request: ExecutionRequest, token_ceiling: int) -> ClaimedCredential:
        try:
            request = ExecutionRequest.model_validate(request.model_dump())
        except Exception:
            raise RuntimeVaultError("INVALID_REQUEST") from None
        ref = request.credential
        if (ref is None or request.model.provider_id != "gemini" or ref.provider_id != "gemini"
                or re.fullmatch(r"models/[a-zA-Z0-9._-]+", request.model.model_id) is None
                or type(token_ceiling) is not int or not request.max_output_tokens <= token_ceiling <= 1_000_000):
            raise RuntimeVaultError("INVALID_REQUEST")
        if self._query is None and os.getenv("PYTHON_VAULT_RUNTIME_ENABLED") != "true":
            raise RuntimeVaultError("LIVE_EXECUTION_DISABLED")
        try:
            async with asyncio.timeout(7):
                raw = await (self._query or _claim_sql)(request.request_id, ref.account_id,
                    ref.credential_id, request.model.model_id, request.workspace_id, request.user_id, token_ceiling)
        except Exception:
            raise RuntimeVaultError("CREDENTIAL_CLAIM_OUTCOME_UNKNOWN") from None
        if raw is None:
            raise RuntimeVaultError("CREDENTIAL_CLAIM_DENIED")
        expected = {"request_id": str(request.request_id), "account_id": str(ref.account_id),
                    "credential_id": str(ref.credential_id), "provider_id": "gemini",
                    "model_id": request.model.model_id, "workspace_id": str(request.workspace_id),
                    "user_id": str(request.user_id), "token_ceiling": token_ceiling}
        try:
            if type(raw) is str:
                if len(raw) > 16_384:
                    raise ValueError("Oversize claim response")
                raw = json.loads(raw)
            if type(raw) is not dict or set(raw) != set(expected) | {"claimed_until", "secret"}:
                raise ValueError("Invalid claim response")
            if any(type(raw[k]) is not type(v) or raw[k] != v for k, v in expected.items()):
                raise ValueError("Claim binding mismatch")
            key = raw["secret"]
            until = datetime.fromisoformat(raw["claimed_until"])
            now = self._clock()
            if (type(key) is not str or not 1 <= len(key) <= 4096 or re.fullmatch(r"[!-~]+", key) is None
                    or until.utcoffset() is None or now.utcoffset() is None
                    or not now + timedelta(milliseconds=500) < until <= now + timedelta(seconds=30)):
                raise ValueError("Invalid credential lease")
            return ClaimedCredential(request.request_id, until, SecretStr(key))
        except Exception:
            raise RuntimeVaultError("CREDENTIAL_CLAIM_OUTCOME_UNKNOWN") from None
