"""Caller-authenticated API for the fixed low-risk Rust tool registry."""
import asyncio
import os

import httpx
from fastapi import HTTPException
from offline_api import Bearer, rpc
from knowledge_context import authorize_workspace
from tool_registry import ToolRegistry, ToolRequest, ToolResult, ToolUnavailable, enabled, CAPABILITIES
from workspace_entitlements import require_execution_entitlement

# Tools that require explicit approval before execution
APPROVAL_REQUIRED_TOOLS = {"render_media", "media_info", "json_keys"}


def install_tool_routes(app, credentials, authenticated_user, client):
    registry = ToolRegistry()

    @app.post("/v1/tools/execute", response_model=ToolResult)
    async def execute_tool(body: ToolRequest, authorization: Bearer):
        if not enabled() or body.name == "render_media":
            raise HTTPException(404, "NOT_FOUND")
        origin, headers = credentials(authorization)
        try:
            async with asyncio.timeout(8), client(origin) as upstream:
                user_id = await authenticated_user(upstream, headers)

                claimed = False

                async def authorize(workspace_id):
                    nonlocal claimed
                    if await authenticated_user(upstream, headers) != user_id:
                        raise HTTPException(403, "Caller changed")
                    await authorize_workspace(upstream, headers, workspace_id, user_id)
                    await require_execution_entitlement(upstream, headers, workspace_id, user_id, "tools")
                    if body.name in APPROVAL_REQUIRED_TOOLS:
                        if not body.payload_digest or os.getenv("THINKFRAME_APPROVALS_ENABLED") != "true":
                            raise HTTPException(403, "Tool approval required")
                        approval = await rpc(upstream, headers, "direct_tool_consent", {
                            "p_workspace": str(workspace_id), "p_id": str(body.invocation_id),
                            "p_operation": "consume" if claimed else "claim",
                            "p_tool": body.name, "p_digest": body.payload_digest,
                        }, dict)
                        if (approval.get("state") != ("executed" if claimed else "approved")
                                or approval.get("requester_id") != str(user_id)
                                or approval.get("workspace_id") != str(workspace_id)
                                or approval.get("tool_name") != body.name
                                or approval.get("id") != str(body.invocation_id)
                                or approval.get("content_digest") != body.payload_digest):
                            raise HTTPException(403, "Tool consent changed")
                        claimed = True

                return await registry.execute(body, authorize=authorize)
        except (ToolUnavailable, TimeoutError, httpx.HTTPError, ValueError, TypeError, AttributeError):
            raise HTTPException(503, "Tool unavailable") from None
