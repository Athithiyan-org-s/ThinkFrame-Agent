"""Private Python API; Supabase remains the identity and RLS authority."""

import asyncio
import base64
import binascii
import json
import logging
import re
from time import monotonic
import os
from typing import Annotated
from urllib.parse import urlsplit
from uuid import UUID, uuid4

import httpx
from fastapi import FastAPI, HTTPException, Query, Request, Security
from fastapi.middleware.cors import CORSMiddleware
from fastapi.security import APIKeyHeader
from fastapi.responses import JSONResponse
from fastapi.routing import APIRoute
from fastapi.exceptions import RequestValidationError
from pydantic import BaseModel, JsonValue, ValidationError

from caller_identity import authenticated_user, bounded_get
from execution_json import decode_execution_json
from account_data import AccountData, AvatarFailure, Caller, detach_avatar, publish_avatar, read_avatar_bytes
from invitation_service import InvitationFailure, invitation_command
from dashboard import DashboardSummary, read_dashboard_summary
from offline_api import install_offline_routes, read_json_body
from objective_intake import install_objective_intake
from agent_api import install_agent_routes
from gemini_byok import GeminiConnectionStatus, manage as manage_gemini_connection, read_mutation as read_gemini_mutation, request_schema as gemini_request_schema, require_enabled as require_gemini_byok
from knowledge_api import install_knowledge_routes
from tool_api import install_tool_routes
from approval_api import install_approval_routes
from usage import install_execution_policy
from github_profile import install_github
from orcid_profile import install_orcid
from connector_registry import install_connector_routes
from model_training import install_training_routes
from knowledge_lifecycle import install_knowledge_lifecycle
from library_api import install_library_routes
from private_media import install_private_media
from workflow_api import install_workflow_routes
from workflow_schedule_api import install_workflow_schedule_routes
from local_api import install_local_routes
from local_run_api import install_local_run_routes
from chat_copies import install_copy_routes
from gemini_chat_api import install_gemini_chat_routes
from runtime_metrics import install_metrics, observe_request
from autonomous_executor import install_autonomous_executor_routes
from hf_models import install_hf_model_routes
from aai_execution import install_aai_execution_routes
from admin_control_api import install_admin_routes
from provider_policy_api import install_provider_policy_routes
from model_hub import ModelHubError, ModelQuery
from model_hub_api import (HubDetail, HubPage, HubPreferences, PreferenceBody, PreferenceCommand,
    catalog_detail, catalog_page, hub_http_error, model_preferences)
from openrouter_catalog import Modality
from provider_contracts import HostedProvider
from usage import UsageSummary, read_workspace_usage
from mutations import (MemberRemovalBody, MemberRemovedResponse, MemberRoleBody, MemberUpdatedResponse,
    OrganizationBody, OUTCOME_UNKNOWN, ProfilePatchBody, REMOVAL_DENIED, ROLE_DENIED, UpdatedProfileResponse,
    WorkspaceCreated, WorkspaceSettingsBody, change_member_role, create_organization, mutation_body_schema,
    read_object, remove_workspace_member, update_profile, update_workspace_settings)
from organization_activity import read_organization_activity
from provider_catalog import catalog_router
from workspaces import (ModuleWorkspaceResponse, resolve_module_membership, ActiveWorkspaceResponse, resolve_active_workspace, ActivityPage, MembersResponse, read_workspace_activity, WorkspaceDetailResponse, WorkspaceResponse, read_workspace_detail, read_workspace_members, read_workspaces, workspace_uuid)


BearerHeader = Annotated[str | None, Security(APIKeyHeader(
    name="Authorization", scheme_name="SupabaseAccessToken",
    description="Bearer followed by the caller's Supabase access token.", auto_error=False,
))]


class Version(BaseModel):
    version: str


class Profile(BaseModel):
    user_id: UUID
    display_name: str | None
    avatar_path: str | None
    preferences: JsonValue
    updated_at: str


class ProfileResponse(BaseModel):
    profile: Profile | None


def public_key(key: str) -> bool:
    if key.startswith("sb_publishable_") and len(key) > len("sb_publishable_"):
        return True
    try:
        _, payload, _ = key.split(".")
        claims = json.loads(base64.urlsafe_b64decode(payload + "=" * (-len(payload) % 4)))
        return isinstance(claims, dict) and claims.get("role") == "anon"
    except (ValueError, UnicodeError, binascii.Error):
        return False


