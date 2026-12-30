"""Caller-scoped dashboard summaries; the web layer owns workspace selection."""

from typing import Literal
from uuid import UUID

import httpx
from fastapi import HTTPException
from pydantic import BaseModel, Field

from workspaces import (
    ActivityPage,
    Membership,
    OrganizationSummary,
    read_workspace_activity,
    read_workspace_detail,
    read_workspaces,
    require_workspace_admin,
)


class DashboardWorkspace(BaseModel):
    id: UUID
    name: str
    kind: Literal["personal", "organization"]
    role: Literal["owner", "admin", "manager", "member", "viewer"]


class DashboardSummary(BaseModel):
    visible_workspace_count: int = Field(ge=0)
    workspace: DashboardWorkspace | None
    organization: OrganizationSummary | None
    active_member_count: int | None = Field(ge=0)
    recent_activity: ActivityPage | None


def visible_memberships(rows: list[Membership]) -> dict[UUID, Membership]:
    # A null relation is not a visible workspace, even if a membership
    # row was returned. Never count it or disclose its identity.
    return {row.workspace_id: row for row in rows if row.workspaces is not None}


async def active_member_count(
    upstream: httpx.AsyncClient, headers: dict[str, str], workspace_id: UUID, user_id: UUID
) -> int:
    await require_workspace_admin(upstream, headers, workspace_id, user_id)
    result = await upstream.get(
        "/rest/v1/workspace_members",
        headers={**headers, "Prefer": "count=exact"},
        params={
            "select": "workspace_id,status",
            "workspace_id": f"eq.{workspace_id}",
            "status": "eq.active",
            "limit": "1",
        },
    )
    result.raise_for_status()
    rows = result.json()
    start, separator, total = result.headers.get("Content-Range", "").partition("/")
    # An active administrator implies at least one active member.
    # Do not confuse a missing/estimated count or revoked access with zero.
    if (
        not separator or start != "0-0" or not total.isascii()
        or not total.isdecimal() or not 1 <= int(total) <= 2**53 - 1
        or rows != [{"workspace_id": str(workspace_id), "status": "active"}]
    ):
        raise ValueError("Invalid active member count")
    await require_workspace_admin(upstream, headers, workspace_id, user_id)
    return int(total)


async def read_dashboard_summary(
    upstream: httpx.AsyncClient,
    headers: dict[str, str],
    user_id: UUID,
    workspace_id: UUID | None,
) -> DashboardSummary:
    """Use only a verified caller identity and their public-key/JWT headers.

    The BFF selects a workspace. A missing selection is not permission to
    select an arbitrary tenant. A foreign or stale explicit selection fails.
    """
    memberships = visible_memberships((await read_workspaces(upstream, headers, user_id)).workspaces)
    if workspace_id is None:
        return DashboardSummary(
            visible_workspace_count=len(memberships), workspace=None,
            organization=None, active_member_count=None, recent_activity=None,
        )
    selected = memberships.get(workspace_id)
    if selected is None or selected.workspaces is None:
        raise HTTPException(404, "Workspace not found")

    detail = await read_workspace_detail(upstream, headers, workspace_id)
    if (
        selected.workspaces.kind != detail.workspace.kind
        or selected.workspaces.organization_id != detail.workspace.organization_id
    ):
        raise ValueError("Workspace relation changed")
    count = None
    recent = None
    if selected.role in ("owner", "admin"):
        count = await active_member_count(upstream, headers, workspace_id, user_id)
        recent = await read_workspace_activity(upstream, headers, workspace_id, user_id, 10, None, None)

    # Recheck current membership before releasing any collected data.
    # RLS independently governs every query; this is not a transaction
    # or a promise of a single point-in-time snapshot.
    current = visible_memberships((await read_workspaces(upstream, headers, user_id)).workspaces)
    confirmed = current.get(workspace_id)
    if confirmed is None or confirmed.workspaces is None or confirmed.role != selected.role:
        raise HTTPException(403, "Workspace authorization changed")
    if (
        confirmed.workspaces.kind != detail.workspace.kind
        or confirmed.workspaces.organization_id != detail.workspace.organization_id
    ):
        raise ValueError("Workspace relation changed")

    return DashboardSummary(
        visible_workspace_count=len(current),
        workspace=DashboardWorkspace(
            id=workspace_id, name=detail.workspace.name, kind=detail.workspace.kind, role=selected.role,
        ),
        organization=detail.organization,
        active_member_count=count,
        recent_activity=recent,
    )
