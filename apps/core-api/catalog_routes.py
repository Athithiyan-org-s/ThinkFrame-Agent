"""Private operator-only, opt-in discovery routes. No inference transport."""

import asyncio
import hashlib
import hmac
import os
from collections.abc import Awaitable, Callable
from typing import TypeVar

from fastapi import APIRouter, Header, HTTPException, Request

from gemini_catalog import GeminiCatalog, GeminiCatalogError
from openrouter_catalog import OpenRouterCatalog, OpenRouterCatalogError
from provider_gateway import DiscoveryRegistry, GatewayError


def require_catalog_operator(authorization: str | None) -> None:
    secret = os.getenv("AI_CATALOG_REFRESH_SECRET", "")
    if not 32 <= len(secret) <= 1017 or not authorization or len(authorization) > 1024:
        raise HTTPException(401, "UNAUTHORIZED")

    def digest(value: str) -> bytes:
        return hashlib.sha256(value.encode()).digest()

    if not hmac.compare_digest(digest(authorization), digest("Bearer " + secret)):
        raise HTTPException(401, "UNAUTHORIZED")


T = TypeVar("T")


async def run_catalog_operation(request: Request, operation: Callable[[], Awaitable[T]]) -> T:
    """Cancel the bounded upstream operation if its private caller disconnects."""

    async def execute() -> T:
        return await operation()

    stopping = False

    async def disconnected() -> None:
        # A middleware receive can finish with an http.request message
        # while handling cancellation. Never start another receive then:
        # it may wait for the very response that is draining this watcher.
        while not stopping:
            message = await request.receive()
            if message["type"] == "http.disconnect":
                return

    work = asyncio.create_task(execute())
    watch = asyncio.create_task(disconnected())
    try:
        done, _ = await asyncio.wait((work, watch), return_when=asyncio.FIRST_COMPLETED)
        if work in done:
            return work.result()
        watch.result()
        raise HTTPException(499, "PROVIDER_CANCELLED")
    finally:
        stopping = True
        for task in (work, watch):
            if not task.done():
                task.cancel()
        await asyncio.gather(work, watch, return_exceptions=True)


def additional_catalog_router(registry: DiscoveryRegistry) -> APIRouter:
    router = APIRouter()

    @router.get("/v1/internal/catalog/openrouter", response_model=OpenRouterCatalog)
    async def discover_openrouter(request: Request, authorization: str | None = Header(default=None)):
        if os.getenv("PYTHON_OPENROUTER_DISCOVERY_ENABLED") != "true":
            raise HTTPException(404, "NOT_FOUND")
        require_catalog_operator(authorization)
        try:
            return await run_catalog_operation(request, lambda: registry.discover("openrouter"))
        except GatewayError as error:
            raise HTTPException(503, error.code) from None
        except OpenRouterCatalogError as error:
            raise HTTPException(429 if error.code == "PROVIDER_RATE_LIMITED" else 503, error.code) from None

    @router.get("/v1/internal/catalog/gemini", response_model=GeminiCatalog)
    async def discover_gemini(request: Request, authorization: str | None = Header(default=None)):
        if os.getenv("PYTHON_GEMINI_DISCOVERY_ENABLED") != "true" or os.getenv("AI_DIRECT_DISCOVERY_ENABLED") != "true":
            raise HTTPException(404, "NOT_FOUND")
        require_catalog_operator(authorization)
        try:
            return await run_catalog_operation(request, lambda: registry.discover("gemini"))
        except GatewayError as error:
            raise HTTPException(503, error.code) from None
        except GeminiCatalogError as error:
            raise HTTPException(429 if error.code == "PROVIDER_RATE_LIMITED" else 503, error.code) from None

    return router
