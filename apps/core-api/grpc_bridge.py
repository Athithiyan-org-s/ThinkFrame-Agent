"""Private mTLS gRPC transport over the existing caller-scoped FastAPI service."""
import asyncio
import os
import re
import signal
from pathlib import Path
from urllib.parse import parse_qsl

import grpc
import httpx
from execution_json import decode_execution_json
import core_pb2 as pb
import core_pb2_grpc as rpc

_UUID = r"[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}"
_WORKSPACE = re.compile(rf"/v1/workspaces/{_UUID}(?:/members|/activity|/usage|/gemini-connection)?")
_ORG = re.compile(rf"/v1/organizations/{_UUID}/activity")
_RUN = re.compile(rf"/v1/offline/runs/{_UUID}(?:/events|/cancel)?")
_GEMINI_EVENTS = re.compile(rf"/v1/gemini/chats/{_UUID}/events")
_LOCAL_EVENTS = re.compile(rf"/v1/local/runs/{_UUID}/events")
_BEARER = re.compile(r"Bearer [A-Za-z0-9._-]{1,8185}")
_READ = {"/ready", "/v1/profile", "/v1/workspaces", "/v1/dashboard/summary",
         "/v1/models", "/v1/models/detail", "/v1/models/preferences",
         "/v1/offline/threads", "/v1/offline/runs"}
_POST = {"/v1/workspaces", "/v1/knowledge", "/v1/knowledge-lifecycle", "/v1/agents", "/v1/tools/execute", "/v1/workspace-statement", "/v1/billing", "/v1/entitlements", "/v1/execution-policy", "/v1/library", "/v1/connectors", "/v1/training", "/v1/workflows", "/v1/workflow-schedules", "/v1/approvals", "/v1/models/preferences",
         "/v1/offline/threads", "/v1/offline/runs"}


def route_allowed(method: str, path: str, command: dict | None = None) -> bool:
    if method == "GET":
        if _GEMINI_EVENTS.fullmatch(path):
            return os.getenv("THINKFRAME_GRPC_GEMINI_CHAT_ENABLED") == "true"
        if path == "/v1/local/status" or _LOCAL_EVENTS.fullmatch(path):
            return os.getenv("THINKFRAME_GRPC_LOCAL_AI_ENABLED") == "true"
        return (path in _READ or _WORKSPACE.fullmatch(path) is not None
                or _ORG.fullmatch(path) is not None
                or (_RUN.fullmatch(path) is not None and not path.endswith("/cancel")))
    if os.getenv("THINKFRAME_GRPC_WRITES_ENABLED") != "true":
        return False
    if method in ("PUT","DELETE") and _WORKSPACE.fullmatch(path) is not None and path.endswith("/gemini-connection"):
        return method == "DELETE" or os.getenv("THINKFRAME_GRPC_GEMINI_CONNECTION_ENABLED") == "true"
    if method == "POST":
        if isinstance(command, dict) and "operation" in command and not isinstance(command["operation"], str):
            return False
        if _WORKSPACE.fullmatch(path) is not None and path.endswith("/gemini-connection"):
            return os.getenv("THINKFRAME_GRPC_GEMINI_CONNECTION_ENABLED") == "true"
        if path == "/v1/orcid-profile":
            return (os.getenv("THINKFRAME_GRPC_ORCID_PROFILE_ENABLED") == "true"
                    or isinstance(command, dict) and command.get("operation") in {"status", "disconnect"})
        if path == "/v1/github-profile":
            return (os.getenv("THINKFRAME_GRPC_GITHUB_PROFILE_ENABLED") == "true"
                    or isinstance(command, dict) and command.get("operation") in {"status", "disconnect", "disable_sync"})
        if path == "/v1/aai/availability":
            return (os.getenv("THINKFRAME_GRPC_LOCAL_AI_ENABLED") == "true"
                    and isinstance(command, dict) and set(command) == {"workspace_id"}
                    and isinstance(command["workspace_id"], str)
                    and re.fullmatch(_UUID, command["workspace_id"]) is not None)
        if path == "/v1/intelligence/objectives":
            keys = {"workspace_id", "id", "operation"}
            if (os.getenv("THINKFRAME_GRPC_LOCAL_AI_ENABLED") != "true" or not isinstance(command, dict)
                    or any(not isinstance(command.get(k), str) or not command[k] for k in keys)):
                return False
            if command["operation"] == "clarification_history":
                version = command.get("version")
                return (set(command) == keys | {"version", "request_id"}
                        and type(version) is int and 1 <= version <= 16
                        and all(isinstance(command[k], str) and re.fullmatch(_UUID, command[k])
                                for k in ("id", "workspace_id", "request_id")))
            if command["operation"] == "review_tools":
                version = command.get("version")
                return set(command) == keys | {"version"} and type(version) is int and 1 <= version <= 16
            return set(command) == keys and command["operation"] in ("read", "plans")
        if path == "/v1/intelligence/routes":
            return all(os.getenv(key) == "true" for key in ("THINKFRAME_GRPC_LOCAL_AI_ENABLED","THINKFRAME_GRPC_GEMINI_CHAT_ENABLED"))
        if path in {"/v1/gemini/chats","/v1/gemini/routes"}:
            return os.getenv("THINKFRAME_GRPC_GEMINI_CHAT_ENABLED") == "true"
        if path in {"/v1/aai/deliverables", "/v1/autonomous/model-route", "/v1/autonomous/model-prepare",
                    "/v1/autonomous/model-transition", "/v1/autonomous/model-dispatch",
                    "/v1/autonomous/model-releases", "/v1/autonomous/model-history", "/v1/local/chat","/v1/local/chat-stream","/v1/local/context-chat","/v1/local/runs","/v1/local/routes"}:
            return os.getenv("THINKFRAME_GRPC_LOCAL_AI_ENABLED") == "true"
        return path in _POST or (_RUN.fullmatch(path) is not None and path.endswith("/cancel"))
    if method == "PATCH":
        return path == "/v1/profile" or re.fullmatch(rf"/v1/workspaces/{_UUID}(?:/members)?", path) is not None
    return method == "DELETE" and re.fullmatch(rf"/v1/workspaces/{_UUID}/members", path) is not None


