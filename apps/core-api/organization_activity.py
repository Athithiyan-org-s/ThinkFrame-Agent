"""Organization-scoped audit aggregation with caller JWT and existing RLS."""

import re
from datetime import timedelta
from uuid import UUID

import httpx
from fastapi import HTTPException
from pydantic import TypeAdapter

from workspaces import (
    ActivityEvent,
    ActivityPage,
    activity_time,
    read_workspaces,
    single_row,
    validated_activity_page,
    workspace_uuid,
)

MAX_WORKSPACES = 100
MAX_RANGE = timedelta(days=31)
INVALID = "Invalid organization activity filters"


async def authorized_scope(upstream: httpx.AsyncClient, headers: dict[str, str],
                           user_id: UUID, organization_id: UUID, selected: UUID | None) -> set[UUID]:
    memberships = (await read_workspaces(upstream, headers, user_id)).workspaces
    allowed = {
        row.workspace_id for row in memberships
        if row.role in ("owner", "admin") and row.workspaces is not None
        and row.workspaces.kind == "organization" and row.workspaces.organization_id == organization_id
    }
    if selected is not None:
        if selected not in allowed:
            raise HTTPException(403, "Forbidden")
        return {selected}
    if not allowed:
        raise HTTPException(403, "Forbidden")
    if len(allowed) > MAX_WORKSPACES:
        raise HTTPException(400, "Select a workspace to narrow organization activity")
    return allowed


async def read_organization_activity(
    upstream: httpx.AsyncClient, headers: dict[str, str], user_id: UUID,
    organization_id: UUID, from_created_at: str, to_created_at: str, limit: int,
    selected: UUID | None = None, category: str | None = None,
    before_created_at: str | None = None, before_id: str | None = None,
) -> ActivityPage:
    if not 1 <= limit <= 100 or (before_created_at is None) != (before_id is None):
        raise HTTPException(400, INVALID)
    if category is not None and not re.fullmatch(r"[a-z][a-z0-9]{0,31}", category):
        raise HTTPException(400, INVALID)
    cursor = None
    try:
        start = activity_time(from_created_at)
        end = activity_time(to_created_at)
        if not timedelta(0) < end - start <= MAX_RANGE:
            raise ValueError("Invalid date range")
        if before_created_at is not None and before_id is not None:
            time = activity_time(before_created_at)
            if not start <= time < end:
                raise ValueError("Cursor outside range")
            cursor = (time, workspace_uuid(before_id, 400, INVALID))
    except ValueError:
        raise HTTPException(400, INVALID) from None

    scope = await authorized_scope(upstream, headers, user_id, organization_id, selected)
    result = await upstream.get("/rest/v1/organizations", headers=headers, params={
        "select": "id", "id": f"eq.{organization_id}", "limit": "2",
    })
    row = single_row(result, 403, "Forbidden")
    if row is None:
        raise HTTPException(403, "Forbidden")
    if row != {"id": str(organization_id)}:
        raise ValueError("Organization identity mismatch")

    # Only UUIDs from the caller's current membership list enter this filter.
    # RLS still independently authorizes every selected audit record.
    identifiers = ",".join(str(identifier) for identifier in sorted(scope))
    params = {
        "select": "id,actor_user_id,workspace_id,event_type,created_at",
        "workspace_id": f"in.({identifiers})",
        "and": f"(created_at.gte.{start.isoformat()},created_at.lt.{end.isoformat()})",
        "order": "created_at.desc,id.desc",
        "limit": str(limit + 1),
    }
    if category is not None:
        params["event_type"] = f"like.{category}.*"
    if cursor is not None:
        time = cursor[0].isoformat()
        params["or"] = f"(created_at.lt.{time},and(created_at.eq.{time},id.lt.{cursor[1]}))"
    result = await upstream.get("/rest/v1/audit_events", headers=headers, params=params)
    result.raise_for_status()
    rows = TypeAdapter(list[ActivityEvent]).validate_python(result.json())
    page = validated_activity_page(rows, scope, limit, cursor)
    for event in rows:
        if not start <= activity_time(event.created_at) < end:
            raise ValueError("Activity outside requested time range")
        if category is not None and not event.event_type.startswith(category + "."):
            raise ValueError("Activity outside requested category")
    if await authorized_scope(upstream, headers, user_id, organization_id, selected) != scope:
        raise HTTPException(403, "Forbidden")
    return page
