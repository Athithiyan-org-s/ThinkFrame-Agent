"""Bounded read-only DeepSeek discovery; metadata is never free entitlement."""

import asyncio
import re
from datetime import UTC, datetime
from typing import Annotated, Literal

import httpx
from pydantic import BaseModel, ConfigDict, Field, ValidationError

from catalog_support import TokenCount, decode_catalog_json

DEEPSEEK_MODELS = "https://api.deepseek.com/models"
MAX_MODELS = 2000
MAX_BYTES = 8 * 1024 * 1024
ModelId = Annotated[str, Field(min_length=1, max_length=200, pattern=r"^[a-zA-Z0-9._-]+$")]
Name = Annotated[str, Field(min_length=1, max_length=200)]


class DeepSeekCatalogError(Exception):
    def __init__(self, code: str):
        self.code = code
        super().__init__(code)


class _WireModel(BaseModel):
    model_config = ConfigDict(strict=True)
    id: ModelId
    name: Name | None = None
    context_window: TokenCount | None = None
    max_output_tokens: TokenCount | None = None


class _WirePage(BaseModel):
    model_config = ConfigDict(strict=True)
    object: Literal["list"]
    data: list[object] = Field(max_length=MAX_MODELS)


class DeepSeekModel(BaseModel):
    model_config = ConfigDict(strict=True, frozen=True, extra="forbid")
    providerId: Literal["deepseek"] = "deepseek"
    providerModelId: ModelId
    displayName: Name
    discoveredAt: str
    evidenceUrl: Literal["https://api.deepseek.com/models"] = DEEPSEEK_MODELS
    inputModalities: tuple[()] = ()
    outputModalities: tuple[()] = ()
    reportedMethods: tuple[()] = ()
    contextWindow: TokenCount | None
    inputTokenLimit: None = None
    outputTokenLimit: TokenCount | None
    accessClass: Literal["unknown"] = "unknown"
    verificationStatus: Literal["unknown"] = "unknown"
    commercialUse: Literal["unknown"] = "unknown"
    paymentMethodRequired: Literal["unknown"] = "unknown"
    freeEligible: Literal[False] = False
    catalogZeroPriceCandidate: Literal[False] = False


class DeepSeekCatalog(BaseModel):
    model_config = ConfigDict(strict=True, frozen=True, extra="forbid")
    providerId: Literal["deepseek"] = "deepseek"
    discoveredAt: str
    totalDiscovered: int
    zeroPriceCandidates: Literal[0] = 0
    verifiedHostedFree: Literal[0] = 0
    models: tuple[DeepSeekModel, ...]


def normalize_deepseek_catalog(payload: object, timestamp: str) -> DeepSeekCatalog:
    page = _WirePage.model_validate(payload)
    unique: dict[str, DeepSeekModel] = {}
    duplicates: set[str] = set()
    for raw in page.data:
        if not isinstance(raw, dict):
            continue
        try:
            if "name" in raw and isinstance(raw["name"], str):
                raw = {**raw, "name": raw["name"].strip()}
            row = _WireModel.model_validate(raw)
        except ValidationError:
            continue
        if row.id in unique:
            duplicates.add(row.id)
            continue
        unique[row.id] = DeepSeekModel(
            providerModelId=row.id, displayName=row.name or row.id,
            discoveredAt=timestamp, contextWindow=row.context_window,
            outputTokenLimit=row.max_output_tokens,
        )
    models = tuple(unique[key] for key in sorted(unique.keys() - duplicates))
    return DeepSeekCatalog(discoveredAt=timestamp, totalDiscovered=len(models), models=models)


async def discover_deepseek_catalog(key: str, transport: httpx.AsyncBaseTransport | None = None) -> DeepSeekCatalog:
    """Fixed GET endpoint only; no prompts, tools, arbitrary URLs or inference."""
    if type(key) is not str or not 1 <= len(key) <= 4096 or re.fullmatch(r"[!-~]+", key) is None:
        raise DeepSeekCatalogError("CREDENTIAL_MISSING")
    stamp = datetime.now(UTC).isoformat(timespec="milliseconds").replace("+00:00", "Z")
    try:
        async with asyncio.timeout(8), httpx.AsyncClient(
            transport=transport, trust_env=False, follow_redirects=False,
        ) as client:
            async with client.stream("GET", DEEPSEEK_MODELS, headers={
                "Authorization": "Bearer " + key, "Accept": "application/json", "Accept-Encoding": "identity",
            }) as response:
                if response.status_code in (401, 403):
                    raise DeepSeekCatalogError("PROVIDER_AUTH_FAILED")
                if response.status_code == 429:
                    raise DeepSeekCatalogError("PROVIDER_RATE_LIMITED")
                response.raise_for_status()
                if response.headers.get("Content-Encoding", "identity").lower() != "identity":
                    raise ValueError("Unsupported encoding")
                body = bytearray()
                async for chunk in response.aiter_bytes():
                    if len(body) + len(chunk) > MAX_BYTES:
                        raise ValueError("Catalog too large")
                    body.extend(chunk)
        return normalize_deepseek_catalog(decode_catalog_json(body), stamp)
    except (TimeoutError, ValueError, RecursionError, httpx.HTTPError):
        raise DeepSeekCatalogError("PROVIDER_UNAVAILABLE") from None
