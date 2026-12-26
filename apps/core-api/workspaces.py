"""Read-only workspace contract backed by the caller's Supabase RLS session."""

import re
from datetime import datetime
from typing import Annotated, Literal
from uuid import UUID

import httpx
from fastapi import HTTPException
from pydantic import BaseModel, ConfigDict, Field, TypeAdapter


class Workspace(BaseModel):
    id: UUID
    name: str
    kind: Literal["personal", "organization"]
    organization_id: UUID | None
    created_at: str


class Membership(BaseModel):
    workspace_id: UUID
    role: Literal["owner", "admin", "manager", "member", "viewer"]
    status: Literal["active"]
    workspaces: Workspace | None


class ScopedMembership(Membership):
    user_id: UUID


class WorkspaceResponse(BaseModel):
    workspaces: list[Membership]


async def read_workspaces(
    upstream: httpx.AsyncClient, headers: dict[str, str], user_id: UUID
) -> WorkspaceResponse:
    result = await upstream.get(
        "/rest/v1/workspace_members",
        headers={**headers, "Prefer": "count=exact"},
        params={
            "select": "user_id,workspace_id,role,status,workspaces(id,name,kind,organization_id,created_at)",
            "user_id": f"eq.{user_id}",
            "status": "eq.active",
            "order": "workspace_id.asc",
            "limit": "1000",
        },
    )
    result.raise_for_status()
    rows = TypeAdapter(list[ScopedMembership]).validate_python(result.json())
    # Never silently return a partial list when PostgREST's row limit is hit.
    _, separator, total = result.headers.get("Content-Range", "").rpartition("/")
    if not separator or not total.isascii() or not total.isdecimal() or int(total) != len(rows) or len(rows) > 1000:
        raise ValueError("Incomplete workspace list")
    seen: set[UUID] = set()
    memberships = []
    for row in rows:
        if row.user_id != user_id or row.workspace_id in seen:
            raise ValueError("Invalid workspace scope")
        if row.workspaces is not None and row.workspaces.id != row.workspace_id:
            raise ValueError("Invalid workspace relation")
        seen.add(row.workspace_id)
        memberships.append(Membership.model_validate(row.model_dump(exclude={"user_id"})))
    return WorkspaceResponse(workspaces=memberships)


class WorkspaceDetail(BaseModel):
    id: UUID
    name: str
    kind: Literal["personal", "organization"]
    organization_id: UUID | None
    created_by: UUID
    updated_at: str


class OrganizationSummary(BaseModel):
    id: UUID
    name: str
    slug: str


class WorkspaceDetailResponse(BaseModel):
    workspace: WorkspaceDetail
    organization: OrganizationSummary | None


class MemberSummary(BaseModel):
    id: UUID
    user_id: UUID
    role: Literal["owner", "admin", "manager", "member", "viewer"]
    status: Literal["active", "pending", "suspended", "revoked"]
    joined_at: str | None


class ScopedMemberSummary(MemberSummary):
    workspace_id: UUID


class MembersResponse(BaseModel):
    members: list[MemberSummary]


def workspace_uuid(value: str, status: int, detail: str) -> UUID:
    try:
        parsed = UUID(value)
    except ValueError:
        raise HTTPException(status, detail) from None
    if str(parsed) != value.lower():
        raise HTTPException(status, detail)
    return parsed


def single_row(result: httpx.Response, status: int, detail: str):
    if not result.is_success:
        raise HTTPException(status, detail)
    rows = result.json()
    if not isinstance(rows, list) or len(rows) > 1:
        raise ValueError("Invalid single row")
    return rows[0] if rows else None


async def read_workspace_detail(upstream: httpx.AsyncClient, headers: dict[str, str], workspace_id: UUID) -> WorkspaceDetailResponse:
    # The caller's token and existing workspace/organization RLS determine visibility.
    result = await upstream.get("/rest/v1/workspaces", headers=headers, params={
        "select": "id,name,kind,organization_id,created_by,updated_at",
        "id": f"eq.{workspace_id}", "limit": "2",
    })
    row = single_row(result, 404, "Workspace not found")
    if row is None:
        raise HTTPException(404, "Workspace not found")
    workspace = WorkspaceDetail.model_validate(row)
    if workspace.id != workspace_id:
        raise ValueError("Workspace identity mismatch")
    organization = None
    if workspace.kind == "organization":
        if workspace.organization_id is None:
            raise HTTPException(404, "Organization not found")
        result = await upstream.get("/rest/v1/organizations", headers=headers, params={
            "select": "id,name,slug", "id": f"eq.{workspace.organization_id}", "limit": "2",
        })
        row = single_row(result, 500, "Organization settings unavailable")
        if row is None:
            raise HTTPException(404, "Organization not found")
        organization = OrganizationSummary.model_validate(row)
        if organization.id != workspace.organization_id:
            raise ValueError("Organization identity mismatch")
    elif workspace.organization_id is not None:
        raise ValueError("Unexpected organization")
    return WorkspaceDetailResponse(workspace=workspace, organization=organization)


