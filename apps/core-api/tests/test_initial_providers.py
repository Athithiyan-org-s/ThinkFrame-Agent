import asyncio
import json
from datetime import datetime
from uuid import uuid4

import httpx
import pytest
from fastapi import HTTPException
from fastapi.testclient import TestClient
from pydantic import SecretStr

from catalog_vault import catalog_key
from deepseek_catalog import DEEPSEEK_MODELS, DeepSeekCatalogError, discover_deepseek_catalog, normalize_deepseek_catalog
from main import create_app
from model_hub import ModelHub, ModelQuery
from provider_contracts import CredentialReference, ExecutionRequest, Finish, Message, ModelReference, TextDelta
from provider_runtime import RuntimeErrorCode, SyntheticTextTransport, prepare_text

STAMP = "2026-12-06T00:00:00Z"
KEY = "synthetic-only-secret"
OPERATOR = "synthetic-catalog-operator-" + "x" * 32


def payload(count=1):
    return {"object": "list", "data": [
        {"id": f"fixture-{i:04d}", "name": f"Fixture {i}", "context_window": 8192,
         "max_output_tokens": 256, "input_modalities": ["text"], "freeEligible": True}
        for i in range(count)
    ]}


def test_deepseek_metadata_stays_unverified_and_deduplicates():
    body = payload(3)
    body["data"] += [{"id": "fixture-0001"}, {"id": "https://unsafe.example"}, {"id": "invalid space"}]
    catalog = normalize_deepseek_catalog(body, STAMP)
    assert [m.providerModelId for m in catalog.models] == ["fixture-0000", "fixture-0002"]
    assert catalog.verifiedHostedFree == catalog.zeroPriceCandidates == 0
    assert all(m.freeEligible is False and m.inputModalities == () for m in catalog.models)


def test_1000_model_registry_pagination():
    catalog = normalize_deepseek_catalog(payload(1000), STAMP)
    async def read():
        return catalog.model_dump_json().encode()
    async def verify():
        hub = ModelHub({"deepseek": read}, clock=lambda: datetime.fromisoformat(STAMP))
        seen = set()
        for offset in range(0, 1000, 100):
            page = await hub.query(ModelQuery(provider="deepseek", limit=100, offset=offset))
            assert page.total_discovered == page.matching == 1000
            assert page.verified_hosted_free == 0 and not page.inference_enabled
            assert len(page.models) == 100
            seen.update(entry.metadata.providerModelId for entry in page.models)
        assert len(seen) == 1000
        assert (await hub.detail("deepseek", "fixture-0999")).executable is False
    asyncio.run(verify())


def test_fixed_catalog_destination_and_header():
    def handle(request):
        assert str(request.url) == DEEPSEEK_MODELS and request.method == "GET"
        assert request.headers["Authorization"] == "Bearer " + KEY
        return httpx.Response(200, json=payload())
    result = asyncio.run(discover_deepseek_catalog(KEY, httpx.MockTransport(handle)))
    assert result.totalDiscovered == 1 and KEY not in result.model_dump_json()


@pytest.mark.parametrize("status,code", [(301,"PROVIDER_UNAVAILABLE"), (401,"PROVIDER_AUTH_FAILED"), (429,"PROVIDER_RATE_LIMITED"), (500,"PROVIDER_UNAVAILABLE")])
def test_catalog_errors_are_sanitized(status, code):
    transport = httpx.MockTransport(lambda _: httpx.Response(status, text=KEY, headers={"Location":"https://elsewhere.example"}))
    with pytest.raises(DeepSeekCatalogError, match="^" + code + "$"):
        asyncio.run(discover_deepseek_catalog(KEY, transport))


def test_private_catalog_route_denies_before_network(monkeypatch):
    monkeypatch.setenv("AI_DIRECT_DISCOVERY_ENABLED", "true")
    monkeypatch.setenv("PYTHON_DEEPSEEK_DISCOVERY_ENABLED", "false")
    monkeypatch.setenv("AI_CATALOG_REFRESH_SECRET", OPERATOR)
    with TestClient(create_app(httpx.MockTransport(lambda _: pytest.fail("unexpected request")))) as client:
        assert client.get("/v1/internal/catalog/deepseek").status_code == 404
        monkeypatch.setenv("PYTHON_DEEPSEEK_DISCOVERY_ENABLED", "true")
        assert client.get("/v1/internal/catalog/deepseek").status_code == 401


