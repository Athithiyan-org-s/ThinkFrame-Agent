"""Opt-in user-scoped mutations using existing PostgreSQL authorization."""

import json
from typing import Literal, NotRequired
from uuid import UUID

import httpx
from fastapi import HTTPException, Request
from pydantic import BaseModel, JsonValue, TypeAdapter
from typing_extensions import TypedDict

from workspaces import ScopedMemberSummary, single_row, workspace_uuid

MAX_BODY = 65536


class ProfilePatchBody(TypedDict, total=False):
    display_name: str
    preferences: dict[str, object]


class OrganizationBody(TypedDict):
    name: str
    slug: str
    workspaceName: str


def mutation_body_schema(body_type):
    # The streaming reader enforces the byte limit before parsing any JSON.
    schema = TypeAdapter(body_type).json_schema()
    return {"requestBody": {"required": True, "content": {
        "application/json": {"schema": schema}
    }}}


class UpdatedProfile(BaseModel):
    user_id: UUID
    display_name: str | None
    avatar_path: str | None
    preferences: JsonValue
    created_at: str
    updated_at: str


class UpdatedProfileResponse(BaseModel):
    profile: UpdatedProfile


class WorkspaceCreated(BaseModel):
    workspaceId: UUID


def reject_constant(value: str):
    raise ValueError("Invalid JSON constant")


async def read_object(request: Request) -> dict:
    body = bytearray()
    async for chunk in request.stream():
        if len(body) + len(chunk) > MAX_BODY:
            raise HTTPException(413, "Request body too large")
        body.extend(chunk)
    try:
        data = json.loads(body, parse_constant=reject_constant)
        # Reject lone surrogates and non-finite numbers before forwarding JSON.
        json.dumps(data, ensure_ascii=False, allow_nan=False).encode("utf-8")
    except (ValueError, UnicodeError, RecursionError):
        raise HTTPException(400, "Invalid body") from None
    if not isinstance(data, dict):
        raise HTTPException(400, "Invalid body")
    return data


def profile_patch(body: dict) -> dict:
    patch = {}
    if "display_name" in body:
        name = body["display_name"]
        if not isinstance(name, str) or not name.strip() or len(name.encode("utf-16-le")) // 2 > 120:
            raise HTTPException(400, "Display name must be 1–120 characters.")
        patch["display_name"] = name.strip()
    if "preferences" in body:
        if not isinstance(body["preferences"], dict):
            raise HTTPException(400, "Preferences must be an object.")
        patch["preferences"] = body["preferences"]
    if not patch:
        raise HTTPException(400, "No editable fields.")
    return patch


async def update_profile(upstream: httpx.AsyncClient, headers: dict[str, str], user_id: UUID, body: dict) -> UpdatedProfileResponse:
    patch = profile_patch(body)
    result = await upstream.patch(
        "/rest/v1/profiles",
        params={"user_id": f"eq.{user_id}", "select": "user_id,display_name,avatar_path,preferences,created_at,updated_at"},
        headers={**headers, "Prefer": "return=representation"},
        json=patch,
    )
    if not result.is_success:
        raise HTTPException(400 if result.status_code < 500 else 503, "Profile update failed")
    rows = result.json()
    if not isinstance(rows, list) or len(rows) != 1:
        raise HTTPException(400, "Profile update failed")
    record = UpdatedProfile.model_validate(rows[0])
    if record.user_id != user_id:
        raise HTTPException(502, "Profile update failed")
    return UpdatedProfileResponse(profile=record)


async def create_organization(upstream: httpx.AsyncClient, headers: dict[str, str], body: dict) -> WorkspaceCreated:
    if any(not isinstance(body.get(field), str) for field in ("name", "slug", "workspaceName")):
        raise HTTPException(400, "Invalid input")
    result = await upstream.post(
        "/rest/v1/rpc/create_organization_workspace",
        headers=headers,
        json={
            "p_organization_name": body["name"],
            "p_slug": body["slug"].lower(),
            "p_workspace_name": body["workspaceName"],
        },
    )
    if not result.is_success:
        if result.status_code >= 500:
            raise HTTPException(503, "Organization creation failed.")
        try:
            error = result.json()
        except ValueError:
            error = {}
        duplicate = isinstance(error, dict) and error.get("code") == "23505"
        raise HTTPException(400, "Slug already exists." if duplicate else "Organization creation failed.")
    return WorkspaceCreated(workspaceId=UUID(result.json()))


class WorkspaceSettingsBody(TypedDict):
    workspaceName: str
    organizationName: NotRequired[str]
    organizationSlug: NotRequired[str]


class MemberRoleBody(TypedDict):
    userId: str
    role: Literal["admin", "manager", "member", "viewer"]


class MemberRemovalBody(TypedDict):
    userId: str


class UpdatedWorkspaceMember(ScopedMemberSummary):
    created_at: str
    updated_at: str


class MemberUpdatedResponse(BaseModel):
    member: UpdatedWorkspaceMember