async def require_workspace_admin(upstream: httpx.AsyncClient, headers: dict[str, str], workspace_id: UUID, user_id: UUID):
    # Match the existing owner/admin-only read contract, in addition to RLS.
    membership = await upstream.get("/rest/v1/workspace_members", headers=headers, params={
        "select": "workspace_id,user_id,role,status", "workspace_id": f"eq.{workspace_id}",
        "user_id": f"eq.{user_id}", "status": "eq.active", "limit": "2",
    })
    actor = single_row(membership, 403, "Forbidden")
    if (not isinstance(actor, dict) or actor.get("workspace_id") != str(workspace_id)
            or actor.get("user_id") != str(user_id) or actor.get("status") != "active"
            or actor.get("role") not in ("owner", "admin")):
        raise HTTPException(403, "Forbidden")


async def read_workspace_members(upstream: httpx.AsyncClient, headers: dict[str, str], workspace_id: UUID, user_id: UUID) -> MembersResponse:
    await require_workspace_admin(upstream, headers, workspace_id, user_id)
    result = await upstream.get("/rest/v1/workspace_members", headers={**headers, "Prefer": "count=exact"}, params={
        "select": "id,workspace_id,user_id,role,status,joined_at", "workspace_id": f"eq.{workspace_id}",
        "limit": "1000", "order": "id.asc",
    })
    if not result.is_success:
        raise HTTPException(500, "Unavailable")
    rows = TypeAdapter(list[ScopedMemberSummary]).validate_python(result.json())
    _, separator, total = result.headers.get("Content-Range", "").rpartition("/")
    if not separator or not total.isascii() or not total.isdecimal() or int(total) != len(rows) or len(rows) > 1000:
        raise ValueError("Incomplete member list")
    ids: set[UUID] = set()
    users: set[UUID] = set()
    still_authorized = False
    members = []
    for row in rows:
        if row.workspace_id != workspace_id or row.id in ids or row.user_id in users:
            raise ValueError("Invalid member scope")
        ids.add(row.id)
        users.add(row.user_id)
        if row.user_id == user_id and row.status == "active" and row.role in ("owner", "admin"):
            still_authorized = True
        members.append(MemberSummary.model_validate(row.model_dump(exclude={"workspace_id"})))
    if not still_authorized:
        raise HTTPException(403, "Forbidden")
    return MembersResponse(members=members)


# Audit metadata can contain invitee addresses and other private details.
# The activity contract intentionally selects and returns only event identity,
# actor identity, scope, type and time. It never reads or mutates metadata.
class ActivityCursor(BaseModel):
    created_at: str
    id: UUID


class ActivityEvent(BaseModel):
    model_config = ConfigDict(extra="forbid")

    id: UUID
    actor_user_id: UUID | None
    workspace_id: UUID
    event_type: Annotated[str, Field(pattern=r"^[a-zA-Z0-9_.:-]{1,128}$")]
    created_at: str


class ActivityPage(BaseModel):
    events: list[ActivityEvent]
    next_cursor: ActivityCursor | None


def activity_time(value: str) -> datetime:
    if not re.fullmatch(r"\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{1,6})?(?:Z|[+-]\d{2}:\d{2})", value):
        raise ValueError("Invalid activity timestamp")
    return datetime.fromisoformat(value)


async def read_workspace_activity(upstream: httpx.AsyncClient, headers: dict[str, str],
                                  workspace_id: UUID, user_id: UUID, limit: int,
                                  before_created_at: str | None, before_id: str | None,
                                  category: str | None = None) -> ActivityPage:
    if category is not None and not re.fullmatch(r"[a-z][a-z0-9]{0,31}", category):
        raise HTTPException(400, "Invalid activity category")
    if not 1 <= limit <= 100 or (before_created_at is None) != (before_id is None):
        raise HTTPException(400, "Invalid activity pagination")
    cursor = None
    if before_created_at is not None and before_id is not None:
        try:
            cursor = (activity_time(before_created_at), workspace_uuid(before_id, 400, "Invalid activity pagination"))
        except ValueError:
            raise HTTPException(400, "Invalid activity pagination") from None
    await require_workspace_admin(upstream, headers, workspace_id, user_id)
    params = {
        "select": "id,actor_user_id,workspace_id,event_type,created_at",
        "workspace_id": f"eq.{workspace_id}",
        "order": "created_at.desc,id.desc",
        "limit": str(limit + 1),
    }
    if category is not None:
        params["event_type"] = f"like.{category}.*"
    if cursor is not None:
        time = cursor[0].isoformat()
        identifier = cursor[1]
        params["or"] = f"(created_at.lt.{time},and(created_at.eq.{time},id.lt.{identifier}))"
    result = await upstream.get("/rest/v1/audit_events", headers=headers, params=params)
    result.raise_for_status()
    rows = TypeAdapter(list[ActivityEvent]).validate_python(result.json())
    if category is not None and any(not event.event_type.startswith(category + ".") for event in rows):
        raise ValueError("Invalid activity category")
    page = validated_activity_page(rows, {workspace_id}, limit, cursor)
    # RLS authorizes the actual select. Rechecking avoids treating a newly
    # revoked membership as a legitimate empty page.
    await require_workspace_admin(upstream, headers, workspace_id, user_id)
    return page


