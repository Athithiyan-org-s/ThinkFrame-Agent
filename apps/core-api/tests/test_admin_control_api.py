"""Focused verification for admin_ssrf and admin_control_api."""

import base64
import json
from uuid import uuid4

import asyncpg
import pytest
from fastapi.testclient import TestClient

from admin_control_api import redact_secrets
from admin_ssrf import SSRFBlockedError, resolve_and_pin_url
from main import app


def _make_jwt(sub: str, aal: str = "aal2") -> str:
    header = base64.urlsafe_b64encode(json.dumps({"alg": "HS256", "typ": "JWT"}).encode()).decode().rstrip("=")
    payload = base64.urlsafe_b64encode(json.dumps({"sub": sub, "role": "authenticated", "aal": aal}).encode()).decode().rstrip("=")
    return f"{header}.{payload}.sig"


def test_ssrf_blocks_private_and_metadata_targets():
    for bad in (
        "http://169.254.169.254/latest/meta-data/",
        "https://127.0.0.1/admin",
        "https://10.0.0.5/internal",
        "https://[::1]/local",
        "http://example.com/non-tls",
        "https://user:pass@example.com/",
        "file:///etc/passwd",
    ):
        with pytest.raises(SSRFBlockedError):
            resolve_and_pin_url(bad)


def test_ssrf_allows_narrow_local_inference_probe():
    pinned = resolve_and_pin_url("http://127.0.0.1:18088/health", allow_local_inference=True)
    assert pinned.pinned_ip == "127.0.0.1"
    assert pinned.port == 18088
    with pytest.raises(SSRFBlockedError):
        resolve_and_pin_url("http://127.0.0.1:5432/", allow_local_inference=True)


def test_recursive_secret_redaction():
    sample = {
        "api_key": "secret-123",
        "nested": [{"Authorization": "Bearer abc.def.ghi", "note": "token AIzaSyDummySecretValue1234567890"}],
        "safe": "hello",
    }
    redacted = redact_secrets(sample)
    assert redacted["api_key"] == "[REDACTED]"
    assert redacted["nested"][0]["Authorization"] == "[REDACTED]"
    assert "AIza" not in redacted["nested"][0]["note"]
    assert redacted["safe"] == "hello"


