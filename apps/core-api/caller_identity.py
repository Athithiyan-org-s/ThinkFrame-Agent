"""Bounded caller-scoped Supabase identity and membership reads."""
from uuid import UUID

import httpx
from fastapi import HTTPException

from execution_json import decode_execution_json


async def bounded_get(upstream, path, *, headers, params=None, limit=2 * 1024 * 1024):
    """Read decoded bytes once, preserving status and pagination for domain checks."""
    async with upstream.stream("GET", path, headers=headers, params=params) as response:
        body = bytearray()
        if response.is_success:
            async for chunk in response.aiter_bytes():
                if len(body) + len(chunk) > limit:
                    raise ValueError("Caller response exceeds size limit")
                body.extend(chunk)
        # Do not reapply upstream compression or retain error bodies.
        pagination = {"Content-Range": response.headers.get("Content-Range", "")}
        return httpx.Response(response.status_code, request=response.request, headers=pagination, content=bytes(body))


async def _read(upstream, headers, path, limit, params=None):
    try:
        response = await bounded_get(upstream, path, headers=headers, params=params, limit=limit)
        if response.status_code in (400, 401, 403):
            raise HTTPException(401, "Unauthorized")
        if response.status_code != 200:
            raise HTTPException(503, "Authentication unavailable")
        return decode_execution_json(response.content)
    except httpx.HTTPError:
        raise HTTPException(503, "Authentication unavailable") from None
    except ValueError:
        raise HTTPException(502, "Invalid authentication response") from None


async def authenticated_user(upstream: httpx.AsyncClient, headers: dict[str, str], *, confirmed=False) -> UUID:
    user = await _read(upstream, headers, "/auth/v1/user", 256 * 1024)
    if not isinstance(user, dict) or user.get("is_anonymous", False) is not False:
        raise HTTPException(401, "Unauthorized")
    if confirmed:
        stamp = user.get("email_confirmed_at")
        if not isinstance(stamp, str) or not stamp.strip():
            raise HTTPException(401, "Unauthorized")
    try:
        identity = user.get("id")
        if not isinstance(identity, str) or str(UUID(identity)) != identity:
            raise ValueError
        return UUID(identity)
    except ValueError:
        raise HTTPException(502, "Invalid upstream identity") from None


async def require_active_workspace(upstream, headers, actor: UUID) -> None:
    rows = await _read(upstream, headers, "/rest/v1/workspace_members", 4096, {
        "select": "workspace_id", "user_id": "eq." + str(actor), "status": "eq.active", "limit": "1",
    })
    if not isinstance(rows, list) or len(rows) != 1 or not isinstance(rows[0], dict):
        raise HTTPException(403, "Catalog access denied")
    workspace = rows[0].get("workspace_id")
    try:
        if not isinstance(workspace, str) or str(UUID(workspace)) != workspace:
            raise ValueError
    except ValueError:
        raise HTTPException(403, "Catalog access denied") from None


async def require_workspace_role(upstream, headers, workspace_id, actor, roles):
    """Verify a single current membership before reading or mutating scoped records."""
    try:
        rows = await _read(upstream, headers, "/rest/v1/workspace_members", 4096, {
            "select": "workspace_id,user_id,role,status", "workspace_id": f"eq.{workspace_id}",
            "user_id": f"eq.{actor}", "status": "eq.active", "limit": "2",
        })
    except HTTPException:
        raise HTTPException(403, "Forbidden") from None
    if (not isinstance(rows, list) or len(rows) != 1 or not isinstance(rows[0], dict)
            or rows[0].get("workspace_id") != str(workspace_id)
            or rows[0].get("user_id") != str(actor) or rows[0].get("status") != "active"
            or rows[0].get("role") not in roles):
        raise HTTPException(403, "Forbidden")
