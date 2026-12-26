"""Loopback-only synthetic provider server for the real BFF HTTP tests."""

import asyncio
import json
import os
from pathlib import Path
from typing import Literal

import httpx
import uvicorn

from main import create_app

OPERATOR = "synthetic-catalog-operator-secret-only"
ORIGINS = {
    "https://openrouter.ai/api/v1/models": "openrouter",
    "https://generativelanguage.googleapis.com/v1beta/models": "gemini",
    "https://api.groq.com/openai/v1/models": "groq",
}
KEYS = {"gemini": "synthetic-gemini", "groq": "synthetic-groq"}
Scenario = Literal["success", "malformed", "timeout", "rate-limited", "page-loop", "disabled", "missing-keys", "slow"]
FIXTURE = json.loads((Path(__file__).resolve().parents[3] / "packages/contracts/fixtures/provider-catalog.json").read_text())
CASES = {case["provider"]: case for case in FIXTURE["cases"] if case["expected"]["totalDiscovered"] > 0}
state = {"scenario": "success", "calls": {provider: 0 for provider in CASES}, "cancelled": 0}


async def upstream(request: httpx.Request) -> httpx.Response:
    url = str(request.url.copy_with(query=None))
    assert request.method == "GET" and url in ORIGINS, "Unexpected fixture request"
    provider = ORIGINS[url]
    assert OPERATOR not in str(request.headers)
    if provider == "gemini":
        assert request.headers.get("x-goog-api-key") == KEYS[provider]
        assert "authorization" not in request.headers
    elif provider == "groq":
        assert request.headers.get("authorization") == "Bearer " + KEYS[provider]
        assert "x-goog-api-key" not in request.headers
    else:
        assert "authorization" not in request.headers and "x-goog-api-key" not in request.headers
    state["calls"][provider] += 1
    scenario = state["scenario"]
    if scenario == "malformed":
        return httpx.Response(200, content=b"{not-json")
    if scenario == "timeout":
        raise httpx.ReadTimeout("synthetic upstream timeout", request=request)
    if scenario == "rate-limited":
        return httpx.Response(429, text="synthetic private upstream detail")
    if scenario == "slow":
        try:
            await asyncio.sleep(30)
        except asyncio.CancelledError:
            state["cancelled"] += 1
            raise
    if scenario == "page-loop" and provider == "gemini":
        return httpx.Response(200, json={"models": [], "nextPageToken": "same"})
    pages = CASES[provider]["pages"]
    index = 1 if provider == "gemini" and request.url.params.get("pageToken") else 0
    return httpx.Response(200, json=pages[index])


def fixture_app():
    # All core HTTPX clients use a mock transport: no external request can escape.
    app = create_app(httpx.MockTransport(upstream))

    @app.post("/__test/scenario/{scenario}")
    async def select_scenario(scenario: Scenario):
        state.update(scenario=scenario, calls={provider: 0 for provider in CASES}, cancelled=0)
        os.environ["AI_CATALOG_REFRESH_SECRET"] = OPERATOR
        os.environ["AI_DIRECT_DISCOVERY_ENABLED"] = "true"
        for provider in CASES:
            os.environ[f"PYTHON_{provider.upper()}_DISCOVERY_ENABLED"] = "false" if scenario == "disabled" else "true"
        os.environ["GROQ_API_KEY"] = "" if scenario == "missing-keys" else KEYS["groq"]
        os.environ["GOOGLE_GENERATIVE_AI_API_KEY"] = "" if scenario == "missing-keys" else KEYS["gemini"]
        return {"ok": True}

    @app.get("/__test/counts")
    async def counts():
        return state

    return app


if __name__ == "__main__":
    if os.getenv("RUNNER_ENVIRONMENT") != "github-hosted" or os.getenv("CATALOG_HTTP_TEST") != "true":
        raise SystemExit("Refusing to start catalog fixture outside the dedicated hosted test")
    uvicorn.run(fixture_app(), host="127.0.0.1", port=8001, access_log=False, proxy_headers=False)
