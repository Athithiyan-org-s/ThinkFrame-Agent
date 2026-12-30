"""Read-only Gemini catalog discovery candidate with bounded pagination."""

import asyncio
import re
from datetime import UTC, datetime
from typing import Annotated, Literal

import httpx
from pydantic import BaseModel, ConfigDict, Field, ValidationError

from catalog_support import TokenCount, decode_catalog_json

GEMINI_MODELS = "https://generativelanguage.googleapis.com/v1beta/models"
MAX_MODELS = 2000
MAX_PAGES = 10
MAX_BYTES = 8 * 1024 * 1024
TIMEOUT_SECONDS = 8
ModelId = Annotated[str, Field(max_length=200, pattern=r"^models/[a-zA-Z0-9._-]+$")]
Method = Annotated[str, Field(min_length=1, max_length=80)]
ErrorCode = Literal["CREDENTIAL_MISSING", "PROVIDER_AUTH_FAILED", "PROVIDER_RATE_LIMITED", "PROVIDER_UNAVAILABLE"]


class GeminiCatalogError(Exception):
    def __init__(self, code: ErrorCode):
        self.code = code
        super().__init__(code)


class _GeminiModel(BaseModel):
    model_config = ConfigDict(strict=True)
    name: ModelId
    displayName: Annotated[str, Field(min_length=1, max_length=200)] | None = None
    inputTokenLimit: TokenCount | None = None
    outputTokenLimit: TokenCount | None = None
    supportedGenerationMethods: list[Method] = Field(default_factory=list, max_length=32)


class _Page(BaseModel):
    model_config = ConfigDict(strict=True)
    models: list[object] = Field(default_factory=list, max_length=MAX_MODELS)
    nextPageToken: Annotated[str, Field(min_length=1, max_length=2048)] | None = None


class GeminiModel(BaseModel):
    model_config = ConfigDict(strict=True, extra="forbid", frozen=True)
    providerId: Literal["gemini"] = "gemini"
    providerModelId: ModelId
    displayName: str
    discoveredAt: str
    evidenceUrl: Literal["https://generativelanguage.googleapis.com/v1beta/models"] = GEMINI_MODELS
    inputModalities: tuple[()] = ()
    outputModalities: tuple[()] = ()
    reportedMethods: tuple[Method, ...]
    contextWindow: None = None
    inputTokenLimit: TokenCount | None
    outputTokenLimit: TokenCount | None
    accessClass: Literal["unknown"] = "unknown"
    verificationStatus: Literal["unknown"] = "unknown"
    commercialUse: Literal["unknown"] = "unknown"
    paymentMethodRequired: Literal["unknown"] = "unknown"
    freeEligible: Literal[False] = False
    catalogZeroPriceCandidate: Literal[False] = False


class GeminiCatalog(BaseModel):
    model_config = ConfigDict(strict=True, extra="forbid", frozen=True)
    providerId: Literal["gemini"] = "gemini"
    discoveredAt: str
    totalDiscovered: int
    zeroPriceCandidates: Literal[0] = 0
    verifiedHostedFree: Literal[0] = 0
    models: tuple[GeminiModel, ...]


async def discover_gemini_catalog(key: str, transport: httpx.AsyncBaseTransport | None = None) -> GeminiCatalog:
    """Accept a server-owned credential only; never send it in URLs."""
    if not isinstance(key, str) or not 1 <= len(key) <= 4096 or not re.fullmatch(r"[!-~]+", key):
        raise GeminiCatalogError("CREDENTIAL_MISSING")
    timestamp = datetime.now(UTC).isoformat(timespec="milliseconds").replace("+00:00", "Z")
    total = 0
    bytes_read = 0
    unique: dict[str, GeminiModel] = {}
    duplicates: set[str] = set()
    tokens: set[str] = set()
    token: str | None = None
    try:
        async with asyncio.timeout(TIMEOUT_SECONDS), httpx.AsyncClient(
            transport=transport, follow_redirects=False, trust_env=False,
        ) as client:
            for _ in range(MAX_PAGES):
                params = {"pageSize": "200"}
                if token is not None:
                    params["pageToken"] = token
                async with client.stream("GET", GEMINI_MODELS, params=params, headers={
                    "Accept": "application/json", "Accept-Encoding": "identity", "x-goog-api-key": key,
                }) as response:
                    if response.status_code in (401, 403):
                        raise GeminiCatalogError("PROVIDER_AUTH_FAILED")
                    if response.status_code == 429:
                        raise GeminiCatalogError("PROVIDER_RATE_LIMITED")
                    response.raise_for_status()
                    if response.headers.get("Content-Encoding", "identity").lower() != "identity":
                        raise ValueError("Unsupported encoding")
                    body = bytearray()
                    async for chunk in response.aiter_bytes():
                        bytes_read += len(chunk)
                        if bytes_read > MAX_BYTES:
                            raise ValueError("Catalog too large")
                        body.extend(chunk)
                payload = decode_catalog_json(body)
                # Explicit null is not a valid next-page token in the existing wire contract.
                if isinstance(payload, dict) and "nextPageToken" in payload and payload["nextPageToken"] is None:
                    raise ValueError("Invalid page token")
                page = _Page.model_validate(payload)
                total += len(page.models)
                if total > MAX_MODELS:
                    raise ValueError("Too many models")
                for record in page.models:
                    if not isinstance(record, dict):
                        continue
                    try:
                        if "displayName" in record:
                            if not isinstance(record["displayName"], str):
                                continue
                            record = {**record, "displayName": record["displayName"].strip()}
                        model = _GeminiModel.model_validate(record)
                    except ValidationError:
                        continue
                    if model.name in unique:
                        duplicates.add(model.name)
                        continue
                    unique[model.name] = GeminiModel(
                        providerModelId=model.name, displayName=model.displayName or model.name,
                        discoveredAt=timestamp, inputTokenLimit=model.inputTokenLimit,
                        outputTokenLimit=model.outputTokenLimit,
                        reportedMethods=tuple(dict.fromkeys(model.supportedGenerationMethods)),
                    )
                token = page.nextPageToken
                if token is None:
                    models = tuple(unique[item] for item in sorted(unique.keys() - duplicates))
                    return GeminiCatalog(discoveredAt=timestamp, totalDiscovered=len(models), models=models)
                if token in tokens:
                    raise ValueError("Repeated page token")
                tokens.add(token)
            raise ValueError("Too many pages")
    except (TimeoutError, ValueError, RecursionError, httpx.HTTPError):
        raise GeminiCatalogError("PROVIDER_UNAVAILABLE") from None
