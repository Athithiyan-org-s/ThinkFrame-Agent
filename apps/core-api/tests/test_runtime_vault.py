import asyncio
import json
from datetime import UTC, datetime, timedelta
from uuid import uuid4

import pytest

from provider_contracts import CredentialReference, ExecutionRequest, Message, ModelReference
from runtime_vault import RuntimeVaultBroker, RuntimeVaultError, _connection_options

NOW = datetime(2026, 12, 6, tzinfo=UTC)
SECRET = "synthetic-runtime-key"


def request(provider="gemini", model="models/fixture"):
    return ExecutionRequest(request_id=uuid4(), workspace_id=uuid4(), user_id=uuid4(),
        model=ModelReference(provider_id=provider, model_id=model),
        credential=CredentialReference(provider_id=provider, account_id=uuid4(), credential_id=uuid4()),
        messages=(Message(role="user", content="synthetic private prompt"),), max_output_tokens=16)


def response(req, **changes):
    return {"request_id": str(req.request_id), "account_id": str(req.credential.account_id),
        "credential_id": str(req.credential.credential_id), "provider_id": "gemini",
        "model_id": req.model.model_id, "workspace_id": str(req.workspace_id), "user_id": str(req.user_id),
        "token_ceiling": 128, "claimed_until": (NOW + timedelta(seconds=20)).isoformat(), "secret": SECRET, **changes}


class Query:
    def __init__(self, raw):
        self.raw = raw
        self.calls = []

    async def __call__(self, *args):
        self.calls.append(args)
        if isinstance(self.raw, Exception):
            raise self.raw
        return self.raw


def test_claim_binding_and_redaction():
    req = request()
    query = Query(json.dumps(response(req)))
    result = asyncio.run(RuntimeVaultBroker(query, clock=lambda: NOW).claim(req, 128))
    assert query.calls == [(req.request_id, req.credential.account_id, req.credential.credential_id,
        req.model.model_id, req.workspace_id, req.user_id, 128)]
    assert result.secret.get_secret_value() == SECRET and not result.executable
    assert result.claimed_until == NOW + timedelta(seconds=20)
    assert SECRET not in repr(result) and "synthetic private prompt" not in repr(query.calls)


@pytest.mark.parametrize("change", [
    {"request_id": str(uuid4())}, {"account_id": str(uuid4())}, {"credential_id": str(uuid4())},
    {"workspace_id": str(uuid4())}, {"user_id": str(uuid4())}, {"model_id": "models/other"},
    {"provider_id": "deepseek"}, {"token_ceiling": "128"}, {"token_ceiling": 129},
    {"secret": "bad\nkey"}, {"secret": None}, {"secret": "x" * 4097},
    {"claimed_until": NOW.isoformat()}, {"claimed_until": (NOW + timedelta(seconds=31)).isoformat()},
    {"claimed_until": "2026-12-06T00:00:20"}, {"extra": SECRET},
])
def test_mismatched_or_expired_response_never_replays(change):
    req = request()
    query = Query(response(req, **change))
    with pytest.raises(RuntimeVaultError, match="^CREDENTIAL_CLAIM_OUTCOME_UNKNOWN$") as error:
        asyncio.run(RuntimeVaultBroker(query, clock=lambda: NOW).claim(req, 128))
    assert SECRET not in str(error.value) and len(query.calls) == 1


@pytest.mark.parametrize("raw,code", [(None, "CREDENTIAL_CLAIM_DENIED"),
    (TimeoutError(SECRET), "CREDENTIAL_CLAIM_OUTCOME_UNKNOWN"), ("not-json", "CREDENTIAL_CLAIM_OUTCOME_UNKNOWN")])
def test_denial_and_uncertainty_are_distinct(raw, code):
    query = Query(raw)
    with pytest.raises(RuntimeVaultError, match="^" + code + "$"):
        asyncio.run(RuntimeVaultBroker(query).claim(request(), 128))
    assert len(query.calls) == 1


@pytest.mark.parametrize("provider,model,ceiling", [("deepseek", "deepseek-fixture", 128),
    ("openrouter", "fixture/a:free", 128), ("gemini", "models/../unsafe", 128),
    ("gemini", "models/fixture", 15), ("gemini", "models/fixture", True),
    ("gemini", "models/fixture", 1_000_001)])
def test_denies_before_sql(provider, model, ceiling):
    query = Query(None)
    with pytest.raises(RuntimeVaultError, match="^INVALID_REQUEST$"):
        asyncio.run(RuntimeVaultBroker(query).claim(request(provider, model), ceiling))
    assert not query.calls


def test_production_connector_is_default_off(monkeypatch):
    monkeypatch.delenv("PYTHON_VAULT_RUNTIME_ENABLED", raising=False)
    monkeypatch.setenv("AI_RUNTIME_BROKER_DSN", "not-a-dsn")
    with pytest.raises(RuntimeVaultError, match="^LIVE_EXECUTION_DISABLED$"):
        asyncio.run(RuntimeVaultBroker().claim(request(), 128))


def test_connection_uses_separate_login_verified_tls_and_no_cache():
    result = _connection_options("postgresql://thinkframe_runtime_login.devref:synthetic%40pw@db.example.test:6543/postgres")
    assert result["ssl"] == "verify-full" and result["statement_cache_size"] == 0
    assert result["port"] == 6543 and result["password"] == "synthetic@pw"
    assert result["user"] == "thinkframe_runtime_login.devref"


@pytest.mark.parametrize("dsn", ["postgresql://postgres:pw@db.example.test/postgres",
    "postgresql://service_role:pw@db.example.test/postgres",
    "postgresql://thinkframe_catalog_login:pw@db.example.test/postgres",
    "postgresql://thinkframe_runtime_login:pw@db.example.test/postgres?sslmode=disable",
    "postgresql://thinkframe_runtime_login:pw@db1,db2/postgres",
    "postgresql://thinkframe_runtime_login@db.example.test/postgres"])
def test_connection_rejects_privileged_or_unsafe_configuration(dsn):
    with pytest.raises(ValueError):
        _connection_options(dsn)
