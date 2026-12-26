"""Operator-only publication of legacy read-only catalog snapshots.

Discovery stays in the existing private Python core. This process has no
provider keys or inference transport. It stores only validated metadata
through the existing service-only snapshot RPCs.
"""

import asyncio
import os
from datetime import UTC, datetime
from urllib.parse import urlsplit
from uuid import UUID

import httpx

from model_hub import MAX_BYTES, ModelHubError, _decode
from provider_contracts import HostedProvider

PATHS = {
    "openrouter": "/v1/internal/catalog/openrouter",
    "gemini": "/v1/internal/catalog/gemini",
    "groq": "/v1/internal/catalog/groq",
    "deepseek": "/v1/internal/catalog/deepseek",
}


class CatalogPublicationError(Exception):
    def __init__(self, code: str, status: int = 503):
        super().__init__(code)
        self.code = code
        self.status = status


def core_origin() -> str:
    origin = os.getenv("PYTHON_CATALOG_CORE_URL", "").rstrip("/")
    try:
        url = urlsplit(origin)
        _ = url.port
        if (not url.hostname or url.username or url.password or url.path or url.query or url.fragment
                or not (url.scheme == "https" or
                        (url.scheme == "http" and url.hostname in {"localhost", "127.0.0.1", "::1"}))):
            raise ValueError
    except ValueError:
        raise CatalogPublicationError("CATALOG_UNAVAILABLE") from None
    return origin


async def read_discovery(provider: HostedProvider, secret: str):
    try:
        async with asyncio.timeout(20), httpx.AsyncClient(
            base_url=core_origin(), timeout=16, trust_env=False, follow_redirects=False,
        ) as client:
            async with client.stream(
                "GET", PATHS[provider], headers={"Authorization": "Bearer " + secret, "Accept": "application/json"},
            ) as response:
                if response.status_code == 429:
                    raise CatalogPublicationError("PROVIDER_RATE_LIMITED", 429)
                if response.status_code != 200:
                    raise CatalogPublicationError("CATALOG_UNAVAILABLE")
                raw = bytearray()
                async for chunk in response.aiter_bytes():
                    if len(raw) + len(chunk) > MAX_BYTES:
                        raise CatalogPublicationError("CATALOG_UNAVAILABLE")
                    raw.extend(chunk)
        return _decode(provider, bytes(raw), datetime.now(UTC))
    except (TimeoutError, httpx.HTTPError, ModelHubError, ValueError, TypeError):
        raise CatalogPublicationError("CATALOG_UNAVAILABLE") from None


async def publish_catalog(db, provider: HostedProvider, secret: str) -> dict:
    catalog = await read_discovery(provider, secret)
    payload = catalog.model_dump(mode="json")
    rpc = "store_ai_catalog_snapshot" if provider == "openrouter" else "store_ai_direct_catalog_snapshot"
    raw = await db.rpc(rpc, {"p_catalog": payload})
    try:
        if not isinstance(raw, str):
            raise ValueError
        identifier = str(UUID(raw))
    except ValueError:
        # Publication might already have committed. Do not retry.
        raise CatalogPublicationError("CATALOG_UNAVAILABLE") from None
    if provider == "openrouter":
        return {
            "status": "published", "snapshotId": identifier,
            "totalDiscovered": catalog.totalDiscovered,
            "zeroPriceCandidates": catalog.zeroPriceCandidates, "verifiedHostedFree": 0,
        }
    return {**payload, "inferenceEnabled": False, "catalogSource": "registry"}