def settings() -> tuple[str, str]:
    origin = os.getenv("SUPABASE_URL", "").rstrip("/")
    key = os.getenv("SUPABASE_PUBLIC_KEY", "")
    try:
        url = urlsplit(origin)
        valid = (
            url.hostname
            and not (url.username or url.password or url.path or url.query or url.fragment)
            and (url.scheme == "https" or (url.scheme == "http" and url.hostname in {"localhost", "127.0.0.1", "::1"}))
        )
        # Accessing port also detects malformed or out-of-range ports.
        _ = url.port
    except ValueError:
        valid = False
    if not valid or not public_key(key):
        raise HTTPException(503, "Backend not configured")
    return origin, key


def credentials(authorization: str | None) -> tuple[str, dict[str, str]]:
    parts = (authorization or "").split()
    if len(parts) != 2 or parts[0].lower() != "bearer" or len(parts[1]) > 16384:
        raise HTTPException(401, "Unauthorized")
    origin, key = settings()
    return origin, {"apikey": key, "Authorization": f"Bearer {parts[1]}"}


class CommandRequest(Request):
    async def body(self) -> bytes:
        # FastAPI reads the entire body before binding typed commands. Account
        # for escaped Unicode in the largest document before field validation.
        if not hasattr(self, "_body"):
            self._body = bytes(await read_json_body(self, 512 * 1024))
        return self._body

    async def json(self):
        try:
            value = decode_execution_json(await self.body())
            # An escaped, unpaired surrogate cannot enter the UTF-8 service contract.
            json.dumps(value, ensure_ascii=False, allow_nan=False).encode("utf-8")
            return value
        except (ValueError, RecursionError):
            raise HTTPException(400, "Invalid JSON command") from None


class CommandRoute(APIRoute):
    """Validate FastAPI JSON bodies before normal model binding can discard duplicate keys."""

    def get_route_handler(self):
        handle = super().get_route_handler()
        if not self.body_field:
            return handle

        async def checked(request: Request):
            try:
                return await handle(CommandRequest(request.scope, request.receive))
            except RequestValidationError:
                if request.url.path.startswith(("/v1/providers/", "/v1/admin/")):
                    raise HTTPException(422, "Invalid control request") from None
                raise

        return checked


