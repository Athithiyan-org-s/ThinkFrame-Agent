"""Fixed, bounded operator operations, isolated
from user-facing Python APIs.

Run this module in a separate private process with its own server-only
configuration. No arbitrary RPC, storage bucket, object path, provider
dispatch, or caller-supplied batch parameters are exposed.
"""

import asyncio
import base64
import binascii
import hashlib
import hmac
import json
import os
import re
from urllib.parse import urlsplit
from typing import Literal
from uuid import UUID
from pydantic import BaseModel, ConfigDict, Field

import httpx
from execution_json import checked_command
from fastapi import FastAPI, Request
from fastapi.responses import JSONResponse
from pydantic import ValidationError

from api_contracts import (AvatarCleanupReport, DurableReapReport, KnowledgeRetentionReport,
                            LocalRetentionReport, NeuralReconciliationReport, RecoveryReport,
                            failure, request_id_for, success)
from neural_receipt_recovery import import_neural_receipt_page, read_release_envelope
from worker_secret import worker_secret

from catalog_publication import CatalogPublicationError, publish_catalog

AVATAR_BATCH = 20
RECOVERY_BATCH = 100
NEURAL_RECONCILIATION_BATCH = 100
PATH = re.compile(
    r"[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/"
    r"[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\.(png|jpg|webp)"
)
RPC_NAMES = frozenset({
    "claim_profile_avatar_cleanup", "finish_profile_avatar_cleanup_job",
    "expire_due_ai_free_executions", "reap_durable_jobs", "purge_expired_local_ai_runs",
    "purge_expired_knowledge",
    "reconcile_neural_invocations", "neural_release_review", "record_neural_release_decision",
    "record_neural_supervisor_release", "record_neural_speech_release", "pending_neural_receipt_import", "reconcile_neural_before_transfer",
    "store_ai_catalog_snapshot", "store_ai_direct_catalog_snapshot",
})


class MaintenanceUnavailable(Exception):
    """An upstream operation may have committed. Do not replay it here."""


def privileged_connection() -> tuple[str, str]:
    origin = os.getenv("PYTHON_MAINTENANCE_SUPABASE_URL", "").rstrip("/")
    try:
        key = worker_secret("PYTHON_MAINTENANCE_SERVICE_ROLE_KEY")
        url = urlsplit(origin)
        _ = url.port
        if (not url.hostname or url.username or url.password or url.path or url.query or url.fragment
                or not (url.scheme == "https" or
                        (url.scheme == "http" and url.hostname in {"127.0.0.1", "localhost", "::1"}))):
            raise ValueError
        # Preserve the existing legacy service-role JWT contract, not a
        # user token or a public key. The Data API verifies the signature.
        if not 1 <= len(key) <= 8192 or not re.fullmatch(r"[A-Za-z0-9_.-]+", key):
            raise ValueError
        _, payload, _ = key.split(".")
        claims = json.loads(base64.urlsafe_b64decode(payload + "=" * (-len(payload) % 4)))
        if not isinstance(claims, dict) or claims.get("role") != "service_role":
            raise ValueError
    except (ValueError, UnicodeError, binascii.Error, RecursionError):
        raise MaintenanceUnavailable("Maintenance configuration unavailable") from None
    return origin, key


def authorized(header: str | None, secret: str) -> bool:
    if not header or len(header) > 1024 or not 32 <= len(secret) <= 1017:
        return False
    if re.fullmatch(r"[!-~]+", secret) is None:
        return False
    return hmac.compare_digest(
        hashlib.sha256(header.encode()).digest(),
        hashlib.sha256(("Bearer " + secret).encode()).digest(),
    )


class MaintenanceRPC:
    def __init__(self, client: httpx.AsyncClient):
        self.client = client

    async def _request(self, method, path, body, *, rpc):
        try:
            async with asyncio.timeout(8), self.client.stream(method, path, json=body) as response:
                if (response.status_code == 429 and path in {
                        "/rest/v1/rpc/store_ai_catalog_snapshot", "/rest/v1/rpc/store_ai_direct_catalog_snapshot"}):
                    raise CatalogPublicationError("CATALOG_COOLDOWN", 429)
                if (rpc and response.status_code != 200) or (not rpc and not response.is_success):
                    raise MaintenanceUnavailable("Maintenance operation unavailable")
                raw = bytearray()
                async for chunk in response.aiter_bytes():
                    if len(raw) + len(chunk) > 65536:
                        raise MaintenanceUnavailable("Maintenance response too large")
                    raw.extend(chunk)
                return json.loads(raw) if raw else None
        except (TimeoutError, httpx.HTTPError, ValueError, UnicodeError, RecursionError):
            raise MaintenanceUnavailable("Maintenance outcome unknown") from None

    async def rpc(self, name, body):
        if name not in RPC_NAMES:
            raise MaintenanceUnavailable("Unsupported maintenance operation")
        return await self._request("POST", "/rest/v1/rpc/" + name, body, rpc=True)

    async def remove_avatar(self, path):
        if not isinstance(path, str) or not PATH.fullmatch(path):
            raise MaintenanceUnavailable("Invalid avatar lifecycle path")
        # Storage API, never direct storage metadata deletion.
        await self._request("DELETE", "/storage/v1/object/profile-avatars",
                            {"prefixes": [path]}, rpc=False)


