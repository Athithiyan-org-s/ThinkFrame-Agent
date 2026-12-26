"""Restricted Vault catalog credential reader, separate from inference authorization."""

import asyncio
import os
import re
from collections.abc import Awaitable, Callable
from urllib.parse import unquote, urlsplit
from uuid import UUID

from fastapi import HTTPException


_CATALOG_SQL = "select private.read_ai_catalog_vault_credential($1::uuid,$2::uuid,$3::text)"
CatalogQuery = Callable[[UUID, UUID, str], Awaitable[object]]


async def _query_catalog_secret(account_id: UUID, credential_id: UUID, provider: str) -> object:
    # This connection must use a dedicated non-admin login granted only the
    # private catalog-reader function. Never use postgres or a service-role key.
    import asyncpg

    dsn = urlsplit(os.environ["AI_CATALOG_BROKER_DSN"])
    if (dsn.scheme not in ("postgres", "postgresql") or not dsn.hostname
            or "," in dsn.hostname or "%" in dsn.hostname or "/" in dsn.hostname
            or not dsn.username or not dsn.password or dsn.query or dsn.fragment
            or not re.fullmatch(r"/[a-zA-Z0-9_-]+", dsn.path)
            or unquote(dsn.username).split(".")[0] in ("postgres", "supabase_admin", "service_role")):
        raise ValueError("Invalid catalog broker connection")
    connection = await asyncpg.connect(
        host=dsn.hostname, port=dsn.port or 5432, user=unquote(dsn.username),
        password=unquote(dsn.password), database=dsn.path[1:], ssl="verify-full",
        timeout=3, command_timeout=3, statement_cache_size=0,
        server_settings={"application_name": "thinkframe_catalog_broker"},
    )
    try:
        return await connection.fetchval(_CATALOG_SQL, account_id, credential_id, provider)
    finally:
        await connection.close(timeout=1)


async def catalog_key(provider: str, query: CatalogQuery | None = None) -> str:
    """Only server-owned provider bindings; no fallback after broker failure."""
    if provider not in ("gemini", "deepseek"):
        raise HTTPException(503, "CREDENTIAL_MISSING")
    try:
        if os.getenv("PYTHON_VAULT_CATALOG_ENABLED") == "true":
            prefix = "AI_CATALOG_" + provider.upper()
            account = UUID(os.environ[prefix + "_ACCOUNT_ID"])
            credential = UUID(os.environ[prefix + "_CREDENTIAL_ID"])
            async with asyncio.timeout(7):
                value = await (query or _query_catalog_secret)(account, credential, provider)
        else:
            # Preserve existing local discovery behavior, not a fallback from Vault.
            env = "GOOGLE_GENERATIVE_AI_API_KEY" if provider == "gemini" else "DEEPSEEK_API_KEY"
            value = os.getenv(env, "")
        if type(value) is not str or not 1 <= len(value) <= 4096 or re.fullmatch(r"[!-~]+", value) is None:
            raise ValueError("Missing catalog credential")
        return value
    except Exception:
        raise HTTPException(503, "CREDENTIAL_MISSING") from None
