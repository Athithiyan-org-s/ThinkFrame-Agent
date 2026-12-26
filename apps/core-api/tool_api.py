"""Caller-authenticated API for the fixed low-risk Rust tool registry."""
import asyncio
import os

import httpx
import json
from uuid import UUID, uuid4
from fastapi import HTTPException, Request, Response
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

    from pathlib import Path
    from tool_registry import SOCKET

    def available():
        if not enabled() or not Path(SOCKET).is_socket():
            return []
        return [tool for tool in CAPABILITIES.values() if tool.agent_grant and not tool.external_effect]

    @app.get("/v1/workspaces/{workspace}/tools/capabilities")
    async def capabilities(workspace: UUID, authorization: Bearer):
        origin, headers = credentials(authorization)
        async with asyncio.timeout(8), client(origin) as upstream:
            actor = await authenticated_user(upstream, headers)
            await authorize_workspace(upstream, headers, workspace, actor)
            await require_execution_entitlement(upstream, headers, workspace, actor, "tools")
        return [tool.model_dump(mode="json") for tool in available()]

    # Stateless MCP Streamable HTTP with JSON responses only. No session
    # identity is trusted across requests. Each call uses the caller's JWT.
    @app.post("/v1/workspaces/{workspace}/mcp")
    async def mcp(workspace: UUID, request: Request, authorization: Bearer):
        if (not enabled() or os.getenv("THINKFRAME_MCP_ENABLED") != "true"
                or request.headers.get("origin") is not None):
            raise HTTPException(403, "Private MCP access required")
        if (request.headers.get("content-type", "").split(";")[0].strip().lower() != "application/json"
                or request.headers.get("content-encoding", "identity") != "identity"):
            raise HTTPException(415, "JSON required")
        version = "2025-06-18"
        if request.headers.get("mcp-protocol-version", version) != version:
            raise HTTPException(400, "Unsupported protocol version")
        tools = await capabilities(workspace, authorization)
        if not tools:
            raise HTTPException(503, "Sandbox unavailable")
        data = bytearray()
        async with asyncio.timeout(5):
            async for chunk in request.stream():
                if len(data) + len(chunk) > 32768:
                    raise HTTPException(413, "MCP request too large")
                data.extend(chunk)
        identity = None

        def error(code, message):
            return {"jsonrpc": "2.0", "id": identity, "error": {"code": code, "message": message}}

        try:
            from local_registry import unique
            body = json.loads(data, object_pairs_hook=unique)
        except (ValueError, RecursionError):
            return error(-32700, "Parse error")
        if (not isinstance(body, dict) or body.get("jsonrpc") != "2.0"
                or set(body) - {"id", "method", "params", "jsonrpc"}
                or not isinstance(body.get("method"), str)):
            return error(-32600, "Invalid request")
        method = body["method"]
        if "id" not in body and method.startswith("notifications/"):
            return Response(status_code=202)
        if type(body.get("id")) not in (int, str):
            return error(-32600, "Invalid request ID")
        identity = body["id"]
        params = body.get("params", {})
        if not isinstance(params, dict):
            return error(-32602, "Invalid parameters")
        if method == "initialize":
            result = {"protocolVersion": version, "capabilities": {"tools": {"listChanged": False}},
                      "serverInfo": {"name": "thinkframe", "version": "1.0.0"}}
        elif method == "ping":
            result = {}
        elif method == "tools/list":
            result = {"tools": [{"name": t["name"], "description": t["description"],
                "inputSchema": {"type": "object", "additionalProperties": False, "required": ["input"],
                                "properties": {"input": {"type": "string", "maxLength": t["input_bytes"]}}},
                "annotations": {"readOnlyHint": True, "destructiveHint": False, "openWorldHint": False}}
                for t in tools]}
        elif method == "tools/call":
            args = params.get("arguments")
            tool = next((t for t in tools if t["name"] == params.get("name")), None)
            if (not tool or set(params) - {"name", "arguments", "_meta"}
                    or not isinstance(args, dict) or set(args) != {"input"}
                    or not isinstance(args["input"], str)
                    or len(args["input"].encode()) > tool["input_bytes"]):
                return error(-32602, "Invalid tool or input")
            call = ToolRequest(invocation_id=uuid4(), workspace_id=workspace,
                               name=tool["name"], input=args["input"])
            reply = await execute_tool(call, authorization)
            result = {"content": [{"type": "text", "text": json.dumps(reply.model_dump(mode="json"))}],
                      "isError": reply.error is not None}
        else:
            return error(-32601, "Method not found")
        return {"jsonrpc": "2.0", "id": identity, "result": result}