class CoreBridge(rpc.CoreTransportServicer):
    def __init__(self, client):
        self.client = client

    async def Exchange(self, request, context):
        # Mutual TLS authenticates the service; a distinct caller bearer is
        # still required by the domain API. Do not log request data.
        identities = context.auth_context().get("x509_common_name", [])
        if list(identities) != [b"thinkframe-gateway"]:
            await context.abort(grpc.StatusCode.PERMISSION_DENIED, "Invalid service identity")
        if request.path != "/ready" and not _BEARER.fullmatch(request.bearer):
            await context.abort(grpc.StatusCode.UNAUTHENTICATED, "Caller required")
        if request.path == "/ready" and request.bearer:
            await context.abort(grpc.StatusCode.INVALID_ARGUMENT, "Unexpected caller")
        stream = bool((_RUN.fullmatch(request.path) and request.path.endswith("/events"))
                      or _GEMINI_EVENTS.fullmatch(request.path) or _LOCAL_EVENTS.fullmatch(request.path)
                      or (request.method=="POST" and request.path=="/v1/local/chat-stream"))
        if stream != request.event_stream or (stream and os.getenv("THINKFRAME_GRPC_STREAMS_ENABLED") != "true"):
            await context.abort(grpc.StatusCode.PERMISSION_DENIED, "Stream unavailable")
        command = None
        try:
            maximum_body = 1024 * 1024 if request.method == "POST" and request.path == "/v1/workflows" else 128 * 1024
            if request.method == "POST" and request.path == "/v1/local/chat-stream":
                maximum_body = 735000
            if (len(request.query.encode("utf-8")) > 2048 or len(request.json_body) > maximum_body
                    or re.search(r"%(?![0-9a-fA-F]{2})", request.query)):
                raise ValueError
            pairs = parse_qsl(request.query, keep_blank_values=True, strict_parsing=True,
                              max_num_fields=16, encoding="utf-8", errors="strict")
            if len({k for k, _ in pairs}) != len(pairs) or any(
                not k or any(ord(c) < 32 or ord(c) == 127 for c in k + v) for k, v in pairs
            ):
                raise ValueError
            if request.method == "GET":
                if request.json_body:
                    raise ValueError
            else:
                command = decode_execution_json(request.json_body)
                if request.query or not isinstance(command, dict):
                    raise ValueError
                if (len(request.json_body) > 128 * 1024 and not
                        (request.path == "/v1/workflows" and command.get("operation") == "caption_revisions"
                         and command.get("action") == "append")
                        and not (request.path == "/v1/local/chat-stream"
                                 and isinstance(command.get("image"), str)
                                 and 4 <= len(command["image"]) <= 700000)):
                    raise ValueError
        except (ValueError, UnicodeError, RecursionError):
            await context.abort(grpc.StatusCode.INVALID_ARGUMENT, "Invalid request")
        if not route_allowed(request.method, request.path, command):
            await context.abort(grpc.StatusCode.PERMISSION_DENIED, "Route unavailable")
        headers = {"Accept-Encoding": "identity", "Accept": "text/event-stream" if stream else "application/json"}
        if request.bearer:
            headers["Authorization"] = request.bearer
        if request.request_id:
            if not re.fullmatch(r"[0-9a-f]{32}",request.request_id):
                await context.abort(grpc.StatusCode.INVALID_ARGUMENT,"Invalid request identity")
            headers["X-Request-ID"]=request.request_id
        if request.json_body:
            headers["Content-Type"] = "application/json"
        try:
            remaining = context.time_remaining()
            ceiling = 125.0 if request.path == "/v1/local/context-chat" else (85.0 if request.path == "/v1/local/chat-stream" else (70.0 if request.path == "/v1/local/chat" else (35.0 if stream else 30.0)))
            if request.method == "POST" and isinstance(command, dict):
                if (request.path == "/v1/local/runs" and command.get("operation") == "submit"
                        and command.get("use_documents") is True):
                    ceiling = 100.0
                elif (request.path == "/v1/knowledge" and command.get("operation") == "search"
                        and command.get("method") in ("vector", "hybrid")):
                    ceiling = 80.0
                elif (request.path == "/v1/gemini/chats" and command.get("operation") in {"context_preview", "context_submit"}
                        and command.get("method") in ("vector", "hybrid") and isinstance(command.get("document_query"), str)
                        and command["document_query"].strip()):
                    ceiling = 80.0
            if (request.method == "POST" and request.path in {"/v1/local/routes", "/v1/intelligence/routes"}
                    and isinstance(command, dict) and isinstance(command.get("graph_node"), str)
                    and command["graph_node"] and command.get("operation") in {"preview", "submit"}):
                ceiling = 50.0
            limit = min(ceiling, remaining if remaining is not None else ceiling)
            async with asyncio.timeout(max(0.001, limit)):
                async with self.client.stream(request.method, request.path, params=pairs,
                                              headers=headers, content=request.json_body or None) as response:
                    status = response.status_code
                    content_type = response.headers.get("content-type", "").split(";", 1)[0].strip()
                    if not 200 <= status <= 599 or response.headers.get("content-encoding", "identity") != "identity":
                        await context.abort(grpc.StatusCode.UNAVAILABLE, "Invalid core response")
                    if status < 300 and content_type != ("text/event-stream" if stream else "application/json"):
                        await context.abort(grpc.StatusCode.UNAVAILABLE, "Invalid core media")
                    yield pb.CoreFrame(head=pb.CoreHead(status=status, content_type=content_type))
                    if status >= 300:
                        return
                    total = 0
                    ceiling = 8 * 1024 * 1024 if stream else 2 * 1024 * 1024
                    async for chunk in response.aiter_bytes():
                        total += len(chunk)
                        if total > ceiling:
                            await context.abort(grpc.StatusCode.RESOURCE_EXHAUSTED, "Response exceeds bound")
                        for offset in range(0, len(chunk), 32768):
                            yield pb.CoreFrame(chunk=chunk[offset:offset + 32768])
        except (TimeoutError, httpx.HTTPError):
            await context.abort(grpc.StatusCode.UNAVAILABLE, "Core unavailable")


