import asyncio
from datetime import UTC, datetime

import httpx
import pytest

import openrouter_catalog as catalog

NOW = datetime(2026, 12, 5, tzinfo=UTC)


def model(identifier="example/chat:free", **overrides):
    return {"id": identifier, "name": identifier,
            "architecture": {"input_modalities": ["text"], "output_modalities": ["text"]},
            "context_length": 8192, "pricing": {"prompt": "0", "completion": "0"}, **overrides}


def normalize(*records):
    return catalog.normalize_openrouter_catalog({"data": list(records)}, NOW)


def test_discovery_never_grants_execution():
    result = normalize(model(), model("example/chat"), model("example/paid", pricing={"prompt": "0.1", "completion": "0"}))
    assert result.totalDiscovered == 3
    assert result.zeroPriceCandidates == 1
    assert result.verifiedHostedFree == 0
    candidate = next(entry for entry in result.models if entry.catalogZeroPriceCandidate)
    assert candidate.freeEligible is False and candidate.accessClass == "unknown"
    assert candidate.verificationStatus == "unknown"
    assert next(entry for entry in result.models if entry.providerModelId == "example/paid").accessClass == "paid"
    assert result.model_dump(mode="json")["models"][0]["inputModalities"] == ["text"]


@pytest.mark.parametrize("pricing", [
    {"prompt": "0"}, {"prompt": "-1", "completion": "-1"},
    {"prompt": "", "completion": "0"}, {"prompt": 0, "completion": "0"},
    {"prompt": "0", "completion": "0", "request": "0.01"},
    {"prompt": "0", "completion": "0", "overrides": []},
    {"prompt": "0.000000000001", "completion": "0"},
    {"prompt": "0e0", "completion": "0"},
    {"prompt": "\u0660", "completion": "0"},
])
def test_unknown_and_paid_pricing_not_candidates(pricing):
    result = normalize(model(pricing=pricing))
    assert result.zeroPriceCandidates == 0
    assert result.models[0].freeEligible is False


@pytest.mark.parametrize("expiry", ["2025-01-01", "invalid", "", "2027-01-01T00:00:00", "2026-12-05"])
def test_unverified_or_expired_expiry_not_candidate(expiry):
    assert normalize(model(expiration_date=expiry)).zeroPriceCandidates == 0


def test_future_expiry_and_modalities():
    result = normalize(model(expiration_date="2027-01-01", architecture={"input_modalities": ["text", "text", "video", "unsupported"], "output_modalities": ["text", "embeddings"]}))
    assert result.zeroPriceCandidates == 1
    assert result.models[0].inputModalities == ("text", "video")
    assert result.models[0].outputModalities == ("text", "embeddings")
    assert normalize(model(architecture={"output_modalities": ["image"]})).zeroPriceCandidates == 0


def test_duplicate_and_invalid_records_excluded():
    result = normalize(model(), model(pricing={"prompt": "1", "completion": "1"}), model("https://invalid.example"), model("example/valid:free"), None, model("example/bad", context_length=True))
    assert [entry.providerModelId for entry in result.models] == ["example/valid:free"]


@pytest.mark.parametrize("payload", [None, {"data": None}, {"data": [None] * 2001}])
def test_envelope_bound(payload):
    with pytest.raises(ValueError):
        catalog.normalize_openrouter_catalog(payload, NOW)


def discover(handler):
    return asyncio.run(catalog.discover_openrouter_catalog(httpx.MockTransport(handler)))


def test_fixed_endpoint_without_credentials():
    def handler(request):
        assert request.method == "GET" and str(request.url) == catalog.OPENROUTER_MODELS
        assert "authorization" not in request.headers and "apikey" not in request.headers
        return httpx.Response(200, json={"data": [model()]})
    assert discover(handler).zeroPriceCandidates == 1


@pytest.mark.parametrize("status,code", [(401, "PROVIDER_AUTH_FAILED"), (403, "PROVIDER_AUTH_FAILED"), (429, "PROVIDER_RATE_LIMITED"), (302, "PROVIDER_UNAVAILABLE"), (500, "PROVIDER_UNAVAILABLE")])
def test_sanitized_errors_and_no_redirect(status, code):
    calls = []
    def handler(request):
        calls.append(str(request.url))
        return httpx.Response(status, headers={"Location": "https://unapproved.example"}, text="private-body")
    with pytest.raises(catalog.OpenRouterCatalogError, match=f"^{code}$"):
        discover(handler)
    assert calls == [catalog.OPENROUTER_MODELS]


@pytest.mark.parametrize("body", [b'{"data":[],"data":[]}', b'{"data":[NaN]}', b'\xff', b'{'])
def test_invalid_json_rejected(body):
    with pytest.raises(catalog.OpenRouterCatalogError, match="^PROVIDER_UNAVAILABLE$"):
        discover(lambda _: httpx.Response(200, content=body))


def test_size_and_encoding_bound(monkeypatch):
    monkeypatch.setattr(catalog, "MAX_BODY_BYTES", 4)
    with pytest.raises(catalog.OpenRouterCatalogError, match="^PROVIDER_UNAVAILABLE$"):
        discover(lambda _: httpx.Response(200, json={"data": []}))
    with pytest.raises(catalog.OpenRouterCatalogError, match="^PROVIDER_UNAVAILABLE$"):
        discover(lambda _: httpx.Response(200, headers={"Content-Encoding": "gzip"}, content=b""))


def test_timeout_and_cancellation(monkeypatch):
    async def stalled(_):
        await asyncio.sleep(60)
    async def exercise():
        monkeypatch.setattr(catalog, "TIMEOUT_SECONDS", 0.001)
        with pytest.raises(catalog.OpenRouterCatalogError, match="^PROVIDER_UNAVAILABLE$"):
            await catalog.discover_openrouter_catalog(httpx.MockTransport(stalled))
        monkeypatch.setattr(catalog, "TIMEOUT_SECONDS", 8)
        task = asyncio.create_task(catalog.discover_openrouter_catalog(httpx.MockTransport(stalled)))
        await asyncio.sleep(0)
        task.cancel()
        with pytest.raises(asyncio.CancelledError):
            await task
    asyncio.run(exercise())
