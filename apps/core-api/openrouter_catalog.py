"""Read-only OpenRouter discovery candidate. No inference or entitlement."""

import asyncio
import re
from datetime import UTC, datetime
from typing import Annotated, Literal

import httpx
from pydantic import BaseModel, ConfigDict, Field, ValidationError

from catalog_support import TokenCount, decode_catalog_json

OPENROUTER_MODELS = "https://openrouter.ai/api/v1/models"
MAX_BODY_BYTES = 8 * 1024 * 1024
MAX_MODELS = 2000
TIMEOUT_SECONDS = 8
ModelId = Annotated[str, Field(max_length=200, pattern=r"^[a-zA-Z0-9._-]+/[a-zA-Z0-9._:-]+$")]
Modality = Literal["text", "image", "audio", "video", "file", "embeddings", "rerank", "speech", "transcription", "decisions"]
MODALITIES = frozenset(("text", "image", "audio", "video", "file", "embeddings", "rerank", "speech", "transcription", "decisions"))
ErrorCode = Literal["PROVIDER_AUTH_FAILED", "PROVIDER_RATE_LIMITED", "PROVIDER_UNAVAILABLE"]


class OpenRouterCatalogError(Exception):
    def __init__(self, code: ErrorCode):
        self.code = code
        super().__init__(code)


class _Architecture(BaseModel):
    model_config = ConfigDict(strict=True)
    input_modalities: list[str] = Field(default_factory=list, max_length=32)
    output_modalities: list[str] = Field(default_factory=list, max_length=32)


class _UpstreamModel(BaseModel):
    model_config = ConfigDict(strict=True, str_strip_whitespace=False)
    id: ModelId
    name: Annotated[str, Field(min_length=1, max_length=200)]
    architecture: _Architecture = Field(default_factory=_Architecture)
    context_length: TokenCount | None = None
    pricing: dict[str, object] = Field(default_factory=dict)
    expiration_date: str | None = None


class _Envelope(BaseModel):
    model_config = ConfigDict(strict=True)
    data: list[object] = Field(max_length=MAX_MODELS)


class OpenRouterModel(BaseModel):
    model_config = ConfigDict(strict=True, extra="forbid", frozen=True)
    providerId: Literal["openrouter"] = "openrouter"
    providerModelId: ModelId
    displayName: str
    inputModalities: tuple[Modality, ...]
    outputModalities: tuple[Modality, ...]
    contextWindow: TokenCount | None
    accessClass: Literal["paid", "unknown"]
    catalogZeroPriceCandidate: bool
    discoveredAt: str
    evidenceUrl: Literal["https://openrouter.ai/api/v1/models"] = OPENROUTER_MODELS
    verificationStatus: Literal["unknown"] = "unknown"
    freeEligible: Literal[False] = False
    commercialUse: Literal["unknown"] = "unknown"
    paymentMethodRequired: Literal["unknown"] = "unknown"


class OpenRouterCatalog(BaseModel):
    model_config = ConfigDict(strict=True, extra="forbid", frozen=True)
    discoveredAt: str
    totalDiscovered: int
    zeroPriceCandidates: int
    verifiedHostedFree: Literal[0] = 0
    models: tuple[OpenRouterModel, ...]


def _price_status(value: object) -> Literal["zero", "positive", "unknown"]:
    if not isinstance(value, str) or not re.fullmatch(r"[0-9]+(?:\.[0-9]+)?", value):
        return "unknown"
    return "zero" if re.fullmatch(r"0+(?:\.0+)?", value) else "positive"


def _classify_pricing(pricing: dict[str, object]) -> Literal["zero", "paid", "unknown"]:
    statuses = [_price_status(value) for value in pricing.values()]
    if "positive" in statuses:
        return "paid"
    if _price_status(pricing.get("prompt")) == "zero" and _price_status(pricing.get("completion")) == "zero" and all(status == "zero" for status in statuses):
        return "zero"
    return "unknown"


def _modalities(values: list[str]) -> tuple[str, ...]:
    return tuple(dict.fromkeys(value for value in values if value in MODALITIES))


def _active(expiry: str | None, now: datetime) -> bool:
    if expiry is None or expiry == "":
        return expiry is None
    try:
        value = datetime.fromisoformat(expiry)
        if value.tzinfo is None:
            if not re.fullmatch(r"[0-9]{4}-[0-9]{2}-[0-9]{2}", expiry):
                return False
            value = value.replace(tzinfo=UTC)
        return value > now
    except (ValueError, OverflowError):
        return False


def normalize_openrouter_catalog(payload: object, now: datetime) -> OpenRouterCatalog:
    if now.tzinfo is None or now.utcoffset() is None:
        raise ValueError("Catalog timestamp must be timezone aware")
    now = now.astimezone(UTC)
    timestamp = now.isoformat(timespec="milliseconds").replace("+00:00", "Z")
    unique: dict[str, OpenRouterModel] = {}
    duplicates: set[str] = set()
    for record in _Envelope.model_validate(payload).data:
        try:
            if not isinstance(record, dict):
                continue
            name = record.get("name")
            if not isinstance(name, str):
                continue
            model = _UpstreamModel.model_validate({**record, "name": name.strip()})
        except ValidationError:
            continue
        if model.id in unique:
            duplicates.add(model.id)
            continue
        price = _classify_pricing(model.pricing)
        inputs = _modalities(model.architecture.input_modalities)
        outputs = _modalities(model.architecture.output_modalities)
        candidate = model.id.endswith(":free") and price == "zero" and _active(model.expiration_date, now) and "text" in inputs and "text" in outputs
        unique[model.id] = OpenRouterModel(
            providerModelId=model.id, displayName=model.name, inputModalities=inputs,
            outputModalities=outputs, contextWindow=model.context_length,
            accessClass="paid" if price == "paid" else "unknown",
            catalogZeroPriceCandidate=candidate, discoveredAt=timestamp,
        )
    models = tuple(unique[key] for key in sorted(unique.keys() - duplicates))
    return OpenRouterCatalog(discoveredAt=timestamp, totalDiscovered=len(models),
                             zeroPriceCandidates=sum(model.catalogZeroPriceCandidate for model in models), models=models)


async def discover_openrouter_catalog(transport: httpx.AsyncBaseTransport | None = None) -> OpenRouterCatalog:
    """Fetch only the fixed public metadata endpoint, without credentials."""
    try:
        async with asyncio.timeout(TIMEOUT_SECONDS), httpx.AsyncClient(
            transport=transport, follow_redirects=False, trust_env=False,
        ) as client:
            async with client.stream("GET", OPENROUTER_MODELS, headers={
                "Accept": "application/json", "Accept-Encoding": "identity",
            }) as response:
                if response.status_code in (401, 403):
                    raise OpenRouterCatalogError("PROVIDER_AUTH_FAILED")
                if response.status_code == 429:
                    raise OpenRouterCatalogError("PROVIDER_RATE_LIMITED")
                response.raise_for_status()
                if response.headers.get("Content-Encoding", "identity").lower() != "identity":
                    raise ValueError("Unsupported encoding")
                body = bytearray()
                async for chunk in response.aiter_bytes():
                    if len(body) + len(chunk) > MAX_BODY_BYTES:
                        raise ValueError("Catalog too large")
                    body.extend(chunk)
            payload = decode_catalog_json(body)
            return normalize_openrouter_catalog(payload, datetime.now(UTC))
    except (TimeoutError, ValueError, RecursionError, httpx.HTTPError):
        raise OpenRouterCatalogError("PROVIDER_UNAVAILABLE") from None