def create_app(transport: httpx.AsyncBaseTransport | None = None) -> FastAPI:
    app = FastAPI(title="AI Agent Core API", version="1", docs_url=None, redoc_url=None, openapi_url=None)

    app.router.route_class = CommandRoute
    app.include_router(catalog_router(transport))
    install_metrics(app)

    @app.middleware("http")
    async def trace_request(request: Request, call_next):
        request_id = str(uuid4())
        supplied = request.headers.getlist('x-request-id')
        if (request.client is not None and request.client.host in {'127.0.0.1','::1'}
                and len(supplied)==1 and re.fullmatch(r'[0-9a-f]{32}',supplied[0])):
            request_id=supplied[0]
        started = monotonic()
        try:
            response = await call_next(request)
        except Exception:
            observe_request(request.method, getattr(request.scope.get('route'), 'path', None), 500, monotonic()-started)
            raise
        observe_request(request.method, getattr(request.scope.get('route'), 'path', None), response.status_code, monotonic()-started)
        response.headers["Cache-Control"] = "no-store"
        response.headers["X-Request-ID"] = request_id
        route = request.scope.get("route")
        logging.getLogger("uvicorn.error").info(json.dumps({
            "request_id": request_id, "route": getattr(route, "path", None),
            "status": response.status_code, "method": request.method,
        }))
        return response

    def client(origin: str) -> httpx.AsyncClient:
        return httpx.AsyncClient(base_url=origin, transport=transport, timeout=5.0, follow_redirects=False, trust_env=False)

    @app.get("/api/v1/version", response_model=Version)
    async def version():
        return Version(version="1")

    @app.get("/health")
    async def health():
        return {"status": "healthy", "service": "python-core"}

    @app.get("/ready")
    async def ready():
        origin, key = settings()
        try:
            async with asyncio.timeout(5), client(origin) as upstream:
                async with upstream.stream("GET", "/rest/v1/", headers={"apikey": key, "Accept": "application/openapi+json"}) as result:
                    if not result.is_success:
                        raise HTTPException(503, "Data API unavailable")
        except (TimeoutError, httpx.HTTPError):
            raise HTTPException(503, "Data API unavailable") from None
        return {"status": "ready"}

    @app.get("/v1/profile", response_model=ProfileResponse)
    async def profile(authorization: BearerHeader):
        origin, headers = credentials(authorization)
        try:
            async with client(origin) as upstream:
                user_id = await authenticated_user(upstream, headers)
                result = await bounded_get(
                    upstream, "/rest/v1/profiles",
                    headers=headers,
                    params={"select": "user_id,display_name,avatar_path,preferences,updated_at", "user_id": f"eq.{user_id}", "limit": "2"},
                )
                if not result.is_success:
                    raise HTTPException(502, "Profile fetch failed")
                rows = decode_execution_json(result.content)
                if not isinstance(rows, list) or len(rows) > 1:
                    raise HTTPException(502, "Profile fetch failed")
                if not rows:
                    return ProfileResponse(profile=None)
                record = Profile.model_validate(rows[0])
                if record.user_id != user_id:
                    raise HTTPException(502, "Profile fetch failed")
                return ProfileResponse(profile=record)
        except (httpx.HTTPError, ValueError, TypeError, KeyError, ValidationError):
            raise HTTPException(502, "Profile fetch failed") from None

    @app.get("/v1/workspaces", response_model=WorkspaceResponse)
    async def workspaces(authorization: BearerHeader):
        origin, headers = credentials(authorization)
        try:
            async with client(origin) as upstream:
                user_id = await authenticated_user(upstream, headers)
                return await read_workspaces(upstream, headers, user_id)
        except (httpx.HTTPError, ValueError, TypeError, KeyError, ValidationError):
            raise HTTPException(502, "Could not load workspaces") from None

    def require_workspace_reads():
        if os.getenv("PYTHON_WORKSPACE_READS_ENABLED") != "true":
            raise HTTPException(404, "NOT_FOUND")

    @app.post("/internal/workspaces/active", response_model=ActiveWorkspaceResponse, include_in_schema=False)
    async def active_workspace(request: Request, authorization: BearerHeader):
        require_workspace_reads()
        if os.getenv("PYTHON_ACTIVE_WORKSPACE_ENABLED") != "true":
            raise HTTPException(503, "Python workspace selection disabled")
        origin, headers = credentials(authorization)
        body = await read_object(request)
        action = body.get("action")
        requested = body.get("workspaceId")
        if (set(body) != {"action", "workspaceId"} or action not in ("resolve", "select")
                or (requested is not None and (not isinstance(requested, str) or len(requested) > 128))
                or (action == "select" and not isinstance(requested, str))):
            raise HTTPException(400, "Workspace id required")
        try:
            async with asyncio.timeout(12), client(origin) as upstream:
                user_id = await authenticated_user(upstream, headers)
                return await resolve_active_workspace(upstream, headers, user_id, requested,
                                                      select_only=action == "select")
        except (TimeoutError, httpx.HTTPError, ValueError, TypeError, KeyError, ValidationError):
            raise HTTPException(503, "Active workspace unavailable") from None

    @app.post("/internal/workspaces/module-membership", response_model=ModuleWorkspaceResponse, include_in_schema=False)
    async def module_membership(request: Request, authorization: BearerHeader):
        require_workspace_reads()
        if os.getenv("PYTHON_ACTIVE_WORKSPACE_ENABLED") != "true":
            raise HTTPException(404, "NOT_FOUND")
        origin, headers = credentials(authorization)
        body = await read_object(request)
        requested = body.get("workspaceId")
        if (set(body) != {"workspaceId"} or
                (requested is not None and (not isinstance(requested, str) or len(requested) > 128))):
            raise HTTPException(400, "Invalid workspace hint")
        try:
            async with asyncio.timeout(10), client(origin) as upstream:
                user_id = await authenticated_user(upstream, headers)
                return await resolve_module_membership(upstream, headers, user_id, requested)
        except (TimeoutError, httpx.HTTPError, ValueError, TypeError, KeyError, ValidationError):
            raise HTTPException(503, "Workspace membership unavailable") from None

    @app.get("/v1/workspaces/{workspace_id}", response_model=WorkspaceDetailResponse)
    async def workspace_detail(workspace_id: str, authorization: BearerHeader):
        require_workspace_reads()
        origin, headers = credentials(authorization)
        try:
            async with client(origin) as upstream:
                await authenticated_user(upstream, headers)
                identifier = workspace_uuid(workspace_id, 404, "Workspace not found")
                return await read_workspace_detail(upstream, headers, identifier)
        except (httpx.HTTPError, ValueError, TypeError, KeyError, ValidationError):
            raise HTTPException(502, "Workspace settings unavailable") from None

    @app.get("/v1/workspaces/{workspace_id}/members", response_model=MembersResponse)
    async def workspace_members(workspace_id: str, authorization: BearerHeader):
        require_workspace_reads()
        origin, headers = credentials(authorization)
        try:
            async with client(origin) as upstream:
                user_id = await authenticated_user(upstream, headers)
                identifier = workspace_uuid(workspace_id, 403, "Forbidden")
                return await read_workspace_members(upstream, headers, identifier, user_id)
        except (httpx.HTTPError, ValueError, TypeError, KeyError, ValidationError):
            raise HTTPException(502, "Unavailable") from None

    def require_writes():
        if os.getenv("PYTHON_CORE_WRITES_ENABLED") != "true":
            raise HTTPException(503, "Python writes disabled")

    @app.patch("/v1/profile", response_model=UpdatedProfileResponse, openapi_extra=mutation_body_schema(ProfilePatchBody))
    async def patch_profile(request: Request, authorization: BearerHeader):
        require_writes()
        origin, headers = credentials(authorization)
        try:
            async with client(origin) as upstream:
                user_id = await authenticated_user(upstream, headers)
                return await update_profile(upstream, headers, user_id, await read_object(request))
        except (httpx.HTTPError, ValueError, TypeError, KeyError, ValidationError):
            raise HTTPException(502, "Profile update failed") from None

    @app.post("/v1/workspaces", response_model=WorkspaceCreated, status_code=201, openapi_extra=mutation_body_schema(OrganizationBody))
    async def post_workspace(request: Request, authorization: BearerHeader):
        require_writes()
        origin, headers = credentials(authorization)
        try:
            async with client(origin) as upstream:
                await authenticated_user(upstream, headers)
                return await create_organization(upstream, headers, await read_object(request))
        except (httpx.HTTPError, ValueError, TypeError, KeyError, ValidationError):
            raise HTTPException(502, "Organization creation failed.") from None

    def require_workspace_mutations():
        require_writes()
        if os.getenv("PYTHON_WORKSPACE_MUTATIONS_ENABLED") != "true":
            raise HTTPException(503, "Python workspace mutations disabled")

    @app.patch("/v1/workspaces/{workspace_id}", response_model=WorkspaceCreated,
               openapi_extra=mutation_body_schema(WorkspaceSettingsBody))
    async def patch_workspace_settings(workspace_id: str, request: Request, authorization: BearerHeader):
        require_workspace_mutations()
        origin, headers = credentials(authorization)
        try:
            async with client(origin) as upstream:
                await authenticated_user(upstream, headers)
                identifier = workspace_uuid(workspace_id, 404, "Workspace not found")
                return await update_workspace_settings(upstream, headers, identifier, await read_object(request))
        except (httpx.HTTPError, ValueError, TypeError, KeyError, ValidationError):
            raise HTTPException(503, OUTCOME_UNKNOWN) from None

    @app.patch("/v1/workspaces/{workspace_id}/members", response_model=MemberUpdatedResponse,
               openapi_extra=mutation_body_schema(MemberRoleBody))
    async def patch_workspace_member(workspace_id: str, request: Request, authorization: BearerHeader):
        require_workspace_mutations()
        origin, headers = credentials(authorization)
        try:
            async with client(origin) as upstream:
                await authenticated_user(upstream, headers)
                identifier = workspace_uuid(workspace_id, 403, ROLE_DENIED)
                return await change_member_role(upstream, headers, identifier, await read_object(request))
        except (httpx.HTTPError, ValueError, TypeError, KeyError, ValidationError):
            raise HTTPException(503, OUTCOME_UNKNOWN) from None

    @app.delete("/v1/workspaces/{workspace_id}/members", response_model=MemberRemovedResponse,
                openapi_extra=mutation_body_schema(MemberRemovalBody))
    async def delete_workspace_member(workspace_id: str, request: Request, authorization: BearerHeader):
        require_workspace_mutations()
        origin, headers = credentials(authorization)
        try:
            async with client(origin) as upstream:
                await authenticated_user(upstream, headers)
                identifier = workspace_uuid(workspace_id, 403, REMOVAL_DENIED)
                return await remove_workspace_member(upstream, headers, identifier, await read_object(request))
        except (httpx.HTTPError, ValueError, TypeError, KeyError, ValidationError):
            raise HTTPException(503, OUTCOME_UNKNOWN) from None


    # Internal compatibility operations for retained browser clients. These
    # are private BFF transport endpoints, not public versioned contracts.
    async def avatar_mutation(request: Request, authorization: str | None, *, remove: bool):
        require_writes()
        if os.getenv("PYTHON_AVATAR_MUTATIONS_ENABLED") != "true":
            raise HTTPException(503, "Python avatar mutations disabled")
        origin, headers = credentials(authorization)
        try:
            async with asyncio.timeout(60):
                async with client(origin) as upstream:
                    user_id = await authenticated_user(upstream, headers)
                caller = Caller(user_id, headers["Authorization"].split(" ", 1)[1])
                api = AccountData(lambda: (origin, headers["apikey"]), transport)
                if remove:
                    return await detach_avatar(api, caller)
                return await publish_avatar(api, caller, await read_avatar_bytes(request))
        except AvatarFailure as exc:
            result = {"error": exc.detail}
            if exc.cleanup_pending is not None:
                result["cleanupPending"] = exc.cleanup_pending
            return JSONResponse(result, status_code=exc.status_code)
        except (TimeoutError, httpx.HTTPError, ValueError, TypeError, KeyError):
            raise HTTPException(503, "Avatar update could not be confirmed. Reload before retrying.") from None

    @app.get("/internal/profile/avatar", include_in_schema=False)
    async def get_avatar(authorization: BearerHeader):
        origin, headers = credentials(authorization)
        try:
            async with asyncio.timeout(15):
                async with client(origin) as upstream:
                    user_id = await authenticated_user(upstream, headers)
                caller = Caller(user_id, headers["Authorization"].split(" ", 1)[1])
                api = AccountData(lambda: (origin, headers["apikey"]), transport)
                return {"signedUrl": await api.signed_avatar(caller)}
        except (TimeoutError, httpx.HTTPError, ValueError, TypeError, KeyError):
            raise HTTPException(503, "Avatar unavailable") from None

    @app.post("/internal/profile/avatar", include_in_schema=False)
    async def post_avatar(request: Request, authorization: BearerHeader):
        return await avatar_mutation(request, authorization, remove=False)

    @app.delete("/internal/profile/avatar", include_in_schema=False)
    async def delete_avatar(request: Request, authorization: BearerHeader):
        return await avatar_mutation(request, authorization, remove=True)

    @app.post("/internal/invitations", include_in_schema=False)
    async def manage_invitations(request: Request, authorization: BearerHeader):
        require_writes()
        if os.getenv("PYTHON_INVITATIONS_ENABLED") != "true":
            raise HTTPException(503, "Python invitation operations disabled")
        origin, headers = credentials(authorization)
        try:
            async with asyncio.timeout(60):
                async with client(origin) as upstream:
                    user_id = await authenticated_user(upstream, headers)
                caller = Caller(user_id, headers["Authorization"].split(" ", 1)[1])
                api = AccountData(lambda: (origin, headers["apikey"]), transport)
                status, result = await invitation_command(api, caller, await read_object(request), origin)
                return JSONResponse(result, status_code=status)
        except InvitationFailure as exc:
            return JSONResponse({"error": exc.detail, **({"code": exc.code} if exc.code else {})}, status_code=exc.status_code)
        except HTTPException as exc:
            return JSONResponse({"error": exc.detail}, status_code=exc.status_code)
        except (TimeoutError, httpx.HTTPError, ValueError, TypeError, KeyError):
            return JSONResponse({"error": "Invitation operation could not be confirmed. Reload before retrying."}, status_code=503)

    @app.get("/v1/workspaces/{workspace_id}/activity", response_model=ActivityPage)
    async def workspace_activity(workspace_id: str, authorization: BearerHeader, request: Request,
                                 limit: Annotated[int, Query(ge=1, le=100)] = 25,
                                 category: Annotated[str | None, Query(max_length=32)] = None,
                                 before_created_at: Annotated[str | None, Query(max_length=40)] = None,
                                 before_id: Annotated[str | None, Query(max_length=36)] = None):
        if os.getenv("PYTHON_ACTIVITY_READS_ENABLED") != "true":
            raise HTTPException(404, "NOT_FOUND")
        origin, headers = credentials(authorization)
        try:
            async with client(origin) as upstream:
                user_id = await authenticated_user(upstream, headers)
                identifier = workspace_uuid(workspace_id, 403, "Forbidden")
                pairs = list(request.query_params.multi_items())
                keys = [key for key, _ in pairs]
                if len(set(keys)) != len(keys) or any(key not in {"limit", "before_created_at", "before_id", "category"} for key in keys):
                    raise HTTPException(400, "Invalid activity pagination")
                return await read_workspace_activity(upstream, headers, identifier, user_id, limit, before_created_at, before_id, category)
        except (httpx.HTTPError, ValueError, TypeError, KeyError, ValidationError):
            raise HTTPException(502, "Activity unavailable") from None

    @app.get("/v1/dashboard/summary", response_model=DashboardSummary)
    async def dashboard_summary(authorization: BearerHeader, request: Request,
                                workspace_id: Annotated[str | None, Query(max_length=36)] = None):
        if os.getenv("PYTHON_DASHBOARD_READS_ENABLED") != "true":
            raise HTTPException(404, "NOT_FOUND")
        origin, headers = credentials(authorization)
        keys = [key for key, _ in request.query_params.multi_items()]
        if keys not in ([], ["workspace_id"]):
            raise HTTPException(400, "Invalid dashboard selection")
        try:
            async with asyncio.timeout(10), client(origin) as upstream:
                user_id = await authenticated_user(upstream, headers)
                identifier = workspace_uuid(workspace_id, 400, "Invalid dashboard selection") if workspace_id is not None else None
                return await read_dashboard_summary(upstream, headers, user_id, identifier)
        except (TimeoutError, httpx.HTTPError, ValueError, TypeError, KeyError, ValidationError):
            raise HTTPException(502, "Dashboard unavailable") from None

    @app.get("/v1/organizations/{organization_id}/activity", response_model=ActivityPage)
    async def organization_activity(organization_id: str, authorization: BearerHeader, request: Request,
            from_created_at: Annotated[str, Query(max_length=40)],
            to_created_at: Annotated[str, Query(max_length=40)],
            limit: Annotated[int, Query(ge=1, le=100)] = 25,
            workspace_id: Annotated[str | None, Query(max_length=36)] = None,
            category: Annotated[str | None, Query(max_length=32)] = None,
            before_created_at: Annotated[str | None, Query(max_length=40)] = None,
            before_id: Annotated[str | None, Query(max_length=36)] = None):
        if os.getenv("PYTHON_ORG_ACTIVITY_READS_ENABLED") != "true":
            raise HTTPException(404, "NOT_FOUND")
        origin, headers = credentials(authorization)
        keys = [key for key, _ in request.query_params.multi_items()]
        allowed = {"from_created_at", "to_created_at", "limit", "workspace_id", "category", "before_created_at", "before_id"}
        if len(set(keys)) != len(keys) or not set(keys) <= allowed:
            raise HTTPException(400, "Invalid organization activity filters")
        try:
            async with asyncio.timeout(10), client(origin) as upstream:
                user_id = await authenticated_user(upstream, headers)
                identifier = workspace_uuid(organization_id, 403, "Forbidden")
                selected = workspace_uuid(workspace_id, 400, "Invalid organization activity filters") if workspace_id is not None else None
                return await read_organization_activity(upstream, headers, user_id, identifier,
                    from_created_at, to_created_at, limit, selected, category, before_created_at, before_id)
        except (TimeoutError, httpx.HTTPError, ValueError, TypeError, KeyError, ValidationError):
            raise HTTPException(502, "Activity unavailable") from None

    @app.get("/v1/workspaces/{workspace_id}/usage", response_model=UsageSummary)
    async def workspace_usage(workspace_id: str, authorization: BearerHeader, request: Request,
                              from_reserved_at: Annotated[str, Query(max_length=40)],
                              to_reserved_at: Annotated[str, Query(max_length=40)],
                              organization_id: Annotated[str | None, Query(max_length=36)] = None,
                              limit: Annotated[int, Query(ge=1, le=100)] = 25,
                              before_reserved_at: Annotated[str | None, Query(max_length=40)] = None,
                              before_id: Annotated[str | None, Query(max_length=36)] = None):
        if os.getenv("PYTHON_USAGE_READS_ENABLED") != "true":
            raise HTTPException(404, "NOT_FOUND")
        origin, headers = credentials(authorization)
        keys = [key for key, _ in request.query_params.multi_items()]
        allowed = {"from_reserved_at", "to_reserved_at", "organization_id", "limit", "before_reserved_at", "before_id"}
        if len(set(keys)) != len(keys) or any(key not in allowed for key in keys):
            raise HTTPException(400, "Invalid usage filters")
        try:
            async with asyncio.timeout(10), client(origin) as upstream:
                user_id = await authenticated_user(upstream, headers)
                identifier = workspace_uuid(workspace_id, 403, "Forbidden")
                organization = workspace_uuid(organization_id, 400, "Invalid usage filters") if organization_id is not None else None
                return await read_workspace_usage(upstream, headers, user_id, identifier, organization,
                                                  from_reserved_at, to_reserved_at, limit, before_reserved_at, before_id)
        except (TimeoutError, httpx.HTTPError, ValueError, TypeError, KeyError, ValidationError):
            raise HTTPException(502, "Usage unavailable") from None

    async def gemini_connection(workspace_id: str, authorization: BearerHeader, request: Request, action: str):
        if action not in {"get", "disconnect"}:
            require_gemini_byok()
        if request.query_params:
            raise HTTPException(400, "INVALID_CONNECTION_REQUEST")
        origin, headers = credentials(authorization)
        try:
            timeout_seconds = 20 if action == "verify" else 13
            async with asyncio.timeout(timeout_seconds), client(origin) as upstream:
                user_id = await authenticated_user(upstream, headers)
                workspace = workspace_uuid(workspace_id, 403, "Forbidden")
                if action == "get":
                    return await manage_gemini_connection(user_id, workspace, action)
                revision, key = await read_gemini_mutation(request, action)
                return await manage_gemini_connection(user_id, workspace, action, revision, key)
        except (TimeoutError, httpx.HTTPError, ValueError, TypeError, KeyError, ValidationError):
            raise HTTPException(503, "CONNECTION_UNAVAILABLE") from None

    @app.get("/v1/workspaces/{workspace_id}/gemini-connection", response_model=GeminiConnectionStatus)
    async def get_gemini_connection(workspace_id: str, authorization: BearerHeader, request: Request):
        return await gemini_connection(workspace_id, authorization, request, "get")

    @app.put("/v1/workspaces/{workspace_id}/gemini-connection", response_model=GeminiConnectionStatus,
             openapi_extra=gemini_request_schema("save"))
    async def put_gemini_connection(workspace_id: str, authorization: BearerHeader, request: Request):
        return await gemini_connection(workspace_id, authorization, request, "save")

    @app.delete("/v1/workspaces/{workspace_id}/gemini-connection", response_model=GeminiConnectionStatus,
                openapi_extra=gemini_request_schema("disconnect"))
    async def delete_gemini_connection(workspace_id: str, authorization: BearerHeader, request: Request):
        return await gemini_connection(workspace_id, authorization, request, "disconnect")

    @app.post("/v1/workspaces/{workspace_id}/gemini-connection", response_model=GeminiConnectionStatus,
              openapi_extra=gemini_request_schema("verify"))
    async def verify_gemini_connection(workspace_id: str, authorization: BearerHeader, request: Request):
        return await gemini_connection(workspace_id, authorization, request, "verify")

    @app.get("/v1/models", response_model=HubPage)
    async def model_catalog(authorization: BearerHeader, request: Request,
                            provider: HostedProvider = "openrouter",
                            search: Annotated[str, Query(max_length=160)] = "",
                            input_modality: Modality | None = None, output_modality: Modality | None = None,
                            candidates_only: bool = True,
                            offset: Annotated[int, Query(ge=0, le=2000)] = 0,
                            limit: Annotated[int, Query(ge=1, le=100)] = 25):
        if os.getenv("PYTHON_GEMINI_BYOK_ENABLED") == "true" or os.getenv("PYTHON_MODEL_HUB_ENABLED") != "true":
            raise HTTPException(404, "NOT_FOUND")
        keys = [key for key, _ in request.query_params.multi_items()]
        allowed = {"provider", "search", "input_modality", "output_modality", "candidates_only", "offset", "limit"}
        if len(keys) != len(set(keys)) or not set(keys) <= allowed:
            raise HTTPException(400, "Invalid model query")
        origin, headers = credentials(authorization)
        try:
            async with asyncio.timeout(10), client(origin) as upstream:
                return await catalog_page(upstream, headers, ModelQuery(provider=provider, search=search,
                    input_modality=input_modality, output_modality=output_modality, candidates_only=candidates_only,
                    offset=offset, limit=limit))
        except ModelHubError as error:
            raise hub_http_error(error) from None
        except (TimeoutError, httpx.HTTPError, ValueError, TypeError, KeyError, ValidationError):
            raise HTTPException(503, "Catalog unavailable") from None

    @app.get("/v1/models/detail", response_model=HubDetail)
    async def model_detail(authorization: BearerHeader, request: Request, provider: HostedProvider,
                           model_id: Annotated[str, Query(min_length=1, max_length=200)]):
        if os.getenv("PYTHON_GEMINI_BYOK_ENABLED") == "true" or os.getenv("PYTHON_MODEL_HUB_ENABLED") != "true":
            raise HTTPException(404, "NOT_FOUND")
        keys = [key for key, _ in request.query_params.multi_items()]
        if len(keys) != 2 or set(keys) != {"provider", "model_id"}:
            raise HTTPException(400, "Invalid model query")
        origin, headers = credentials(authorization)
        try:
            async with asyncio.timeout(10), client(origin) as upstream:
                return await catalog_detail(upstream, headers, provider, model_id)
        except ModelHubError as error:
            raise hub_http_error(error) from None
        except (TimeoutError, httpx.HTTPError, ValueError, TypeError, KeyError, ValidationError):
            raise HTTPException(503, "Catalog unavailable") from None

    def require_hub_preferences():
        if (os.getenv("PYTHON_GEMINI_BYOK_ENABLED") == "true"
                or os.getenv("PYTHON_MODEL_HUB_ENABLED") != "true"
                or os.getenv("PYTHON_MODEL_HUB_PREFERENCES_ENABLED") != "true"):
            raise HTTPException(404, "NOT_FOUND")

    @app.get("/v1/models/preferences", response_model=HubPreferences)
    async def read_hub_preferences(authorization: BearerHeader, request: Request):
        require_hub_preferences()
        if request.query_params:
            raise HTTPException(400, "Invalid query")
        origin, headers = credentials(authorization)
        try:
            async with asyncio.timeout(10), client(origin) as upstream:
                return await model_preferences(upstream, headers)
        except (TimeoutError, httpx.HTTPError, ValueError, TypeError, KeyError, ValidationError):
            raise HTTPException(503, "Preferences unavailable") from None

    @app.post("/v1/models/preferences", response_model=HubPreferences,
              openapi_extra=mutation_body_schema(PreferenceBody))
    async def update_hub_preferences(authorization: BearerHeader, request: Request):
        require_hub_preferences()
        if request.query_params:
            raise HTTPException(400, "Invalid query")
        origin, headers = credentials(authorization)
        try:
            command = PreferenceCommand.model_validate(await read_object(request))
        except ValidationError:
            raise HTTPException(400, "Invalid preference") from None
        try:
            async with asyncio.timeout(10), client(origin) as upstream:
                return await model_preferences(upstream, headers, command)
        except (TimeoutError, httpx.HTTPError, ValueError, TypeError, KeyError, ValidationError):
            raise HTTPException(503, "Preferences unavailable; reload before retrying") from None

    install_agent_routes(app, credentials, authenticated_user, client)
    install_offline_routes(app, credentials, authenticated_user, client)
    install_objective_intake(app, credentials, authenticated_user, client)
    install_knowledge_routes(app, credentials, authenticated_user, client)
    install_tool_routes(app, credentials, authenticated_user, client)
    install_approval_routes(app, credentials, authenticated_user, client)
    install_execution_policy(app, credentials, authenticated_user, client)
    install_github(app, credentials, authenticated_user, client)
    install_orcid(app, credentials, authenticated_user, client)
    install_connector_routes(app, credentials, authenticated_user, client)
    install_training_routes(app, credentials, authenticated_user, client)
    install_knowledge_lifecycle(app, credentials, authenticated_user, client)
    install_library_routes(app, credentials, authenticated_user, client)
    install_private_media(app, credentials, authenticated_user, client, transport)
    install_workflow_routes(app, credentials, authenticated_user, client)
    install_workflow_schedule_routes(app, credentials, authenticated_user, client)
    local_direct = install_local_routes(app, credentials, authenticated_user, client)
    install_local_run_routes(app, credentials, authenticated_user, client, local_direct)
    install_copy_routes(app, credentials, authenticated_user, client)
    install_gemini_chat_routes(app, credentials, authenticated_user, client)
    install_hf_model_routes(app, credentials, authenticated_user, client)
    install_autonomous_executor_routes(app, credentials, authenticated_user, client)
    install_aai_execution_routes(app, credentials, authenticated_user, client)
    cors_origins = [
        o.strip()
        for o in os.getenv(
            "ADMIN_CORS_ORIGINS",
            "http://127.0.0.1:5173,http://localhost:5173,http://127.0.0.1:3000,http://localhost:3000",
        ).split(",")
        if o.strip()
    ]
    app.add_middleware(
        CORSMiddleware,
        allow_origins=cors_origins,
        allow_credentials=True,
        allow_methods=["GET", "POST", "PUT", "PATCH", "DELETE", "OPTIONS"],
        allow_headers=["Authorization", "Content-Type"],
    )
    async def control_identity(request: Request, authorization: BearerHeader) -> UUID:
        if len(request.headers.getlist("authorization")) != 1:
            raise HTTPException(401, "A single access token is required")
        origin, headers = credentials(authorization)
        try:
            async with asyncio.timeout(8), client(origin) as upstream:
                return await authenticated_user(upstream, headers, confirmed=True)
        except (TimeoutError, httpx.HTTPError):
            raise HTTPException(503, "Authentication unavailable") from None

    async def platform_identity(request: Request, authorization: BearerHeader) -> UUID:
        actor = await control_identity(request, authorization)
        origin, headers = credentials(authorization)
        try:
            # PostgREST verifies the same caller token and obtains AAL from
            # trusted request claims. Never infer MFA from a decoded header.
            async with asyncio.timeout(5), client(origin) as upstream:
                response = await upstream.post("/rest/v1/rpc/require_admin_aal2", headers=headers, json={})
                if response.status_code in (401, 403):
                    raise HTTPException(403, "Active administrator with AAL2 required")
                if response.status_code != 200 or decode_execution_json(response.content) != str(actor):
                    raise HTTPException(403, "Administrative identity unavailable")
        except (ValueError, TimeoutError, httpx.HTTPError):
            raise HTTPException(503, "Administrative authentication unavailable") from None
        return actor

    install_admin_routes(app, platform_identity)
    install_provider_policy_routes(app, control_identity)
    return app


app = create_app()
