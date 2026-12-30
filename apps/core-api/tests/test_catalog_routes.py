"""Exercise actual Python routes with shared synthetic provider contracts."""

import json
from pathlib import Path

import httpx
import pytest
from fastapi import FastAPI
from fastapi.testclient import TestClient

from provider_catalog import catalog_router

FIXTURE = json.loads((Path(__file__).resolve().parents[3] / "packages/contracts/fixtures/provider-catalog.json").read_text())
OPERATOR = "synthetic-catalog-operator-secret-only"
HEADERS = {"Authorization": "Bearer " + OPERATOR}
PROVIDERS = ("openrouter", "gemini", "groq")
ORIGINS = {"openrouter": "openrouter.ai", "gemini": "generativelanguage.googleapis.com", "groq": "api.groq.com"}


def client(handler):
    app = FastAPI()
    app.include_router(catalog_router(httpx.MockTransport(handler)))
    return TestClient(app)


def path(provider):
    return "/v1/internal/catalog/" + provider


@pytest.fixture(autouse=True)
def configure(monkeypatch):
    monkeypatch.setenv("AI_CATALOG_REFRESH_SECRET", OPERATOR)
    monkeypatch.setenv("AI_DIRECT_DISCOVERY_ENABLED", "true")
    monkeypatch.setenv("GOOGLE_GENERATIVE_AI_API_KEY", "synthetic-gemini")
    monkeypatch.setenv("GROQ_API_KEY", "synthetic-groq")
    for provider in PROVIDERS:
        monkeypatch.setenv(f"PYTHON_{provider.upper()}_DISCOVERY_ENABLED", "true")


@pytest.mark.parametrize("case", FIXTURE["cases"], ids=lambda case: case["name"])
def test_shared_wire_contract(case):
    pages = iter(case["pages"])
    provider = case["provider"]
    calls = []

    def handler(request):
        calls.append(request)
        assert request.method == "GET" and request.url.host == ORIGINS[provider]
        assert OPERATOR not in str(request.headers)
        if provider == "gemini":
            assert request.headers["x-goog-api-key"] == "synthetic-gemini"
            assert "authorization" not in request.headers
        elif provider == "groq":
            assert request.headers["authorization"] == "Bearer synthetic-groq"
            assert "x-goog-api-key" not in request.headers
        else:
            assert "authorization" not in request.headers and "x-goog-api-key" not in request.headers
        return httpx.Response(200, json=next(pages))

    with client(handler) as core:
        response = core.get(path(provider), headers=HEADERS)
    assert response.status_code == 200
    actual = response.json()
    for model in actual["models"]:
        assert model["discoveredAt"] == actual["discoveredAt"]
        model["discoveredAt"] = FIXTURE["timestamp"]
    actual["discoveredAt"] = FIXTURE["timestamp"]
    assert actual == case["expected"]
    assert len(calls) == len(case["pages"])


@pytest.mark.parametrize("provider", PROVIDERS)
def test_disabled_and_unauthorized_never_call_provider(provider, monkeypatch):
    with client(lambda _: pytest.fail("Unexpected provider call")) as core:
        assert core.get(path(provider)).status_code == 401
        assert core.get(path(provider), headers={"Authorization": "Bearer user-token"}).status_code == 401
        monkeypatch.setenv(f"PYTHON_{provider.upper()}_DISCOVERY_ENABLED", "false")
        assert core.get(path(provider), headers=HEADERS).status_code == 404


@pytest.mark.parametrize("provider", PROVIDERS)
@pytest.mark.parametrize("status,expected", [(401, 503), (429, 429), (302, 503), (500, 503)])
def test_sanitized_provider_failure(provider, status, expected):
    def handler(request):
        assert request.url.host == ORIGINS[provider]
        return httpx.Response(status, text="private-response", headers={"Location": "https://unapproved.example"})
    with client(handler) as core:
        response = core.get(path(provider), headers=HEADERS)
    assert response.status_code == expected and "private-response" not in response.text


@pytest.mark.parametrize("provider", ("gemini", "groq"))
def test_direct_global_switch_and_missing_key(provider, monkeypatch):
    with client(lambda _: pytest.fail("Unexpected provider call")) as core:
        monkeypatch.setenv("AI_DIRECT_DISCOVERY_ENABLED", "false")
        assert core.get(path(provider), headers=HEADERS).status_code == 404
        monkeypatch.setenv("AI_DIRECT_DISCOVERY_ENABLED", "true")
        monkeypatch.delenv("GOOGLE_GENERATIVE_AI_API_KEY" if provider == "gemini" else "GROQ_API_KEY", raising=False)
        response = core.get(path(provider), headers=HEADERS)
        assert response.status_code == 503 and response.json() == {"detail": "CREDENTIAL_MISSING"}


@pytest.mark.parametrize("provider", PROVIDERS)
def test_invalid_provider_envelope(provider):
    with client(lambda _: httpx.Response(200, json=None)) as core:
        assert core.get(path(provider), headers=HEADERS).status_code == 503


def test_catalog_completion_stops_watcher_even_if_receive_consumes_cancellation():
    import asyncio
    from fastapi import Request
    from catalog_routes import run_catalog_operation

    async def exercise():
        watching = asyncio.Event()
        calls = []

        async def receive():
            calls.append("receive")
            if len(calls) > 1:
                return {"type": "http.disconnect"}
            watching.set()
            try:
                await asyncio.Event().wait()
            except asyncio.CancelledError:
                # A completed body read can win against middleware cancellation.
                return {"type": "http.request", "body": b"", "more_body": False}

        async def discover():
            await watching.wait()
            return "ready"

        async with asyncio.timeout(2):
            assert await run_catalog_operation(Request({"type": "http"}, receive), discover) == "ready"
        assert calls == ["receive"]

    asyncio.run(exercise())


def test_catalog_disconnect_cancels_and_drains_discovery():
    import asyncio
    from fastapi import HTTPException, Request
    from catalog_routes import run_catalog_operation

    async def exercise():
        started, closed = asyncio.Event(), asyncio.Event()

        async def receive():
            await started.wait()
            return {"type": "http.disconnect"}

        async def discover():
            try:
                started.set()
                await asyncio.Event().wait()
            finally:
                closed.set()

        async with asyncio.timeout(2):
            with pytest.raises(HTTPException) as error:
                await run_catalog_operation(Request({"type": "http"}, receive), discover)
        assert error.value.status_code == 499 and closed.is_set()

    asyncio.run(exercise())