def validated_activity_page(
    rows: list[ActivityEvent], workspace_ids: set[UUID], limit: int,
    cursor: tuple[datetime, UUID] | None,
) -> ActivityPage:
    if len(rows) > limit + 1:
        raise ValueError("Unexpected activity page size")
    seen = set()
    previous = cursor
    for row in rows:
        key = (activity_time(row.created_at), row.id)
        if row.workspace_id not in workspace_ids or row.id in seen or (previous is not None and key >= previous):
            raise ValueError("Invalid activity scope or ordering")
        seen.add(row.id)
        previous = key
    page = rows[:limit]
    next_cursor = ActivityCursor(created_at=page[-1].created_at, id=page[-1].id) if len(rows) > limit else None
    return ActivityPage(events=page, next_cursor=next_cursor)


class ActiveWorkspaceResponse(BaseModel):
    activeWorkspaceId: UUID | None


class ActiveWorkspaceMembership(BaseModel):
    model_config = ConfigDict(extra="forbid")
    workspace_id: UUID
    user_id: UUID
    status: Literal["active"]


async def resolve_active_workspace(
    upstream: httpx.AsyncClient, headers: dict[str, str], user_id: UUID,
    requested: str | None, *, select_only: bool,
) -> ActiveWorkspaceResponse:
    """Preserve a valid selection, or resolve the oldest active membership.

    The client cookie is only a hint, never authorization. Both lookup
    branches use the verified caller's token and existing RLS.
    """

    async def read(identifier: UUID | None) -> UUID | None:
        params = {
            "select": "workspace_id,user_id,status",
            "user_id": f"eq.{user_id}", "status": "eq.active",
            "limit": "2" if identifier is not None else "1",
        }
        if identifier is not None:
            params["workspace_id"] = f"eq.{identifier}"
        else:
            params["order"] = "joined_at.asc,workspace_id.asc"
        response = await upstream.get("/rest/v1/workspace_members", headers=headers, params=params)
        if response.status_code == 401:
            raise HTTPException(401, "Unauthorized")
        if not response.is_success:
            raise HTTPException(503, "Active workspace unavailable")
        row = single_row(response, 503, "Active workspace unavailable")
        if row is None:
            return None
        membership = ActiveWorkspaceMembership.model_validate(row)
        if (membership.user_id != user_id or
                (identifier is not None and membership.workspace_id != identifier)):
            raise ValueError("Invalid membership scope")
        return membership.workspace_id

    if requested:
        try:
            identifier = workspace_uuid(requested, 403, "Access denied")
        except HTTPException:
            if select_only:
                raise
        else:
            selected = await read(identifier)
            if selected is not None:
                return ActiveWorkspaceResponse(activeWorkspaceId=selected)
    if select_only:
        raise HTTPException(403, "Access denied")
    return ActiveWorkspaceResponse(activeWorkspaceId=await read(None))


class ModuleMembership(BaseModel):
    workspace_id: UUID
    role: Literal["owner", "admin", "manager", "member", "viewer"]


class ModuleWorkspaceResponse(BaseModel):
    membership: ModuleMembership | None


async def resolve_module_membership(
    upstream: httpx.AsyncClient, headers: dict[str, str], user_id: UUID,
    requested: str | None,
) -> ModuleWorkspaceResponse:
    """Match the existing module-page selection: active hint or first UUID.

    The response supplies UI context only. Every feature operation still
    independently authorizes the current caller through its domain RPC.
    """
    rows = (await read_workspaces(upstream, headers, user_id)).workspaces
    selected = None
    if requested:
        try:
            identifier = workspace_uuid(requested, 400, "Invalid workspace hint")
        except HTTPException:
            identifier = None
        selected = next((row for row in rows if row.workspace_id == identifier), None)
    if selected is None and rows:
        selected = min(rows, key=lambda row: row.workspace_id)
    return ModuleWorkspaceResponse(membership=ModuleMembership(
        workspace_id=selected.workspace_id, role=selected.role) if selected else None)
