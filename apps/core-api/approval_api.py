"""Explicitly consented, exact-content knowledge sharing and tool execution approval."""
import asyncio
import os
from datetime import datetime
from typing import Annotated, Literal
from uuid import UUID

import httpx
from fastapi import HTTPException
from pydantic import BaseModel, ConfigDict, Field, model_validator
from tool_registry import json_object_keys
from offline_api import Bearer, rpc


class Strict(BaseModel):
    model_config = ConfigDict(extra="forbid")


class ListApprovals(Strict):
    operation: Literal["list", "list_tools"]
    workspace_id: UUID


class RequestApproval(Strict):
    operation: Literal["request"]
    workspace_id: UUID
    id: UUID
    document_id: UUID


class ChangeApproval(Strict):
    operation: Literal["approve", "reject", "revoke", "execute"]
    workspace_id: UUID
    id: UUID
    content_digest: str = Field(pattern=r"^[0-9a-f]{64}$")


class RequestToolApproval(Strict):
    """Request approval to execute a specific tool with given input."""
    operation: Literal["request_tool"]
    workspace_id: UUID
    id: UUID
    tool_name: Literal["media_info", "json_keys"]
    tool_input: str = Field(min_length=1, max_length=16384, repr=False)
    payload_digest: str = Field(pattern=r"^[0-9a-f]{64}$")
    title: str = Field(min_length=1, max_length=160)


    @model_validator(mode="after")
    def check_json_input(self):
        if self.tool_name == "json_keys":
            json_object_keys(self.tool_input)
        return self


class ChangeToolApproval(Strict):
    """Execution requires the exact input via /v1/tools/execute."""
    operation: Literal["approve_tool", "reject_tool", "revoke_tool"]
    workspace_id: UUID
    id: UUID
    payload_digest: str = Field(pattern=r"^[0-9a-f]{64}$")


Command = Annotated[
    ListApprovals | RequestApproval | ChangeApproval | RequestToolApproval | ChangeToolApproval,
    Field(discriminator="operation"),
]


class Approval(Strict):
    id: UUID
    workspace_id: UUID
    requester_id: UUID
    document_id: UUID | None = None
    tool_name: Literal["media_info", "json_keys"] | None = None
    title: str = Field(max_length=160)
    action: Literal["share_document", "tool_execution"]
    revision: str | None = Field(default=None, pattern=r"^[0-9a-f]{64}$")
    content_digest: str | None = Field(default=None, pattern=r"^[0-9a-f]{64}$")
    state: Literal["pending", "approved", "rejected", "revoked", "executed", "expired"]
    reviewer_id: UUID | None = None
    created_at: datetime
    expires_at: datetime
    decided_at: datetime | None = None
    executed_at: datetime | None = None


def install_approval_routes(app, credentials, authenticated_user, client):
    @app.post("/v1/approvals", response_model=Approval | list[Approval], response_model_exclude_unset=True)
    async def approvals(body: Command, authorization: Bearer):
        if os.getenv("THINKFRAME_APPROVALS_ENABLED") != "true":
            raise HTTPException(404, "NOT_FOUND")
        origin, headers = credentials(authorization)
        params = {"p_workspace": str(body.workspace_id)}
        try:
            async with asyncio.timeout(10), client(origin) as upstream:
                actor = await authenticated_user(upstream, headers)
                if isinstance(body, ListApprovals):
                    if body.operation == "list_tools":
                        rows = await rpc(upstream, headers, "direct_tool_consent",
                                         {**params, "p_operation": "list_tools"}, list[Approval])
                    else:
                        rows = await rpc(upstream, headers, "list_knowledge_shares", params, list[Approval])
                    if len(rows) > 50 or len({a.id for a in rows}) != len(rows) or any(a.workspace_id != body.workspace_id for a in rows):
                        raise HTTPException(502, "Invalid approval scope")
                    return rows
                params["p_id"] = str(body.id)
                if isinstance(body, RequestApproval):
                    result = await rpc(upstream, headers, "request_knowledge_share", {**params, "p_document": str(body.document_id)}, Approval)
                    if result.requester_id != actor or result.document_id != body.document_id:
                        raise HTTPException(502, "Invalid approval binding")
                elif isinstance(body, RequestToolApproval):
                    result = await rpc(upstream, headers, "direct_tool_consent", {**params, "p_operation": body.operation,
                        "p_tool": body.tool_name, "p_input": body.tool_input,
                        "p_digest": body.payload_digest, "p_title": body.title}, Approval)
                    if result.requester_id != actor or result.action != "tool_execution":
                        raise HTTPException(502, "Invalid tool approval binding")
                    if result.content_digest != body.payload_digest:
                        raise HTTPException(502, "Invalid tool input digest")
                elif isinstance(body, ChangeToolApproval):
                    result = await rpc(upstream, headers, "direct_tool_consent", {
                        **params, "p_operation": body.operation, "p_digest": body.payload_digest}, Approval)
                    if (result.action != "tool_execution" or result.content_digest != body.payload_digest
                            or (body.operation == "revoke_tool" and result.requester_id != actor)
                            or (body.operation != "revoke_tool" and
                                (result.reviewer_id != actor or result.requester_id == actor))):
                        raise HTTPException(502, "Invalid tool consent")
                else:
                    result = await rpc(upstream, headers, "change_knowledge_share", {**params,
                        "p_digest": body.content_digest, "p_action": body.operation}, Approval)
                    if result.content_digest != body.content_digest:
                        raise HTTPException(502, "Invalid approval digest")
                    if body.operation in ("approve", "reject") and (result.reviewer_id != actor or result.requester_id == actor):
                        raise HTTPException(502, "Invalid reviewer binding")
                    if body.operation in ("revoke", "execute") and result.requester_id != actor:
                        raise HTTPException(502, "Invalid requester binding")
                if result.id != body.id or result.workspace_id != body.workspace_id:
                    raise HTTPException(502, "Invalid approval identity")
                return result
        except (TimeoutError, httpx.HTTPError, ValueError, TypeError, KeyError):
            raise HTTPException(503, "Approval service unavailable") from None
