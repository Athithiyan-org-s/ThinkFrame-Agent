"""Private, caller-authorized Model Hub read API. No provider transport."""
import asyncio
from datetime import datetime
from typing import Annotated, Literal, NotRequired, TypedDict

import httpx
from fastapi import HTTPException
from pydantic import BaseModel, ConfigDict, Field, StrictBool, StringConstraints, model_validator

from model_hub import MAX_BYTES, ModelHub, ModelHubError, ModelQuery, ModelType
from provider_contracts import HostedProvider


class HubPage(BaseModel):
    model_config = ConfigDict(extra="forbid", frozen=True)
    provider: HostedProvider
    discoveredAt: str
    totalDiscovered: int
    zeroPriceCandidates: int
    matching: int
    offset: int
    limit: int
    verifiedHostedFree: Literal[0] = 0
    inferenceEnabled: Literal[False] = False
    catalogSource: Literal["registry"] = "registry"
    availability: Literal["unknown"] = "unknown"
    modelHub: Literal[True] = True
    models: tuple[ModelType, ...]
    nextOffset: int | None


class HubDetail(BaseModel):
    model_config = ConfigDict(extra="forbid", frozen=True)
    metadata: ModelType
    availability: Literal["unknown"] = "unknown"
    executable: Literal[False] = False


def registry_hub(upstream: httpx.AsyncClient, headers: dict[str, str], provider: HostedProvider) -> ModelHub:
    # Only the narrow caller-JWT RPC is reachable; no service key or supplied URL.
    async def read() -> bytes:
        async with upstream.stream("POST", "/rest/v1/rpc/read_model_hub_snapshot",
                                   headers=headers, json={"p_provider_id": provider}) as response:
            if response.status_code in (401, 403):
                raise ModelHubError("MODEL_HUB_FORBIDDEN" if response.status_code == 403 else "MODEL_HUB_UNAUTHORIZED")
            if response.status_code != 200:
                raise ModelHubError("MODEL_HUB_UNAVAILABLE")
            data = bytearray()
            async for chunk in response.aiter_bytes():
                if len(data) + len(chunk) > MAX_BYTES:
                    raise ModelHubError("MODEL_HUB_INVALID_SNAPSHOT")
                data.extend(chunk)
        return bytes(data)

    return ModelHub({provider: read})


async def authorize_catalog(upstream: httpx.AsyncClient, headers: dict[str, str]) -> None:
    # The database RPC checks the same current membership and confirmation again.
    async with asyncio.timeout(5):
        response = await upstream.get("/auth/v1/user", headers=headers)
        if response.status_code in (400, 401, 403):
            raise HTTPException(401, "Unauthorized")
        if not response.is_success:
            raise HTTPException(503, "Catalog unavailable")
        user = response.json()
        if not isinstance(user, dict) or not user.get("email_confirmed_at") or user.get("is_anonymous") is True:
            raise HTTPException(401, "Unauthorized")
        membership = await upstream.get("/rest/v1/workspace_members", headers=headers,
                                        params={"select": "workspace_id", "user_id": "eq." + str(user["id"]),
                                                "status": "eq.active", "limit": "1"})
        if not membership.is_success:
            raise HTTPException(503, "Catalog unavailable")
        rows = membership.json()
        if not isinstance(rows, list) or not rows:
            raise HTTPException(403, "Catalog access denied")


async def catalog_page(upstream: httpx.AsyncClient, headers: dict[str, str], query: ModelQuery) -> HubPage:
    if query.provider is None:
        raise HTTPException(400, "Provider required")
    await authorize_catalog(upstream, headers)
    page = await registry_hub(upstream, headers, query.provider).query(query)
    return HubPage(provider=query.provider, discoveredAt=page.sources[0].discovered_at,
                   totalDiscovered=page.total_discovered, zeroPriceCandidates=page.zero_price_candidates,
                   matching=page.matching, offset=page.offset, limit=page.limit,
                   models=tuple(entry.metadata for entry in page.models),
                   nextOffset=page.offset + page.limit if page.offset + page.limit < page.matching else None)


async def catalog_detail(upstream: httpx.AsyncClient, headers: dict[str, str], provider: HostedProvider, model_id: str) -> HubDetail:
    await authorize_catalog(upstream, headers)
    entry = await registry_hub(upstream, headers, provider).detail(provider, model_id)
    return HubDetail(metadata=entry.metadata)


def hub_http_error(error: ModelHubError) -> HTTPException:
    if error.code == "MODEL_HUB_FORBIDDEN":
        return HTTPException(403, "Catalog access denied")
    if error.code == "MODEL_HUB_UNAUTHORIZED":
        return HTTPException(401, "Unauthorized")
    if error.code == "MODEL_HUB_NOT_FOUND":
        return HTTPException(404, "Model not found")
    if error.code == "MODEL_HUB_INVALID_QUERY":
        return HTTPException(400, "Invalid model query")
    return HTTPException(503, "Catalog unavailable")


ModelIdentifier = Annotated[str, StringConstraints(min_length=1, max_length=200, pattern=r"^[a-zA-Z0-9._:/-]+$")]


class PreferenceIdentity(BaseModel):
    model_config = ConfigDict(extra="forbid", frozen=True)
    providerId: HostedProvider
    modelId: ModelIdentifier

    @model_validator(mode="after")
    def reject_url(self):
        if "://" in self.modelId:
            raise ValueError("Invalid model identifier")
        return self


class RecentPreference(PreferenceIdentity):
    viewedAt: datetime


class HubPreferences(BaseModel):
    model_config = ConfigDict(extra="forbid", frozen=True)
    favorites: list[PreferenceIdentity] = Field(max_length=100)
    recent: list[RecentPreference] = Field(max_length=50)

    @model_validator(mode="after")
    def distinct(self):
        for rows in (self.favorites, self.recent):
            if len({(row.providerId, row.modelId) for row in rows}) != len(rows):
                raise ValueError("Duplicate preference")
        return self


class PreferenceCommand(PreferenceIdentity):
    action: Literal["favorite", "view"]
    favorite: StrictBool | None = None

    @model_validator(mode="after")
    def validate_action(self):
        if (self.action == "favorite") != (self.favorite is not None):
            raise ValueError("Invalid preference action")
        return self


class PreferenceBody(TypedDict):
    providerId: HostedProvider
    modelId: str
    action: Literal["favorite", "view"]
    favorite: NotRequired[bool]


async def model_preferences(upstream: httpx.AsyncClient, headers: dict[str, str],
                            command: PreferenceCommand | None = None) -> HubPreferences:
    await authorize_catalog(upstream, headers)
    if command is None:
        path, params = "read_model_hub_preferences", {}
    else:
        path, params = "update_model_hub_preferences", {
            "p_provider_id": command.providerId, "p_model_id": command.modelId,
            "p_action": command.action, "p_favorite": command.favorite,
        }
    async with upstream.stream("POST", "/rest/v1/rpc/" + path, headers=headers, json=params) as response:
        if response.status_code in (401, 403):
            raise HTTPException(response.status_code, "Preferences access denied")
        if response.status_code == 400:
            raise HTTPException(400, "Preference rejected")
        if response.status_code != 200:
            raise HTTPException(503, "Preferences unavailable")
        data = bytearray()
        async for chunk in response.aiter_bytes():
            if len(data) + len(chunk) > 128 * 1024:
                raise HTTPException(502, "Invalid preferences")
            data.extend(chunk)
    return HubPreferences.model_validate_json(bytes(data))
