"""Read-only provider catalog transport and strict-free metadata."""

import asyncio
import os
import re
from datetime import UTC, datetime
from typing import Annotated, Literal

import httpx
from fastapi import APIRouter, Header, HTTPException, Request
from pydantic import BaseModel, ConfigDict, Field, TypeAdapter, ValidationError

from catalog_routes import additional_catalog_router, require_catalog_operator, run_catalog_operation
from catalog_support import decode_catalog_json
from catalog_vault import catalog_key
from deepseek_catalog import DeepSeekCatalog, DeepSeekCatalogError, discover_deepseek_catalog
from gemini_catalog import discover_gemini_catalog
from openrouter_catalog import discover_openrouter_catalog
from provider_gateway import DiscoveryRegistry, GatewayError

GROQ_MODELS = "https://api.groq.com/openai/v1/models"
BODY_LIMIT = 8 * 1024 * 1024
TokenCount = Annotated[int, Field(strict=True, gt=0, le=2**53-1)]


class GroqModel(BaseModel):
    model_config = ConfigDict(strict=True)
    id: str = Field(min_length=1, max_length=200, pattern=r"^[a-zA-Z0-9._:/-]+$")
    active: bool = True
    context_window: TokenCount | None = None
    max_completion_tokens: TokenCount | None = None


class CatalogModel(BaseModel):
    providerId: Literal["groq"] = "groq"
    providerModelId: str
    displayName: str
    discoveredAt: str
    evidenceUrl: str = GROQ_MODELS
    inputModalities: list[str] = Field(default_factory=list)
    outputModalities: list[str] = Field(default_factory=list)
    reportedMethods: list[str] = Field(default_factory=list)
    contextWindow: int | None
    inputTokenLimit: None = None
    outputTokenLimit: int | None
    accessClass: Literal["unknown"] = "unknown"
    verificationStatus: Literal["unknown"] = "unknown"
    commercialUse: Literal["unknown"] = "unknown"
    paymentMethodRequired: Literal["unknown"] = "unknown"
    freeEligible: Literal[False] = False
    catalogZeroPriceCandidate: Literal[False] = False


class Catalog(BaseModel):
    providerId: Literal["groq"] = "groq"
    discoveredAt: str
    totalDiscovered: int
    zeroPriceCandidates: Literal[0] = 0
    verifiedHostedFree: Literal[0] = 0
    models: list[CatalogModel]


def normalize_catalog(payload: object, discovered_at: str) -> Catalog:
    if not isinstance(payload, dict):
        raise ValueError("Invalid catalog")
    records = TypeAdapter(Annotated[list[object], Field(max_length=2000)]).validate_python(payload.get("data"))
    unique: dict[str, CatalogModel] = {}
    duplicates = set()
    for record in records:
        try:
            model = GroqModel.model_validate(record)
        except ValidationError:
            continue
        if not model.active:
            continue
        if model.id in unique:
            duplicates.add(model.id)
            continue
        unique[model.id] = CatalogModel(
            providerModelId=model.id, displayName=model.id, discoveredAt=discovered_at,
            contextWindow=model.context_window, outputTokenLimit=model.max_completion_tokens,
        )
    models = [unique[k] for k in sorted(unique.keys() - duplicates)]
    return Catalog(discoveredAt=discovered_at, totalDiscovered=len(models), models=models)


async def discover_groq_catalog(transport: httpx.AsyncBaseTransport | None) -> Catalog:
    key = os.getenv("GROQ_API_KEY", "")
    if not key.strip() or not re.fullmatch(r"[!-~]+", key):
        raise HTTPException(503, "CREDENTIAL_MISSING")

    try:
        async with asyncio.timeout(8), httpx.AsyncClient(
            transport=transport, follow_redirects=False, trust_env=False
        ) as client:
            async with client.stream("GET", GROQ_MODELS, headers={
                "Authorization": "Bearer " + key, "Accept": "application/json", "Accept-Encoding": "identity",
            }) as response:
                if response.status_code in (401, 403):
                    raise HTTPException(503, "PROVIDER_AUTH_FAILED")
                if response.status_code == 429:
                    raise HTTPException(429, "PROVIDER_RATE_LIMITED")
                response.raise_for_status()
                if response.headers.get("Content-Encoding", "identity").lower() != "identity":
                    raise ValueError("Unsupported encoding")
                body = bytearray()
                async for chunk in response.aiter_bytes():
                    if len(body) + len(chunk) > BODY_LIMIT:
                        raise ValueError("Catalog too large")
                    body.extend(chunk)
        timestamp = datetime.now(UTC).isoformat(timespec="milliseconds").replace("+00:00", "Z")
        return normalize_catalog(decode_catalog_json(body), timestamp)
    except (TimeoutError, ValueError, RecursionError, httpx.HTTPError):
        raise HTTPException(503, "PROVIDER_UNAVAILABLE") from None



def catalog_router(transport: httpx.AsyncBaseTransport | None) -> APIRouter:
    router = APIRouter()
    async def gemini():
        return await discover_gemini_catalog(await catalog_key("gemini"), transport)

    async def deepseek():
        return await discover_deepseek_catalog(await catalog_key("deepseek"), transport)

    registry = DiscoveryRegistry({
        "openrouter": lambda: discover_openrouter_catalog(transport),
        "gemini": gemini,
        "deepseek": deepseek,
        "groq": lambda: discover_groq_catalog(transport),
    })

    @router.get("/v1/internal/catalog/groq", response_model=Catalog)
    async def discover(request: Request, authorization: str | None = Header(default=None)):
        if os.getenv("PYTHON_GROQ_DISCOVERY_ENABLED") != "true" or os.getenv("AI_DIRECT_DISCOVERY_ENABLED") != "true":
            raise HTTPException(404, "NOT_FOUND")
        require_catalog_operator(authorization)
        try:
            return await run_catalog_operation(request, lambda: registry.discover("groq"))
        except GatewayError as error:
            raise HTTPException(503, error.code) from None

    @router.get("/v1/internal/catalog/deepseek", response_model=DeepSeekCatalog)
    async def discover_deepseek(request: Request, authorization: str | None = Header(default=None)):
        if os.getenv("PYTHON_DEEPSEEK_DISCOVERY_ENABLED") != "true" or os.getenv("AI_DIRECT_DISCOVERY_ENABLED") != "true":
            raise HTTPException(404, "NOT_FOUND")
        require_catalog_operator(authorization)
        try:
            return await run_catalog_operation(request, lambda: registry.discover("deepseek"))
        except GatewayError as error:
            raise HTTPException(503, error.code) from None
        except DeepSeekCatalogError as error:
            raise HTTPException(429 if error.code == "PROVIDER_RATE_LIMITED" else 503, error.code) from None

    router.include_router(additional_catalog_router(registry))
    return router