async def cleanup_avatars(db: MaintenanceRPC) -> AvatarCleanupReport:
    paths = await db.rpc("claim_profile_avatar_cleanup", {})
    if (not isinstance(paths, list) or len(paths) > AVATAR_BATCH
            or any(not isinstance(path, str) or not PATH.fullmatch(path) for path in paths)
            or len(set(paths)) != len(paths)):
        raise MaintenanceUnavailable("Invalid cleanup claim")
    completed = 0
    for path in paths:
        try:
            await db.remove_avatar(path)
            if await db.rpc("finish_profile_avatar_cleanup_job", {"p_path": path}) is True:
                completed += 1
        except MaintenanceUnavailable:
            # The existing SQL lifecycle retains the durable claim. A later
            # scheduled invocation, not an immediate replay, can recover it.
            continue
    return AvatarCleanupReport(claimed=len(paths), completed=completed, pending=len(paths) - completed)


async def recover_executions(db: MaintenanceRPC) -> RecoveryReport:
    raw = await db.rpc("expire_due_ai_free_executions", {"p_limit": RECOVERY_BATCH})
    if not isinstance(raw, dict) or type(raw.get("replayed")) is not int:
        raise MaintenanceUnavailable("Invalid execution recovery report")
    return RecoveryReport.model_validate(raw)


async def reap_jobs(db: MaintenanceRPC) -> DurableReapReport:
    # SQL owns all state transitions, fencing, cancellation and ambiguous
    # effect handling. This operation never dispatches a job or provider.
    return DurableReapReport(reaped=await db.rpc("reap_durable_jobs", {"p_limit": RECOVERY_BATCH}))


async def reconcile_neural(db: MaintenanceRPC) -> NeuralReconciliationReport:
    async def import_receipt(operation, params):
        try:
            return await db.rpc(operation, params)
        except MaintenanceUnavailable:
            if operation == "pending_neural_receipt_import":
                raise
            return None

    await import_neural_receipt_page(import_receipt)
    await db.rpc("reconcile_neural_before_transfer", {"p_limit": 12})
    return NeuralReconciliationReport.replayed(await db.rpc(
        "reconcile_neural_invocations", {"p_limit": NEURAL_RECONCILIATION_BATCH}))


async def purge_local_runs(db: MaintenanceRPC) -> LocalRetentionReport:
    origin = db.client.base_url
    if origin.scheme != "http" or origin.host not in {"127.0.0.1","localhost","::1"}:
        raise MaintenanceUnavailable("Local retention requires a loopback database")
    return LocalRetentionReport(removed=await db.rpc("purge_expired_local_ai_runs", {"p_limit": 100}))


async def purge_knowledge(db: MaintenanceRPC) -> KnowledgeRetentionReport:
    # Fixed source-only retention. SQL rechecks expiry under locks and keeps
    # original job identities, unresolved effects and independently held usage.
    return KnowledgeRetentionReport.model_validate(await db.rpc("purge_expired_knowledge", {"p_limit": 100}))


class NeuralReleaseDecision(BaseModel):
    model_config = ConfigDict(extra="forbid")
    id: UUID
    dispatch_id: UUID
    job_id: UUID
    fence: int = Field(strict=True,ge=1,le=2**53-1)
    device: str = Field(pattern=r"^(cpu|GPU-[a-f0-9-]{36})$")
    decision: Literal["retain","confirm_release","unverifiable"]
    evidence_limitation: Literal["never_issued","irretrievably_unavailable"] | None = None