@pytest.mark.parametrize("provider,env", [("gemini","GOOGLE_GENERATIVE_AI_API_KEY"), ("deepseek","DEEPSEEK_API_KEY")])
def test_vault_selection_uses_opaque_server_references(monkeypatch, provider, env):
    account, credential = uuid4(), uuid4()
    monkeypatch.setenv("PYTHON_VAULT_CATALOG_ENABLED", "true")
    monkeypatch.setenv("AI_CATALOG_" + provider.upper() + "_ACCOUNT_ID", str(account))
    monkeypatch.setenv("AI_CATALOG_" + provider.upper() + "_CREDENTIAL_ID", str(credential))
    monkeypatch.setenv(env, "must-not-fallback")
    async def query(a, c, p):
        assert (a,c,p) == (account,credential,provider)
        return KEY
    assert asyncio.run(catalog_key(provider, query)) == KEY
    async def fail(*args):
        raise RuntimeError(KEY)
    with pytest.raises(HTTPException) as error:
        asyncio.run(catalog_key(provider, fail))
    assert error.value.detail == "CREDENTIAL_MISSING"


@pytest.mark.parametrize("value", [None, "", True, "bad\nkey", "x"*4097])
def test_vault_rejects_malformed_secret(monkeypatch, value):
    monkeypatch.setenv("PYTHON_VAULT_CATALOG_ENABLED", "true")
    for field in ("ACCOUNT_ID","CREDENTIAL_ID"):
        monkeypatch.setenv("AI_CATALOG_DEEPSEEK_" + field, str(uuid4()))
    async def query(*args):
        return value
    with pytest.raises(HTTPException, match="CREDENTIAL_MISSING"):
        asyncio.run(catalog_key("deepseek", query))


def request(provider, model):
    return ExecutionRequest(request_id=uuid4(),workspace_id=uuid4(),user_id=uuid4(),
        model=ModelReference(provider_id=provider,model_id=model),
        messages=(Message(role="user",content="synthetic text"),),max_output_tokens=16,
        credential=CredentialReference(account_id=uuid4(),credential_id=uuid4(),provider_id=provider))


@pytest.mark.parametrize("provider,model,body", [
    ("deepseek","deepseek-fixture",b'data: {"choices":[{"delta":{"reasoning_content":"private fixture"},"finish_reason":null}]}\n\ndata: {"choices":[{"delta":{"content":"ok"},"finish_reason":null}]}\n\ndata: {"choices":[{"delta":{},"finish_reason":"stop"}],"usage":{"prompt_tokens":2,"completion_tokens":1,"total_tokens":3}}\n\ndata: [DONE]\n\n'),
    ("gemini","models/fixture",b'data: {"candidates":[{"content":{"parts":[{"text":"ok"}]},"finishReason":"STOP"}],"usageMetadata":{"promptTokenCount":2,"candidatesTokenCount":1,"totalTokenCount":3}}\n\n'),
])
def test_initial_providers_mock_wire_and_unknown_cost(provider,model,body):
    req = request(provider,model)
    prepared = prepare_text(req, SecretStr(KEY))
    def handle(outbound):
        assert outbound.method == "POST" and str(outbound.url) == prepared.url
        assert "synthetic text" in outbound.content.decode()
        return httpx.Response(200,content=body,headers={"Content-Type":"text/event-stream"})
    async def verify():
        events = [event async for event in SyntheticTextTransport(httpx.MockTransport(handle)).stream(req,SecretStr(KEY))]
        assert events[0] == TextDelta("ok") and isinstance(events[-1],Finish)
        assert events[-1].usage.total_tokens == 3 and events[-1].usage.cost_status == "unknown"
        assert "private fixture" not in repr(events)
    asyncio.run(verify())
    assert KEY not in repr(prepared) and KEY not in json.dumps(prepared.body)


def test_deepseek_inference_still_denies_real_transport():
    with pytest.raises(RuntimeErrorCode,match="LIVE_EXECUTION_DISABLED"):
        SyntheticTextTransport(httpx.AsyncHTTPTransport())
