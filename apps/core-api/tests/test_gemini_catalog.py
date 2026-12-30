import asyncio

import httpx
import pytest

import gemini_catalog as catalog


def discover(handler, key="synthetic-gemini"):
    return asyncio.run(catalog.discover_gemini_catalog(key, httpx.MockTransport(handler)))


def test_pagination_deduplication_and_unknown_eligibility():
    calls = []
    def handler(request):
        assert request.method == "GET" and str(request.url.copy_with(query=None)) == catalog.GEMINI_MODELS
        assert request.headers["x-goog-api-key"] == "synthetic-gemini"
        assert "authorization" not in request.headers and "key" not in request.url.params
        assert request.url.params["pageSize"] == "200"
        calls.append(request.url.params.get("pageToken"))
        if len(calls) == 1:
            return httpx.Response(200, json={"models": [{"name": "models/duplicate"}, {"name": "models/example", "inputTokenLimit": 4096, "outputTokenLimit": 512, "supportedGenerationMethods": ["generateContent", "generateContent"]}], "nextPageToken": "opaque/+=token"})
        return httpx.Response(200, json={"models": [{"name": "models/duplicate"}, {"name": "invalid model"}, {"name": "models/bad", "inputTokenLimit": True}]})
    result = discover(handler)
    assert calls == [None, "opaque/+=token"]
    entry, = result.models
    assert result.totalDiscovered == 1 and result.verifiedHostedFree == 0
    assert entry.providerModelId == "models/example" and entry.reportedMethods == ("generateContent",)
    assert entry.inputTokenLimit == 4096 and entry.outputTokenLimit == 512
    assert not entry.freeEligible and not entry.catalogZeroPriceCandidate
    assert entry.model_dump(mode="json")["inputModalities"] == []
    assert entry.model_dump(mode="json")["outputModalities"] == []


@pytest.mark.parametrize("key", ["", " ", "key\nvalue", "x" * 4097])
def test_missing_invalid_credential_never_calls_provider(key):
    with pytest.raises(catalog.GeminiCatalogError, match="^CREDENTIAL_MISSING$"):
        discover(lambda _: pytest.fail("unexpected request"), key)


@pytest.mark.parametrize("status,code", [(401, "PROVIDER_AUTH_FAILED"), (403, "PROVIDER_AUTH_FAILED"), (429, "PROVIDER_RATE_LIMITED"), (302, "PROVIDER_UNAVAILABLE"), (500, "PROVIDER_UNAVAILABLE")])
def test_error_redaction_and_no_redirect(status, code):
    calls = []
    def handler(request):
        calls.append(request.url.host)
        return httpx.Response(status, headers={"Location": "https://unapproved.example"}, text="private-body")
    with pytest.raises(catalog.GeminiCatalogError, match=f"^{code}$"):
        discover(handler)
    assert calls == ["generativelanguage.googleapis.com"]


@pytest.mark.parametrize("payload", [{"models": None}, {"nextPageToken": None}, {"nextPageToken": ""}, {"nextPageToken": "x" * 2049}, {"models": [None] * 2001}])
def test_invalid_page_rejected(payload):
    with pytest.raises(catalog.GeminiCatalogError, match="^PROVIDER_UNAVAILABLE$"):
        discover(lambda _: httpx.Response(200, json=payload))


def test_repeated_token_rejected():
    calls = []
    def handler(request):
        calls.append(request.url.params.get("pageToken"))
        return httpx.Response(200, json={"nextPageToken": "repeat"})
    with pytest.raises(catalog.GeminiCatalogError, match="^PROVIDER_UNAVAILABLE$"):
        discover(handler)
    assert calls == [None, "repeat"]


def test_page_limit(monkeypatch):
    monkeypatch.setattr(catalog, "MAX_PAGES", 2)
    calls = []
    def handler(request):
        calls.append(request)
        return httpx.Response(200, json={"nextPageToken": str(len(calls))})
    with pytest.raises(catalog.GeminiCatalogError, match="^PROVIDER_UNAVAILABLE$"):
        discover(handler)
    assert len(calls) == 2


def test_total_model_limit_across_pages(monkeypatch):
    monkeypatch.setattr(catalog, "MAX_MODELS", 2)
    def handler(request):
        if "pageToken" in request.url.params:
            return httpx.Response(200, json={"models": [None, None]})
        return httpx.Response(200, json={"models": [None], "nextPageToken": "next"})
    with pytest.raises(catalog.GeminiCatalogError, match="^PROVIDER_UNAVAILABLE$"):
        discover(handler)


def test_total_bytes_across_pages(monkeypatch):
    first = b'{"nextPageToken":"next"}'
    second = b'{"models":[]}'
    monkeypatch.setattr(catalog, "MAX_BYTES", len(first) + len(second) - 1)
    def handler(request):
        return httpx.Response(200, content=second if "pageToken" in request.url.params else first)
    with pytest.raises(catalog.GeminiCatalogError, match="^PROVIDER_UNAVAILABLE$"):
        discover(handler)


def test_timeout_and_cancellation(monkeypatch):
    async def stalled(_):
        await asyncio.sleep(60)
    async def exercise():
        monkeypatch.setattr(catalog, "TIMEOUT_SECONDS", 0.001)
        with pytest.raises(catalog.GeminiCatalogError, match="^PROVIDER_UNAVAILABLE$"):
            await catalog.discover_gemini_catalog("synthetic", httpx.MockTransport(stalled))
        monkeypatch.setattr(catalog, "TIMEOUT_SECONDS", 8)
        task = asyncio.create_task(catalog.discover_gemini_catalog("synthetic", httpx.MockTransport(stalled)))
        await asyncio.sleep(0)
        task.cancel()
        with pytest.raises(asyncio.CancelledError):
            await task
    asyncio.run(exercise())
