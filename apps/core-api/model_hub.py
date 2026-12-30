"""Offline/read-only Model Hub queries over existing metadata snapshots.

The caller supplies trusted snapshot readers. This module cannot discover,
refresh, reserve, execute, or access credentials. No route is registered.
"""
import asyncio
import re
from collections.abc import Awaitable, Callable, Mapping
from dataclasses import dataclass
from datetime import UTC, datetime, timedelta
from typing import Literal, Protocol

from pydantic import BaseModel, ConfigDict, Field, ValidationError

from catalog_support import decode_catalog_json
from deepseek_catalog import DEEPSEEK_MODELS, DeepSeekCatalog, DeepSeekModel
from gemini_catalog import GeminiCatalog, GeminiModel
from openrouter_catalog import Modality, OpenRouterCatalog, OpenRouterModel
from provider_catalog import Catalog, CatalogModel, GROQ_MODELS
from provider_contracts import HostedProvider

MAX_BYTES = 8 * 1024 * 1024
MAX_MODELS = 2000
MAX_AGE = timedelta(minutes=15)
PROVIDERS = ("openrouter", "gemini", "groq", "deepseek")
CatalogType = OpenRouterCatalog | GeminiCatalog | Catalog | DeepSeekCatalog
ModelType = OpenRouterModel | GeminiModel | CatalogModel | DeepSeekModel
SnapshotReader = Callable[[], Awaitable[bytes]]


class ModelHubError(Exception):
    def __init__(self, code: str):
        self.code = code
        super().__init__(code)


class TrustedRegistryRPC(Protocol):
    """Fixed server-side read RPC; transport and authorization are injected."""
    async def call(self, name: str, parameters: dict[str, object]) -> bytes: ...


class RegistrySnapshotReader:
    def __init__(self, rpc: TrustedRegistryRPC, provider: HostedProvider = "openrouter"):
        if provider not in PROVIDERS:
            raise ValueError("Invalid registry provider")
        self._rpc = rpc
        self._provider = provider

    async def __call__(self) -> bytes:
        if self._provider == "openrouter":
            return await self._rpc.call("read_ai_catalog_snapshot", {})
        return await self._rpc.call("read_ai_direct_catalog_snapshot", {"p_provider_id": self._provider})


class ModelQuery(BaseModel):
    model_config = ConfigDict(strict=True, frozen=True, extra="forbid")
    provider: HostedProvider | None = None
    search: str = Field(default="", max_length=160)
    input_modality: Modality | None = None
    output_modality: Modality | None = None
    candidates_only: bool = False
    offset: int = Field(default=0, ge=0, le=MAX_MODELS * len(PROVIDERS))
    limit: int = Field(default=25, ge=1, le=100)


@dataclass(frozen=True, slots=True)
class ModelEntry:
    metadata: ModelType
    availability: Literal["unknown"] = "unknown"
    executable: Literal[False] = False


@dataclass(frozen=True, slots=True)
class CatalogSource:
    provider: HostedProvider
    discovered_at: str


@dataclass(frozen=True, slots=True)
class ModelPage:
    models: tuple[ModelEntry, ...]
    sources: tuple[CatalogSource, ...]
    total_discovered: int
    zero_price_candidates: int
    matching: int
    offset: int
    limit: int
    verified_hosted_free: Literal[0] = 0
    inference_enabled: Literal[False] = False


def _timestamp(value: str) -> datetime:
    timestamp = datetime.fromisoformat(value)
    if timestamp.tzinfo is None or timestamp.utcoffset() is None:
        raise ValueError("Invalid timestamp")
    return timestamp