def create_app() -> FastAPI:
    app = FastAPI(title="ThinkFrame private maintenance", docs_url=None,
                  redoc_url=None, openapi_url=None)

    @app.middleware("http")
    async def no_store(request: Request, call_next):
        response = await call_next(request)
        response.headers["Cache-Control"] = "no-store"
        return response

    async def invoke(request, *, flag, secret_name, operation, legacy_cleanup=False,
                     additional_flag=None):
        request_id = request_id_for(request.headers.get("x-request-id"))

        def reject(code, message, status):
            if legacy_cleanup:
                return JSONResponse({"error": message.rstrip(".")}, status_code=status)
            return failure(code, message, status, request_id)

        try:
            secret = worker_secret(secret_name)
        except ValueError:
            return reject("NOT_FOUND", "Not found.", 404)
        if (os.getenv(flag) != "true" or (additional_flag and os.getenv(additional_flag) != "true")
                or not 32 <= len(secret) <= 1017):
            return reject("NOT_FOUND", "Not found.", 404)
        if not authorized(request.headers.get("authorization"), secret):
            return reject("UNAUTHORIZED", "Unauthorized.", 401)
        if request.query_params or request.headers.get("transfer-encoding") or request.headers.get("content-length", "0") != "0":
            return reject("INVALID_REQUEST", "No request parameters accepted.", 400)
        try:
            origin, key = privileged_connection()
            async with asyncio.timeout(45), httpx.AsyncClient(
                base_url=origin, headers={"apikey": key, "Authorization": "Bearer " + key},
                timeout=8, follow_redirects=False, trust_env=False,
            ) as client:
                result = await operation(MaintenanceRPC(client))
            payload = result.model_dump(mode="json")
            if legacy_cleanup:
                return JSONResponse(payload)
            if operation is recover_executions:
                payload["inferenceEnabled"] = False
            return success(payload, request_id)
        except (MaintenanceUnavailable, ValidationError, TimeoutError, ValueError, httpx.HTTPError):
            message = "Cleanup unavailable." if legacy_cleanup else (
                "Recovery unavailable." if operation is recover_executions else "Job recovery unavailable.")
            return reject("UNAVAILABLE", message, 503)

    @app.get("/health")
    async def health():
        return {"status": "ready"}

    @app.post("/internal/avatar-cleanup")
    async def avatar_cleanup(request: Request):
        return await invoke(request, flag="PYTHON_AVATAR_CLEANUP_ENABLED",
                            secret_name="AVATAR_CLEANUP_SECRET", operation=cleanup_avatars,
                            legacy_cleanup=True)

    @app.post("/internal/ai/recovery")
    async def execution_recovery(request: Request):
        return await invoke(request, flag="PYTHON_AI_RECOVERY_ENABLED",
                            additional_flag="AI_GATEWAY_RECOVERY_ENABLED",
                            secret_name="AI_GATEWAY_RECOVERY_SECRET", operation=recover_executions)

    @app.post("/internal/durable/reap")
    async def durable_recovery(request: Request):
        return await invoke(request, flag="PYTHON_DURABLE_REAPER_ENABLED",
                            additional_flag="WORKER_ENABLED",
                            secret_name="WORKER_SECRET", operation=reap_jobs)

    @app.post("/internal/neural/reconcile")
    async def neural_reconciliation(request: Request):
        return await invoke(request, flag="THINKFRAME_NEURAL_RECONCILIATION_ENABLED",
                            additional_flag="THINKFRAME_NEURAL_ENABLED",
                            secret_name="THINKFRAME_NEURAL_RECONCILIATION_SECRET",
                            operation=reconcile_neural)

    async def release_operation(request, *, dispatch=None, decision=False):
        request_id=request_id_for(request.headers.get("x-request-id"))
        try:
            secret=worker_secret("THINKFRAME_NEURAL_RECONCILIATION_SECRET")
        except ValueError:
            return failure("NOT_FOUND","Not found.",404,request_id)
        if os.getenv("THINKFRAME_NEURAL_RECONCILIATION_ENABLED")!="true":
            return failure("NOT_FOUND","Not found.",404,request_id)
        if not authorized(request.headers.get("authorization"),secret):
            return failure("UNAUTHORIZED","Unauthorized.",401,request_id)
        try:
            if request.query_params or request.headers.get("transfer-encoding"):
                raise ValueError()
            length=int(request.headers.get("content-length","0"))
            if decision:
                if not 1<=length<=2048:
                    raise ValueError()
                raw=bytearray()
                async for chunk in request.stream():
                    if len(raw)+len(chunk)>2048:
                        raise ValueError()
                    raw.extend(chunk)
                if len(raw)!=length:
                    raise ValueError()
                choice=NeuralReleaseDecision.model_validate_json(checked_command(raw))
                if (choice.decision == "unverifiable") != (choice.evidence_limitation is not None):
                    raise ValueError("Exact historical evidence limitation required")
                dispatch=choice.dispatch_id
            elif length!=0:
                raise ValueError()
        except (ValueError,ValidationError):
            return failure("INVALID_REQUEST","Invalid release request.",400,request_id)
        try:
            origin,key=privileged_connection()
            async with asyncio.timeout(30), httpx.AsyncClient(
                base_url=origin,headers={"apikey":key,"Authorization":"Bearer "+key},
                timeout=8,follow_redirects=False,trust_env=False) as client:
                db=MaintenanceRPC(client)
                if decision:
                    # Import independently signed evidence in dependency order.
                    # The DB authenticates and binds both receipts. No API may
                    # turn absence, a worker flag or a decision into release.
                    if choice.decision=="confirm_release":
                        for speech in (False,True):
                            envelope=await asyncio.to_thread(read_release_envelope,str(dispatch),speech=speech)
                            if envelope is not None:
                                await db.rpc("record_neural_speech_release" if speech else
                                             "record_neural_supervisor_release",envelope)
                    values=choice.model_dump(mode="json")
                    code=await db.rpc("record_neural_release_decision",
                                      {"p_id":values["id"],"p_dispatch":values["dispatch_id"],
                                       "p_job":values["job_id"],"p_fence":values["fence"],
                                       "p_device":values["device"],"p_decision":values["decision"],
                                       "p_reason":values["evidence_limitation"]})
                    if code not in ("RECORDED","ALREADY_RECORDED"):
                        raise MaintenanceUnavailable()
                data=await db.rpc("neural_release_review",{"p_dispatch":str(dispatch) if dispatch else None})
            if not isinstance(data,dict) or data.get("schema")!="thinkframe.neural-release-review.v1":
                raise MaintenanceUnavailable()
            return success(data,request_id)
        except (MaintenanceUnavailable,TimeoutError,httpx.HTTPError):
            return failure("UNAVAILABLE","Release evidence or decision unavailable.",503,request_id)

    @app.get("/internal/neural/releases")
    async def neural_release_list(request: Request):
        return await release_operation(request)

    @app.get("/internal/neural/releases/{dispatch}")
    async def neural_release_detail(request: Request,dispatch: UUID):
        return await release_operation(request,dispatch=dispatch)

    @app.post("/internal/neural/releases/decision")
    async def neural_release_decision(request: Request):
        return await release_operation(request,decision=True)

    @app.post("/internal/local/retention")
    async def local_retention(request: Request):
        return await invoke(request,flag="THINKFRAME_LOCAL_RETENTION_ENABLED",
                            secret_name="THINKFRAME_LOCAL_RETENTION_SECRET",operation=purge_local_runs)

    @app.post("/internal/knowledge/retention")
    async def knowledge_retention(request: Request):
        return await invoke(request,flag="THINKFRAME_KNOWLEDGE_RETENTION_ENABLED",
                            secret_name="THINKFRAME_KNOWLEDGE_RETENTION_SECRET",operation=purge_knowledge)

    async def catalog_operation(request: Request, provider):
        request_id = request_id_for(request.headers.get("x-request-id"))

        def reject(code, message, status):
            return failure(code, message, status, request_id)

        # Legacy metadata-only maintenance remains dormant in the active
        # Gemini BYOK configuration. Nothing here grants inference.
        if (os.getenv("PYTHON_CATALOG_MAINTENANCE_ENABLED") != "true"
                or os.getenv("AI_PERSISTENT_CATALOG_ENABLED") != "true"
                or os.getenv("PYTHON_GEMINI_BYOK_ENABLED") == "true"
                or (provider != "openrouter" and os.getenv("AI_DIRECT_DISCOVERY_ENABLED") != "true")):
            return reject("NOT_FOUND", "Not found.", 404)
        secret = os.getenv("AI_CATALOG_REFRESH_SECRET", "")
        if not authorized(request.headers.get("authorization"), secret):
            return reject("UNAUTHORIZED", "Unauthorized.", 401)
        if request.query_params or request.headers.get("transfer-encoding") or request.headers.get("content-length", "0") != "0":
            return reject("INVALID_REQUEST", "No request parameters accepted.", 400)
        try:
            origin, key = privileged_connection()
            async with asyncio.timeout(40), httpx.AsyncClient(
                base_url=origin, headers={"apikey": key, "Authorization": "Bearer " + key},
                timeout=8, follow_redirects=False, trust_env=False,
            ) as client:
                data = await publish_catalog(MaintenanceRPC(client), provider, secret)
            return success(data, request_id)
        except CatalogPublicationError as exc:
            if exc.status == 429:
                code = "CATALOG_COOLDOWN" if provider == "openrouter" else "PROVIDER_RATE_LIMITED"
                return reject(code, "Catalog refresh rate limited.", 429)
            return reject("CATALOG_UNAVAILABLE", "Catalog refresh unavailable.", 503)
        except (MaintenanceUnavailable, ValidationError, TimeoutError, ValueError, httpx.HTTPError):
            return reject("CATALOG_UNAVAILABLE", "Catalog refresh unavailable.", 503)

    @app.post("/internal/ai/catalog/refresh")
    async def refresh_catalog(request: Request):
        return await catalog_operation(request, "openrouter")

    @app.post("/internal/ai/catalog/direct/{provider}")
    async def refresh_direct_catalog(request: Request, provider: Literal["gemini", "groq", "deepseek"]):
        return await catalog_operation(request, provider)

    return app


app = create_app()