async def serve():
    if os.getenv("THINKFRAME_GRPC_ENABLED") != "true":
        raise RuntimeError("Private gRPC transport is disabled")
    cert = Path(os.environ["THINKFRAME_GRPC_SERVER_CERT"]).read_bytes()
    key = Path(os.environ["THINKFRAME_GRPC_SERVER_KEY"]).read_bytes()
    ca = Path(os.environ["THINKFRAME_GRPC_CA"]).read_bytes()
    credentials = grpc.ssl_server_credentials(((key, cert),), root_certificates=ca, require_client_auth=True)
    stop = asyncio.Event()
    loop = asyncio.get_running_loop()
    for sig in (signal.SIGTERM, signal.SIGINT):
        try:
            loop.add_signal_handler(sig, stop.set)
        except NotImplementedError:
            signal.signal(sig, lambda *_: loop.call_soon_threadsafe(stop.set))
    async with httpx.AsyncClient(base_url="http://127.0.0.1:8000", trust_env=False,
                                 follow_redirects=False, timeout=125.0) as client:
        server = grpc.aio.server(maximum_concurrent_rpcs=16, options=[
            ("grpc.max_receive_message_length", 2 * 1024 * 1024),
            ("grpc.max_send_message_length", 1024 * 1024),
        ])
        rpc.add_CoreTransportServicer_to_server(CoreBridge(client), server)
        if not server.add_secure_port("127.0.0.1:50051", credentials):
            raise RuntimeError("Private gRPC listener unavailable")
        await server.start()
        try:
            await stop.wait()
        finally:
            await server.stop(grace=5)


if __name__ == "__main__":
    asyncio.run(serve())