def _decode(provider: HostedProvider, body: bytes, now: datetime) -> CatalogType:
    if type(body) is not bytes or not body or len(body) > MAX_BYTES:
        raise ModelHubError("MODEL_HUB_INVALID_SNAPSHOT")
    catalog_cls = {"openrouter": OpenRouterCatalog, "gemini": GeminiCatalog, "groq": Catalog, "deepseek": DeepSeekCatalog}[provider]
    model_cls = {"openrouter": OpenRouterModel, "gemini": GeminiModel, "groq": CatalogModel, "deepseek": DeepSeekModel}[provider]
    try:
        raw = decode_catalog_json(body)
        if not isinstance(raw, dict) or set(raw) != set(catalog_cls.model_fields):
            raise ValueError("Unexpected snapshot fields")
        models = raw.get("models")
        if not isinstance(models, list) or len(models) > MAX_MODELS:
            raise ValueError("Model count")
        if type(raw.get("totalDiscovered")) is not int or raw["totalDiscovered"] != len(models):
            raise ValueError("Model count")
        if type(raw.get("verifiedHostedFree")) is not int or raw["verifiedHostedFree"] != 0:
            raise ValueError("Entitlement")
        if type(raw.get("zeroPriceCandidates")) is not int:
            raise ValueError("Candidate count")
        if provider != "openrouter" and raw.get("providerId") != provider:
            raise ValueError("Provider identity")
        seen: set[str] = set()
        for record in models:
            if not isinstance(record, dict) or set(record) != set(model_cls.model_fields):
                raise ValueError("Unexpected model fields")
            if record.get("providerId") != provider or record.get("freeEligible") is not False:
                raise ValueError("Provider identity or entitlement")
            if type(record.get("catalogZeroPriceCandidate")) is not bool:
                raise ValueError("Candidate flag")
            if any(record.get(key) != "unknown" for key in ("verificationStatus", "commercialUse", "paymentMethodRequired")):
                raise ValueError("Unverified metadata")
            model_id, name = record.get("providerModelId"), record.get("displayName")
            if (not isinstance(model_id, str) or not 1 <= len(model_id) <= 200
                    or "://" in model_id or not re.fullmatch(r"[a-zA-Z0-9._:/-]+", model_id) or model_id in seen
                    or not isinstance(name, str) or not 1 <= len(name.strip()) <= 200
                    or len(name) > 200):
                raise ValueError("Model identity")
            seen.add(model_id)
            if provider != "openrouter" and (record["catalogZeroPriceCandidate"] or record["inputModalities"] or record["outputModalities"]):
                raise ValueError("Unsupported direct-provider claim")
            if provider == "groq" and (record["evidenceUrl"] != GROQ_MODELS or record["reportedMethods"]):
                raise ValueError("Unsupported Groq metadata")
            if provider == "deepseek" and (record["evidenceUrl"] != DEEPSEEK_MODELS or record["reportedMethods"] or record.get("inputTokenLimit") is not None):
                raise ValueError("Unsupported DeepSeek metadata")
            if record["catalogZeroPriceCandidate"] and (
                record["accessClass"] != "unknown" or not model_id.endswith(":free")
                or "text" not in record["inputModalities"] or "text" not in record["outputModalities"]
            ):
                raise ValueError("Unsupported zero-price claim")
            for field in ("contextWindow", "inputTokenLimit", "outputTokenLimit"):
                value = record.get(field)
                if value is not None and (type(value) is not int or not 1 <= value <= 2**53 - 1):
                    raise ValueError("Invalid token limit")
        catalog = catalog_cls.model_validate_json(body, strict=True)
        discovered = _timestamp(catalog.discoveredAt)
        if any(_timestamp(model.discoveredAt) != discovered for model in catalog.models):
            raise ValueError("Snapshot timestamp mismatch")
        if catalog.zeroPriceCandidates != sum(model.catalogZeroPriceCandidate for model in catalog.models):
            raise ValueError("Candidate count")
    except (ValueError, TypeError, KeyError, OverflowError, RecursionError, ValidationError):
        raise ModelHubError("MODEL_HUB_INVALID_SNAPSHOT") from None
    if not now - MAX_AGE <= discovered <= now:
        raise ModelHubError("MODEL_HUB_STALE")
    return catalog


class ModelHub:
    def __init__(self, readers: Mapping[HostedProvider, SnapshotReader], *, clock: Callable[[], datetime] | None = None):
        if not readers or any(provider not in PROVIDERS for provider in readers):
            raise ValueError("Invalid snapshot readers")
        self._readers = dict(readers)
        self._clock = clock or (lambda: datetime.now(UTC))

    async def _catalogs(self, provider: HostedProvider | None) -> list[tuple[HostedProvider, CatalogType]]:
        selected = (provider,) if provider is not None else tuple(sorted(self._readers))
        if any(item not in self._readers for item in selected):
            raise ModelHubError("MODEL_HUB_PROVIDER_UNAVAILABLE")
        # An absent/failed source is never silently omitted, retried or refreshed.
        try:
            async with asyncio.timeout(5):
                payloads = [(item, await self._readers[item]()) for item in selected]
        except ModelHubError:
            raise
        except Exception:
            raise ModelHubError("MODEL_HUB_UNAVAILABLE") from None
        now = self._clock()
        if now.tzinfo is None or now.utcoffset() is None:
            raise ModelHubError("MODEL_HUB_UNAVAILABLE")
        return [(item, _decode(item, body, now)) for item, body in payloads]

    async def query(self, query: ModelQuery) -> ModelPage:
        catalogs = await self._catalogs(query.provider)
        models = sorted(
            (model for _, catalog in catalogs for model in catalog.models),
            key=lambda model: (model.providerId, model.providerModelId),
        )
        search = query.search.strip().casefold()
        matching = [
            model for model in models
            if (not search or search in model.displayName.casefold() or search in model.providerModelId.casefold())
            and (query.input_modality is None or query.input_modality in model.inputModalities)
            and (query.output_modality is None or query.output_modality in model.outputModalities)
            and (not query.candidates_only or model.catalogZeroPriceCandidate)
        ]
        return ModelPage(
            models=tuple(ModelEntry(model) for model in matching[query.offset:query.offset + query.limit]),
            sources=tuple(CatalogSource(provider, catalog.discoveredAt) for provider, catalog in catalogs),
            total_discovered=len(models),
            zero_price_candidates=sum(model.catalogZeroPriceCandidate for model in models),
            matching=len(matching), offset=query.offset, limit=query.limit,
        )

    async def detail(self, provider: HostedProvider, model_id: str) -> ModelEntry:
        if (provider not in PROVIDERS or not isinstance(model_id, str) or not 1 <= len(model_id) <= 200
                or "://" in model_id or not re.fullmatch(r"[a-zA-Z0-9._:/-]+", model_id)):
            raise ModelHubError("MODEL_HUB_INVALID_QUERY")
        catalogs = await self._catalogs(provider)
        for _, catalog in catalogs:
            for model in catalog.models:
                if model.providerModelId == model_id:
                    return ModelEntry(model)
        raise ModelHubError("MODEL_HUB_NOT_FOUND")