@pytest.mark.asyncio
async def test_admin_routes_with_isolated_postgres_and_redis():
    dsn = "postgresql://supabase_admin:rehearsal_pass_only@127.0.0.1:56432/postgres"
    uid = uuid4()
    conn = await asyncpg.connect(dsn)
    try:
        await conn.execute(
            "insert into auth.users (id, email, email_confirmed_at) values ($1, $2, now())",
            uid,
            f"admin-{uid}@thinkframe.test",
        )
        await conn.execute(
            "insert into private.admin_role_assignments (user_id, role_key, assigned_by) values ($1, 'super_admin', $1)",
            uid,
        )
    finally:
        await conn.close()

    client = TestClient(app)

    # AAL1 must be rejected
    aal1_headers = {"Authorization": f"Bearer {_make_jwt(str(uid), aal='aal1')}"}
    assert client.get("/v1/admin/capabilities", headers=aal1_headers).status_code == 403

    # AAL2 must succeed
    headers = {"Authorization": f"Bearer {_make_jwt(str(uid), aal='aal2')}"}
    caps = client.get("/v1/admin/capabilities", headers=headers)
    assert caps.status_code == 200
    assert caps.json()["capabilities"]["ollama_disabled"] is True
    assert caps.json()["capabilities"]["free_local_default"] is True
    assert caps.json()["capabilities"]["paid_providers_optional"] is True

    hw = client.get("/v1/admin/telemetry/hardware", headers=headers)
    assert hw.status_code == 200
    assert hw.json()["cpu_count"] > 0

    infra = client.get("/v1/admin/infrastructure/services", headers=headers)
    assert infra.status_code == 200
    statuses = {s["name"]: s["status"] for s in infra.json()["services"]}
    assert statuses["postgresql"] == "healthy"
    assert statuses["redis"] == "healthy"

    scan = client.post("/v1/admin/local-models/inspect", json={"action": "scan", "context_length": 2048}, headers=headers)
    assert scan.status_code == 200
    assert scan.json()["action"] == "scan"
    assert isinstance(scan.json()["files"], list)

    if scan.json()["files"]:
        first_file = scan.json()["files"][0]["filename"]
        vram = client.post(
            "/v1/admin/local-models/inspect",
            json={"action": "check_vram", "filename": first_file, "context_length": 2048},
            headers=headers,
        )
        assert vram.status_code == 200
        body = vram.json()
        assert body["files"][0]["filename"] == first_file
        assert "estimated_required_mib" in body
        assert "vram_available_mib" in body
        assert "reason" in body

    rotated = client.post("/v1/admin/api-keys/rotate", json={"name": "test-key", "scopes": ["admin.read"]}, headers=headers)
    assert rotated.status_code == 200
    assert rotated.json()["secret"].startswith("tfk_")

    # Verify ordinary user cannot call admin endpoints, but can manage personal BYOK & paid opt-in
    ordinary_uid = uuid4()
    conn = await asyncpg.connect(dsn)
    try:
        await conn.execute(
            "insert into auth.users (id, email, email_confirmed_at) values ($1, $2, now())",
            ordinary_uid,
            f"user-{ordinary_uid}@thinkframe.test",
        )
    finally:
        await conn.close()
    user_headers = {"Authorization": f"Bearer {_make_jwt(str(ordinary_uid), aal='aal2')}"}
    assert client.get("/v1/admin/capabilities", headers=user_headers).status_code == 403

    # Default paid execution must fail closed
    denied = client.post("/v1/providers/authorize", json={"provider_key": "openai", "estimated_cost_usd": 0.05}, headers=user_headers)
    assert denied.status_code == 200
    assert denied.json()["authorized"] is False

    # Opt-in without explicit consent must fail
    no_consent = client.put(
        "/v1/providers/policy",
        json={"default_mode": "hybrid", "paid_enabled": True, "explicit_consent": False, "daily_spend_limit_usd": 1.0, "monthly_spend_limit_usd": 5.0, "allowed_providers": ["openai"]},
        headers=user_headers,
    )
    assert no_consent.status_code == 400

    # Opt-in with explicit consent + budget succeeds and enforces ceiling
    ok_policy = client.put(
        "/v1/providers/policy",
        json={"default_mode": "hybrid", "paid_enabled": True, "explicit_consent": True, "daily_spend_limit_usd": 1.0, "monthly_spend_limit_usd": 5.0, "allowed_providers": ["openai"]},
        headers=user_headers,
    )
    assert ok_policy.status_code == 200
    auth_ok = client.post("/v1/providers/authorize", json={"provider_key": "openai", "estimated_cost_usd": 0.25}, headers=user_headers)
    assert auth_ok.json()["authorized"] is True
    auth_over = client.post("/v1/providers/authorize", json={"provider_key": "openai", "estimated_cost_usd": 2.00}, headers=user_headers)
    assert auth_over.json()["authorized"] is False

    byok = client.post("/v1/providers/byok", json={"provider_key": "openai", "label": "My Key", "api_key": "sk-test-1234567890", "is_paid": True}, headers=user_headers)
    assert byok.status_code == 200
    assert byok.json()["credential"]["secret_last4"] == "7890"

    # Cleanup synthetic test records
    conn = await asyncpg.connect(dsn)
    try:
        await conn.execute("delete from private.provider_byok_credentials where owner_user_id = $1", ordinary_uid)
        await conn.execute("delete from private.provider_routing_policies where scope_type = 'user' and scope_id = $1", str(ordinary_uid))
        await conn.execute("delete from public.audit_events where actor_user_id = $1", uid)
        await conn.execute("delete from private.admin_api_keys where created_by = $1", uid)
        await conn.execute("delete from private.admin_role_assignments where user_id = $1", uid)
    finally:
        await conn.close()