class MemberRemovedResponse(BaseModel):
    ok: Literal[True]


SETTINGS_DENIED = "Workspace settings update denied."
ROLE_DENIED = "Role change denied by policy"
REMOVAL_DENIED = "Removal denied by policy"
OUTCOME_UNKNOWN = "Mutation outcome unknown. Reload before retrying."


def mutation_error(result: httpx.Response, detail: str, *, duplicate_slug: bool = False) -> None:
    if result.is_success:
        return
    if not 400 <= result.status_code < 500 or result.status_code in (408, 429):
        raise HTTPException(503, OUTCOME_UNKNOWN)
    try:
        error = result.json()
    except ValueError:
        error = {}
    if duplicate_slug and isinstance(error, dict) and error.get("code") == "23505":
        raise HTTPException(403, "Organization slug already exists.")
    raise HTTPException(403, detail)


async def update_workspace_settings(upstream: httpx.AsyncClient, headers: dict[str, str], identifier: UUID, body: dict) -> WorkspaceCreated:
    if not isinstance(body.get("workspaceName"), str):
        raise HTTPException(400, "Workspace name required")
    # RLS controls workspace visibility. SQL retains the atomic update,
    # owner/admin authorization, validation, uniqueness and audit rules.
    response = await upstream.get("/rest/v1/workspaces", headers=headers, params={
        "select": "id,kind", "id": f"eq.{identifier}", "limit": "2",
    })
    row = single_row(response, 404, "Workspace not found")
    if row is None:
        raise HTTPException(404, "Workspace not found")
    if not isinstance(row, dict) or row.get("id") != str(identifier):
        raise ValueError("Workspace identity mismatch")
    payload = {"p_workspace_id": str(identifier), "p_workspace_name": body["workspaceName"].strip()}
    if row.get("kind") == "organization":
        if not isinstance(body.get("organizationName"), str) or not isinstance(body.get("organizationSlug"), str):
            raise HTTPException(400, "Organization name and slug are required.")
        payload.update(p_organization_name=body["organizationName"].strip(),
                       p_organization_slug=body["organizationSlug"].strip().lower())
    elif row.get("kind") == "personal":
        if "organizationName" in body or "organizationSlug" in body:
            raise HTTPException(400, "Personal workspaces have no organization settings.")
    else:
        raise ValueError("Unexpected workspace kind")
    result = await upstream.post("/rest/v1/rpc/update_workspace_settings", headers=headers, json=payload)
    mutation_error(result, SETTINGS_DENIED, duplicate_slug=True)
    returned = result.json()
    if not isinstance(returned, str) or UUID(returned) != identifier:
        raise ValueError("Workspace mutation identity mismatch")
    return WorkspaceCreated(workspaceId=identifier)


def member_target(body: dict, *, role_change: bool) -> UUID:
    if not isinstance(body.get("userId"), str):
        raise HTTPException(400, "Invalid role change" if role_change else "Member id required")
    if role_change and (not isinstance(body.get("role"), str)
                        or body["role"] not in ("admin", "manager", "member", "viewer")):
        raise HTTPException(400, "Invalid role change")
    return workspace_uuid(body["userId"], 403, ROLE_DENIED if role_change else REMOVAL_DENIED)


async def change_member_role(upstream: httpx.AsyncClient, headers: dict[str, str], identifier: UUID, body: dict) -> MemberUpdatedResponse:
    target = member_target(body, role_change=True)
    response = await upstream.patch("/rest/v1/workspace_members",
        headers={**headers, "Prefer": "return=representation"},
        params={"workspace_id": f"eq.{identifier}", "user_id": f"eq.{target}",
                "select": "id,workspace_id,user_id,role,status,joined_at,created_at,updated_at"},
        json={"role": body["role"]})
    mutation_error(response, ROLE_DENIED)
    row = single_row(response, 403, ROLE_DENIED)
    if row is None:
        raise HTTPException(403, ROLE_DENIED)
    member = UpdatedWorkspaceMember.model_validate(row)
    if member.workspace_id != identifier or member.user_id != target or member.role != body["role"]:
        raise ValueError("Member mutation identity mismatch")
    return MemberUpdatedResponse(member=member)


async def remove_workspace_member(upstream: httpx.AsyncClient, headers: dict[str, str], identifier: UUID, body: dict) -> MemberRemovedResponse:
    target = member_target(body, role_change=False)
    response = await upstream.delete("/rest/v1/workspace_members",
        headers={**headers, "Prefer": "return=representation"},
        params={"workspace_id": f"eq.{identifier}", "user_id": f"eq.{target}",
                "select": "workspace_id,user_id"})
    mutation_error(response, REMOVAL_DENIED)
    row = single_row(response, 403, REMOVAL_DENIED)
    if row is None:
        raise HTTPException(403, REMOVAL_DENIED)
    if not isinstance(row, dict) or row.get("workspace_id") != str(identifier) or row.get("user_id") != str(target):
        raise ValueError("Member removal identity mismatch")
    return MemberRemovedResponse(ok=True)
