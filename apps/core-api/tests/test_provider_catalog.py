import httpx
import pytest
from fastapi.testclient import TestClient

from main import create_app
from provider_catalog import GROQ_MODELS

PATH = "/v1/internal/catalog/groq"
OPERATOR = "test-operator-" + "x" * 32


@pytest.fixture
def configured(monkeypatch):
    monkeypatch.setenv("AI_DIRECT_DISCOVERY_ENABLED", "true")
    monkeypatch.setenv("PYTHON_GROQ_DISCOVERY_ENABLED", "true")
    monkeypatch.setenv("AI_CATALOG_REFRESH_SECRET", OPERATOR)
    monkeypatch.setenv("GROQ_API_KEY", "synthetic-groq")
    return {"Authorization": "Bearer " + OPERATOR}


def test_direct_discovery_requires_private_operator_and_opt_in(configured, monkeypatch):
    with TestClient(create_app(httpx.MockTransport(lambda _: pytest.fail("unexpected outbound request")))) as core:
        assert core.get(PATH).status_code == 401
        assert core.get(PATH, headers={"Authorization": "Bearer tenant-token"}).status_code == 401
        monkeypatch.setenv("PYTHON_GROQ_DISCOVERY_ENABLED", "false")
        assert core.get(PATH, headers=configured).status_code == 404


def test_direct_discovery_preserves_metadata_and_denies_inference(configured):
    def handler(request):
        assert str(request.url) == GROQ_MODELS and request.method == "GET"
        assert request.headers["authorization"] == "Bearer synthetic-groq"
        assert "apikey" not in request.headers
        return httpx.Response(200, json={"data": [
            {"id": "test/model", "context_window": 512}, {"id": "off", "active": False},
            {"id": "duplicate"}, {"id": "duplicate"}, {"id": "invalid space"},
        ]})
    with TestClient(create_app(httpx.MockTransport(handler))) as core:
        response = core.get(PATH, headers=configured)
    assert response.status_code == 200
    catalog = response.json()
    assert catalog["totalDiscovered"] == 1 and catalog["verifiedHostedFree"] == 0
    model, = catalog["models"]
    assert model["providerModelId"] == "test/model" and model["contextWindow"] == 512
    assert model["freeEligible"] is False and not model["catalogZeroPriceCandidate"]
    assert model["accessClass"] == "unknown"


@pytest.mark.parametrize("status,expected", [(429, 429), (302, 503), (401, 503), (500, 503)])
def test_direct_errors_are_bounded_and_sanitized(configured, status, expected):
    def handler(request):
        return httpx.Response(status, headers={"Location": "https://elsewhere.example"}, text="private-body")
    with TestClient(create_app(httpx.MockTransport(handler))) as core:
        response = core.get(PATH, headers=configured)
    assert response.status_code == expected and "private-body" not in response.text


def test_direct_response_size_bound(configured, monkeypatch):
    monkeypatch.setattr("provider_catalog.BODY_LIMIT", 8)
    with TestClient(create_app(httpx.MockTransport(lambda _: httpx.Response(200, json={"data": []})))) as core:
        assert core.get(PATH, headers=configured).status_code == 503
