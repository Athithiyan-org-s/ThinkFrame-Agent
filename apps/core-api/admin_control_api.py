"""ThinkFrame AI Admin Control API (/v1/admin/*)."""

from __future__ import annotations

import asyncio
import base64
import ctypes
import hashlib
import json
import os
import re
import secrets
import shutil
import subprocess
import time
from dataclasses import dataclass
from pathlib import Path
from typing import Any
from uuid import UUID

import asyncpg
import redis.asyncio as aioredis
from fastapi import APIRouter, FastAPI, Header, HTTPException, Query
from pydantic import BaseModel, Field

from admin_ssrf import SSRFBlockedError, pinned_http_probe


_SECRET_KEY_RE = re.compile(
    r"(secret|token|password|passwd|api_key|apikey|authorization|cookie|private_key|credential|service_role)",
    re.IGNORECASE,
)
_SECRET_VALUE_RE = re.compile(r"(Bearer\s+[A-Za-z0-9._\-]+|AIza[0-9A-Za-z\-_]{20,}|sk-[A-Za-z0-9]{16,})")

_DEFAULT_MODEL_DIRS = [
    r"E:\ThinkFrame-AI\HuggingFace\models",
    r"E:\ThinkFrame-AI\HuggingFace\vision",
]
_DEFAULT_LLAMA_BIN_DIR = r"E:\ThinkFrame-AI\Binaries\llama-cpp"


def redact_secrets(value: Any) -> Any:
    """Recursively redact sensitive keys and token patterns."""
    if isinstance(value, dict):
        out: dict[str, Any] = {}
        for k, v in value.items():
            if _SECRET_KEY_RE.search(str(k)):
                out[k] = "[REDACTED]"
            else:
                out[k] = redact_secrets(v)
        return out
    if isinstance(value, list):
        return [redact_secrets(item) for item in value]
    if isinstance(value, str):
        return _SECRET_VALUE_RE.sub("[REDACTED]", value)
    return value


def _approved_model_dirs() -> list[Path]:
    raw = os.getenv("THINKFRAME_MODEL_DIRS", "").strip()
    candidates = [Path(p.strip()) for p in raw.split(os.pathsep) if p.strip()] if raw else [Path(p) for p in _DEFAULT_MODEL_DIRS]
    return [p.resolve() for p in candidates if p.exists() and p.is_dir()]


def _llama_executable(name: str) -> Path | None:
    bin_dir = Path(os.getenv("THINKFRAME_LLAMA_BIN_DIR", _DEFAULT_LLAMA_BIN_DIR))
    candidate = bin_dir / name
    if candidate.exists():
        return candidate
    found = shutil.which(name)
    return Path(found) if found else None


def _decode_jwt_claims(authorization: str | None) -> dict[str, Any]:
    if not authorization:
        raise HTTPException(401, "Missing Authorization header")
    parts = authorization.split()
    if len(parts) != 2 or parts[0].lower() != "bearer":
        raise HTTPException(401, "Invalid Authorization header")
    token = parts[1]
    segments = token.split(".")
    if len(segments) != 3:
        raise HTTPException(401, "Malformed JWT")
    try:
        payload = segments[1] + "=" * (-len(segments[1]) % 4)
        claims = json.loads(base64.urlsafe_b64decode(payload))
    except Exception as exc:
        raise HTTPException(401, "Invalid JWT payload") from exc
    if not isinstance(claims, dict) or not claims.get("sub"):
        raise HTTPException(401, "Missing subject claim")
    return claims


def _db_dsn() -> str:
    return (
        os.getenv("ADMIN_DATABASE_URL")
        or os.getenv("DATABASE_URL")
        or "postgresql://supabase_admin:rehearsal_pass_only@127.0.0.1:56432/postgres"
    )


def _redis_url() -> str:
    return os.getenv("REDIS_URL") or "redis://127.0.0.1:56379/0"


async def _db_conn() -> asyncpg.Connection:
    return await asyncpg.connect(_db_dsn(), timeout=5.0)


@dataclass
class AdminCaller:
    user_id: UUID
    aal: str
    roles: list[str]
    permissions: set[str]


async def _require_admin(
    authorization: str | None,
    permission: str,
) -> AdminCaller:
    claims = _decode_jwt_claims(authorization)
    try:
        uid = UUID(str(claims["sub"]))
    except ValueError as exc:
        raise HTTPException(401, "Invalid user subject UUID") from exc

    aal = str(claims.get("aal") or "")
    if aal != "aal2":
        raise HTTPException(403, "AAL2 MFA verification required")

    try:
        conn = await _db_conn()
    except Exception as exc:
        raise HTTPException(503, f"Database unavailable: {exc}") from exc

    try:
        rows = await conn.fetch(
            """
            select a.role_key, rp.permission_key
            from private.admin_role_assignments a
            join private.admin_role_permissions rp on rp.role_key = a.role_key
            where a.user_id = $1
              and a.revoked_at is null
              and a.suspended_at is null
            """,
            uid,
        )
    finally:
        await conn.close()

    if not rows:
        raise HTTPException(403, "Active administrative role required")

    roles = sorted({str(r["role_key"]) for r in rows})
    perms = {str(r["permission_key"]) for r in rows}
    if permission not in perms:
        raise HTTPException(403, f"Missing required permission: {permission}")
    return AdminCaller(user_id=uid, aal=aal, roles=roles, permissions=perms)


def _gpu_telemetry() -> dict[str, Any]:
    nvidia = shutil.which("nvidia-smi")
    if not nvidia:
        return {"available": False, "gpus": []}
    try:
        res = subprocess.run(
            [
                nvidia,
                "--query-gpu=name,memory.total,memory.used,memory.free,utilization.gpu,temperature.gpu",
                "--format=csv,noheader,nounits",
            ],
            capture_output=True,
            text=True,
            timeout=5,
            check=True,
        )
        gpus = []
        for line in res.stdout.strip().splitlines():
            parts = [p.strip() for p in line.split(",")]
            if len(parts) >= 6:
                gpus.append(
                    {
                        "name": parts[0],
                        "vram_total_mib": int(float(parts[1])),
                        "vram_used_mib": int(float(parts[2])),
                        "vram_free_mib": int(float(parts[3])),
                        "utilization_pct": int(float(parts[4])),
                        "temperature_c": int(float(parts[5])),
                    }
                )
        return {"available": bool(gpus), "gpus": gpus}
    except Exception as exc:
        return {"available": False, "gpus": [], "error": str(exc)}


def _ram_telemetry() -> dict[str, Any]:
    class _MemoryStatusEx(ctypes.Structure):
        _fields_ = [
            ("dwLength", ctypes.c_ulong),
            ("dwMemoryLoad", ctypes.c_ulong),
            ("ullTotalPhys", ctypes.c_ulonglong),
            ("ullAvailPhys", ctypes.c_ulonglong),
            ("ullTotalPageFile", ctypes.c_ulonglong),
            ("ullAvailPageFile", ctypes.c_ulonglong),
            ("ullTotalVirtual", ctypes.c_ulonglong),
            ("ullAvailVirtual", ctypes.c_ulonglong),
            ("sullAvailExtendedVirtual", ctypes.c_ulonglong),
        ]

    if os.name == "nt":
        stat = _MemoryStatusEx()
        stat.dwLength = ctypes.sizeof(_MemoryStatusEx)
        ctypes.windll.kernel32.GlobalMemoryStatusEx(ctypes.byref(stat))
        return {
            "total_mib": stat.ullTotalPhys // (1024 * 1024),
            "available_mib": stat.ullAvailPhys // (1024 * 1024),
            "used_pct": stat.dwMemoryLoad,
        }
    return {"total_mib": None, "available_mib": None, "used_pct": None}


_LLAMA_SERVER_PROC: asyncio.subprocess.Process | None = None
_LLAMA_SERVER_MODEL: str | None = None


class LocalModelLoadRequest(BaseModel):
    filename: str
    context_length: int = Field(default=2048, ge=512, le=8192)
    n_gpu_layers: int = Field(default=99, ge=1, le=200)
    port: int = Field(default=18088, ge=1024, le=65535)


class LocalModelInspectRequest(BaseModel):
    action: str = Field(pattern="^(scan|check_vram)$")
    filename: str | None = None
    context_length: int = Field(default=2048, ge=512, le=32768)


class ModelHealthProbeRequest(BaseModel):
    url: str
    allow_local_inference: bool = False


class LocalModelInferRequest(BaseModel):
    filename: str
    prompt: str = Field(min_length=1, max_length=8192)
    context_length: int = Field(default=2048, ge=512, le=8192)
    max_tokens: int = Field(default=64, ge=1, le=512)
    n_gpu_layers: int = Field(default=99, ge=1, le=200)


class UserSuspendRequest(BaseModel):
    suspended: bool
    reason: str = ""


class RoleAssignRequest(BaseModel):
    user_id: UUID
    role_key: str
    organization_id: UUID | None = None
    workspace_id: UUID | None = None


class FeatureConfigRequest(BaseModel):
    scope_type: str = Field(default="global", pattern="^(global|organization|workspace|user|client|role)$")
    scope_id: str = "global"
    client_type: str = Field(default="all", pattern="^(all|web|desktop|android|ios|admin)$")
    role_key: str = "all"
    config_key: str = Field(min_length=1, max_length=128)
    config_value: dict[str, Any] = Field(default_factory=dict)
    enabled: bool = True


class ApiKeyRotateRequest(BaseModel):
    existing_key_id: UUID | None = None
    name: str = Field(default="admin-key", min_length=1, max_length=128)
    scopes: list[str] = Field(default_factory=lambda: ["admin.read"])


class ProviderPolicyUpdateRequest(BaseModel):
    default_mode: str = Field(default="free_local", pattern="^(free_local|free_cloud|hybrid|paid_authorized)$")
    paid_enabled: bool = False
    explicit_consent: bool = False
    allow_fallback_to_paid: bool = False
    daily_spend_limit_usd: float = Field(default=0.0, ge=0.0, le=100000.0)
    monthly_spend_limit_usd: float = Field(default=0.0, ge=0.0, le=1000000.0)
    allowed_providers: list[str] = Field(default_factory=lambda: ["local_llama_cpp", "gemini_free"])


class MaintenanceUpdateRequest(BaseModel):
    maintenance_mode: bool
    draining: bool = False
    reason: str = ""


def _scan_gguf_files() -> list[dict[str, Any]]:
    results: list[dict[str, Any]] = []
    for base in _approved_model_dirs():
        for path in sorted(base.rglob("*.gguf")):
            rel = path.relative_to(base).as_posix()
            size_bytes = path.stat().st_size
            results.append(
                {
                    "filename": path.name,
                    "relative_path": rel,
                    "directory": str(base),
                    "size_gb": round(size_bytes / (1024**3), 3),
                    "size_mib": round(size_bytes / (1024**2), 1),
                    "is_mmproj": "mmproj" in path.name.lower(),
                }
            )
    return results


def _resolve_approved_gguf(filename: str) -> Path:
    if not filename or ".." in filename or "/" in filename or "\\" in filename:
        raise HTTPException(400, "Invalid model filename")
    for base in _approved_model_dirs():
        for path in base.rglob("*.gguf"):
            if path.name == filename and path.resolve().is_relative_to(base):
                return path.resolve()
    raise HTTPException(404, f"Approved GGUF file not found: {filename}")


def install_admin_routes(app: FastAPI) -> None:
    router = APIRouter(prefix="/v1/admin", tags=["admin"])

    @router.get("/capabilities")
    async def get_capabilities(authorization: str | None = Header(default=None)):
        caller = await _require_admin(authorization, "dashboard.read")
        gpu = _gpu_telemetry()
        llama_cli = _llama_executable("llama-completion.exe") or _llama_executable("llama-cli.exe")
        llama_srv = _llama_executable("llama-server.exe")
        return {
            "user_id": str(caller.user_id),
            "roles": caller.roles,
            "permissions": sorted(caller.permissions),
            "capabilities": {
                "gpu_cuda": gpu["available"],
                "llama_cpp_cli": llama_cli is not None,
                "llama_cpp_server": llama_srv is not None,
                "local_models_count": len(_scan_gguf_files()),
                "ollama_disabled": True,
                "free_local_default": True,
                "paid_providers_optional": True,
            },
        }

    @router.get("/telemetry/hardware")
    async def get_hardware_telemetry(authorization: str | None = Header(default=None)):
        await _require_admin(authorization, "telemetry.read")
        disk = shutil.disk_usage(Path.cwd())
        return {
            "cpu_count": os.cpu_count() or 0,
            "ram": _ram_telemetry(),
            "gpu": _gpu_telemetry(),
            "disk": {
                "total_gb": round(disk.total / (1024**3), 2),
                "free_gb": round(disk.free / (1024**3), 2),
            },
        }

    @router.get("/infrastructure/services")
    async def get_infrastructure_services(authorization: str | None = Header(default=None)):
        await _require_admin(authorization, "telemetry.read")
        pg_ok = False
        pg_err = None
        try:
            conn = await _db_conn()
            try:
                await conn.fetchval("select 1")
                pg_ok = True
            finally:
                await conn.close()
        except Exception as exc:
            pg_err = str(exc)

        redis_ok = False
        redis_err = None
        try:
            client = aioredis.from_url(_redis_url(), socket_connect_timeout=2.0)
            try:
                redis_ok = bool(await client.ping())
            finally:
                await client.aclose()
        except Exception as exc:
            redis_err = str(exc)

        llama_srv = _llama_executable("llama-server.exe")
        return {
            "services": [
                {"name": "core-api", "status": "healthy"},
                {"name": "postgresql", "status": "healthy" if pg_ok else "unavailable", "error": pg_err},
                {"name": "redis", "status": "healthy" if redis_ok else "unavailable", "error": redis_err},
                {
                    "name": "llama-cpp",
                    "status": "available" if llama_srv else "unavailable",
                    "binary": str(llama_srv) if llama_srv else None,
                },
            ]
        }

    @router.post("/models/health")
    async def check_model_health(body: ModelHealthProbeRequest, authorization: str | None = Header(default=None)):
        await _require_admin(authorization, "providers.read")
        try:
            return await pinned_http_probe(body.url, allow_local_inference=body.allow_local_inference)
        except SSRFBlockedError as exc:
            raise HTTPException(400, f"SSRF policy blocked probe: {exc}") from exc
        except Exception as exc:
            raise HTTPException(502, f"Health probe failed: {exc}") from exc

    @router.post("/local-models/inspect")
    async def inspect_local_models(body: LocalModelInspectRequest, authorization: str | None = Header(default=None)):
        await _require_admin(authorization, "models.read")
        files = _scan_gguf_files()
        gpu = _gpu_telemetry()
        vram_avail = gpu["gpus"][0]["vram_free_mib"] if gpu["gpus"] else 0

        if body.action == "scan":
            return {
                "action": "scan",
                "context_length": body.context_length,
                "vram_available_mib": vram_avail,
                "files": files,
            }

        if not body.filename:
            raise HTTPException(400, "filename is required for check_vram")
        target = next((f for f in files if f["filename"] == body.filename), None)
        if not target:
            raise HTTPException(404, f"GGUF file not found: {body.filename}")

        # Estimate model weights + KV cache headroom (~18% overhead + context scaling)
        kv_overhead_mib = int((body.context_length / 2048) * 256)
        estimated_required = int(target["size_mib"] * 1.08) + kv_overhead_mib
        fits = vram_avail >= estimated_required
        reason = (
            f"Fits in available VRAM ({vram_avail} MiB >= {estimated_required} MiB)"
            if fits
            else f"Insufficient VRAM: requires ~{estimated_required} MiB, only {vram_avail} MiB free (GPU-only policy, no CPU fallback)"
        )
        return {
            "action": "check_vram",
            "context_length": body.context_length,
            "files": [target],
            "size_gb": target["size_gb"],
            "vram_available_mib": vram_avail,
            "estimated_required_mib": estimated_required,
            "fits_vram": fits,
            "reason": reason,
        }

    @router.post("/local-models/load")
    async def load_local_model(body: LocalModelLoadRequest, authorization: str | None = Header(default=None)):
        global _LLAMA_SERVER_PROC, _LLAMA_SERVER_MODEL
        caller = await _require_admin(authorization, "models.manage")
        model_path = _resolve_approved_gguf(body.filename)
        exe = _llama_executable("llama-server.exe")
        if not exe:
            raise HTTPException(503, "llama-server.exe not found")

        if _LLAMA_SERVER_PROC is not None and _LLAMA_SERVER_PROC.returncode is None:
            _LLAMA_SERVER_PROC.terminate()
            try:
                await asyncio.wait_for(_LLAMA_SERVER_PROC.wait(), timeout=5.0)
            except asyncio.TimeoutError:
                _LLAMA_SERVER_PROC.kill()
                await _LLAMA_SERVER_PROC.wait()
            _LLAMA_SERVER_PROC = None
            _LLAMA_SERVER_MODEL = None

        gpu = _gpu_telemetry()
        vram_avail = gpu["gpus"][0]["vram_free_mib"] if gpu["gpus"] else 0
        est_mib = int((model_path.stat().st_size / (1024**2)) * 1.08) + int((body.context_length / 2048) * 256)
        if vram_avail < est_mib:
            raise HTTPException(409, f"Insufficient VRAM ({vram_avail} MiB < {est_mib} MiB required)")

        _LLAMA_SERVER_PROC = await asyncio.create_subprocess_exec(
            str(exe),
            "-m",
            str(model_path),
            "-ngl",
            str(body.n_gpu_layers),
            "-c",
            str(body.context_length),
            "--port",
            str(body.port),
            "--host",
            "127.0.0.1",
            stdout=asyncio.subprocess.DEVNULL,
            stderr=asyncio.subprocess.DEVNULL,
        )
        _LLAMA_SERVER_MODEL = body.filename
        conn = await _db_conn()
        try:
            await conn.execute(
                "insert into public.audit_events (actor_user_id, event_type, metadata) values ($1, 'admin.local_model_loaded', $2::jsonb)",
                caller.user_id,
                json.dumps({"filename": body.filename, "port": body.port, "pid": _LLAMA_SERVER_PROC.pid}),
            )
        finally:
            await conn.close()
        return {"loaded": True, "filename": body.filename, "pid": _LLAMA_SERVER_PROC.pid, "port": body.port}

    @router.post("/local-models/unload")
    async def unload_local_model(authorization: str | None = Header(default=None)):
        global _LLAMA_SERVER_PROC, _LLAMA_SERVER_MODEL
        caller = await _require_admin(authorization, "models.manage")
        unloaded_model = _LLAMA_SERVER_MODEL
        if _LLAMA_SERVER_PROC is not None and _LLAMA_SERVER_PROC.returncode is None:
            _LLAMA_SERVER_PROC.terminate()
            try:
                await asyncio.wait_for(_LLAMA_SERVER_PROC.wait(), timeout=5.0)
            except asyncio.TimeoutError:
                _LLAMA_SERVER_PROC.kill()
                await _LLAMA_SERVER_PROC.wait()
        _LLAMA_SERVER_PROC = None
        _LLAMA_SERVER_MODEL = None
        conn = await _db_conn()
        try:
            await conn.execute(
                "insert into public.audit_events (actor_user_id, event_type, metadata) values ($1, 'admin.local_model_unloaded', $2::jsonb)",
                caller.user_id,
                json.dumps({"filename": unloaded_model}),
            )
        finally:
            await conn.close()
        return {"unloaded": True, "filename": unloaded_model}

    @router.post("/local-models/infer")
    async def run_local_model_inference(body: LocalModelInferRequest, authorization: str | None = Header(default=None)):
        await _require_admin(authorization, "models.manage")
        model_path = _resolve_approved_gguf(body.filename)
        exe = _llama_executable("llama-completion.exe")
        if not exe:
            raise HTTPException(503, "llama-completion.exe not found")

        gpu = _gpu_telemetry()
        vram_avail = gpu["gpus"][0]["vram_free_mib"] if gpu["gpus"] else 0
        est_mib = int((model_path.stat().st_size / (1024**2)) * 1.08) + int((body.context_length / 2048) * 256)
        if vram_avail < est_mib:
            raise HTTPException(409, f"Insufficient VRAM ({vram_avail} MiB < {est_mib} MiB required)")

        t0 = time.monotonic()
        proc = await asyncio.create_subprocess_exec(
            str(exe),
            "-m",
            str(model_path),
            "-ngl",
            str(body.n_gpu_layers),
            "-c",
            str(body.context_length),
            "-n",
            str(body.max_tokens),
            "-no-cnv",
            "-p",
            body.prompt,
            stdout=asyncio.subprocess.PIPE,
            stderr=asyncio.subprocess.PIPE,
        )
        try:
            stdout, stderr = await asyncio.wait_for(proc.communicate(), timeout=60.0)
        except asyncio.TimeoutError:
            proc.kill()
            await proc.wait()
            raise HTTPException(504, "Local inference timed out and was cancelled")

        elapsed_ms = round((time.monotonic() - t0) * 1000, 1)
        if proc.returncode != 0:
            raise HTTPException(500, f"llama.cpp exited with code {proc.returncode}: {stderr.decode(errors='replace')[-400:]}")
        return {
            "model": body.filename,
            "output": stdout.decode(errors="replace").strip(),
            "elapsed_ms": elapsed_ms,
            "gpu_layers": body.n_gpu_layers,
            "context_length": body.context_length,
        }

    @router.get("/overview")
    async def get_overview(authorization: str | None = Header(default=None)):
        await _require_admin(authorization, "dashboard.read")
        conn = await _db_conn()
        try:
            counts = await conn.fetchrow(
                """
                select
                  (select count(*) from public.profiles) as users,
                  (select count(*) from public.workspaces) as workspaces,
                  (select count(*) from private.aai_agent_identities) as agents,
                  (select count(*) from private.objective_intakes) as objectives,
                  (select count(*) from private.workflow_definitions) as workflows,
                  (select count(*) from public.audit_events) as audit_events
                """
            )
            maint = await conn.fetchrow("select maintenance_mode, draining from private.admin_maintenance_state where id = true")
        finally:
            await conn.close()
        return {
            "counts": dict(counts) if counts else {},
            "maintenance": dict(maint) if maint else {"maintenance_mode": False, "draining": False},
            "gpu": _gpu_telemetry(),
        }

    @router.get("/users")
    async def list_users(limit: int = Query(default=50, ge=1, le=200), authorization: str | None = Header(default=None)):
        await _require_admin(authorization, "users.read")
        conn = await _db_conn()
        try:
            rows = await conn.fetch(
                """
                select u.id, u.email, u.created_at, u.banned_until, p.display_name,
                       coalesce(array_agg(distinct a.role_key) filter (where a.revoked_at is null), '{}') as admin_roles
                from auth.users u
                left join public.profiles p on p.user_id = u.id
                left join private.admin_role_assignments a on a.user_id = u.id
                group by u.id, u.email, u.created_at, u.banned_until, p.display_name
                order by u.created_at desc
                limit $1
                """,
                limit,
            )
        finally:
            await conn.close()
        return {"users": [dict(r) for r in rows]}

    @router.post("/users/{user_id}/suspend")
    async def suspend_user(user_id: UUID, body: UserSuspendRequest, authorization: str | None = Header(default=None)):
        caller = await _require_admin(authorization, "users.manage")
        conn = await _db_conn()
        try:
            async with conn.transaction():
                await conn.execute(
                    "update private.admin_role_assignments set suspended_at = case when $2 then now() else null end where user_id = $1 and revoked_at is null",
                    user_id,
                    body.suspended,
                )
                await conn.execute(
                    "insert into public.audit_events (actor_user_id, event_type, metadata) values ($1, 'admin.user_suspension_changed', $2::jsonb)",
                    caller.user_id,
                    json.dumps({"target_user_id": str(user_id), "suspended": body.suspended, "reason": body.reason}),
                )
        except asyncpg.PostgresError as exc:
            raise HTTPException(409, str(exc)) from exc
        finally:
            await conn.close()
        return {"user_id": str(user_id), "suspended": body.suspended}

    @router.post("/roles/assign")
    async def assign_role(body: RoleAssignRequest, authorization: str | None = Header(default=None)):
        caller = await _require_admin(authorization, "roles.assign")
        conn = await _db_conn()
        try:
            async with conn.transaction():
                await conn.execute(
                    """
                    insert into private.admin_role_assignments (user_id, role_key, organization_id, workspace_id, assigned_by)
                    values ($1, $2, $3, $4, $5)
                    on conflict do nothing
                    """,
                    body.user_id,
                    body.role_key,
                    body.organization_id,
                    body.workspace_id,
                    caller.user_id,
                )
        finally:
            await conn.close()
        return {"assigned": True, "user_id": str(body.user_id), "role_key": body.role_key}

    @router.get("/workspaces")
    async def list_workspaces(limit: int = Query(default=50, ge=1, le=200), authorization: str | None = Header(default=None)):
        await _require_admin(authorization, "workspaces.read")
        conn = await _db_conn()
        try:
            rows = await conn.fetch(
                "select id, name, kind, organization_id, created_at from public.workspaces order by created_at desc limit $1",
                limit,
            )
        finally:
            await conn.close()
        return {"workspaces": [dict(r) for r in rows]}

    @router.get("/objectives")
    async def list_objectives(limit: int = Query(default=50, ge=1, le=200), authorization: str | None = Header(default=None)):
        await _require_admin(authorization, "objectives.read")
        conn = await _db_conn()
        try:
            rows = await conn.fetch(
                "select id, workspace_id, status, created_at from private.objective_intakes order by created_at desc limit $1",
                limit,
            )
        finally:
            await conn.close()
        return {"objectives": [dict(r) for r in rows]}

    @router.post("/objectives/{objective_id}/cancel")
    async def cancel_objective(objective_id: UUID, authorization: str | None = Header(default=None)):
        caller = await _require_admin(authorization, "objectives.cancel")
        conn = await _db_conn()
        try:
            async with conn.transaction():
                row = await conn.fetchrow(
                    "update private.objective_intakes set status = 'cancelled' where id = $1 returning id, status",
                    objective_id,
                )
                if not row:
                    raise HTTPException(404, "Objective not found")
                await conn.execute(
                    "insert into public.audit_events (actor_user_id, event_type, metadata) values ($1, 'admin.objective_cancelled', $2::jsonb)",
                    caller.user_id,
                    json.dumps({"objective_id": str(objective_id)}),
                )
        finally:
            await conn.close()
        return {"objective_id": str(objective_id), "status": "cancelled"}

    @router.get("/agents")
    async def list_agents(limit: int = Query(default=50, ge=1, le=200), authorization: str | None = Header(default=None)):
        await _require_admin(authorization, "agents.read")
        conn = await _db_conn()
        try:
            agents = await conn.fetch("select * from private.aai_agent_identities order by created_at desc limit $1", limit)
            teams = await conn.fetch("select * from private.agent_teams order by created_at desc limit $1", limit)
        finally:
            await conn.close()
        return {"agents": [dict(r) for r in agents], "teams": [dict(r) for r in teams]}

    @router.get("/workflows")
    async def list_workflows(limit: int = Query(default=50, ge=1, le=200), authorization: str | None = Header(default=None)):
        await _require_admin(authorization, "workflows.read")
        conn = await _db_conn()
        try:
            defs = await conn.fetch("select * from private.workflow_definitions order by created_at desc limit $1", limit)
            execs = await conn.fetch("select * from private.workflow_executions order by created_at desc limit $1", limit)
        finally:
            await conn.close()
        return {"definitions": [dict(r) for r in defs], "executions": [dict(r) for r in execs]}

    @router.get("/usage")
    async def get_usage(authorization: str | None = Header(default=None)):
        await _require_admin(authorization, "usage.read")
        conn = await _db_conn()
        try:
            accounts = await conn.fetch("select * from public.ai_free_accounts limit 50")
            health = await conn.fetch("select * from public.ai_provider_account_health limit 50")
        finally:
            await conn.close()
        return {
            "free_accounts": redact_secrets([dict(r) for r in accounts]),
            "provider_health": [dict(r) for r in health],
        }

    @router.get("/features")
    async def list_features(authorization: str | None = Header(default=None)):
        await _require_admin(authorization, "features.read")
        conn = await _db_conn()
        try:
            rows = await conn.fetch("select * from private.admin_feature_configs order by updated_at desc")
        finally:
            await conn.close()
        return {"features": [dict(r) for r in rows]}

    @router.put("/features")
    async def upsert_feature(body: FeatureConfigRequest, authorization: str | None = Header(default=None)):
        caller = await _require_admin(authorization, "features.manage")
        conn = await _db_conn()
        try:
            row = await conn.fetchrow(
                """
                insert into private.admin_feature_configs
                  (scope_type, scope_id, client_type, role_key, config_key, config_value, enabled, updated_by)
                values ($1, $2, $3, $4, $5, $6::jsonb, $7, $8)
                on conflict (scope_type, scope_id, client_type, role_key, config_key)
                do update set
                  config_value = excluded.config_value,
                  enabled = excluded.enabled,
                  version = private.admin_feature_configs.version + 1,
                  updated_by = excluded.updated_by,
                  updated_at = now()
                returning *
                """,
                body.scope_type,
                body.scope_id,
                body.client_type,
                body.role_key,
                body.config_key,
                json.dumps(body.config_value),
                body.enabled,
                caller.user_id,
            )
        finally:
            await conn.close()
        return {"feature": dict(row)}

    @router.get("/api-keys")
    async def list_api_keys(authorization: str | None = Header(default=None)):
        await _require_admin(authorization, "api_keys.read")
        conn = await _db_conn()
        try:
            rows = await conn.fetch(
                "select id, name, key_prefix, scopes, organization_id, workspace_id, revoked_at, expires_at, created_at from private.admin_api_keys order by created_at desc"
            )
        finally:
            await conn.close()
        return {"api_keys": [dict(r) for r in rows]}

    @router.post("/api-keys/rotate")
    async def rotate_api_key(body: ApiKeyRotateRequest, authorization: str | None = Header(default=None)):
        caller = await _require_admin(authorization, "api_keys.rotate")
        raw_secret = f"tfk_{secrets.token_urlsafe(32)}"
        prefix = raw_secret[:12]
        digest = hashlib.sha256(raw_secret.encode("utf-8")).hexdigest()
        claims = json.dumps({"sub": str(caller.user_id), "role": "authenticated", "aal": caller.aal})
        conn = await _db_conn()
        try:
            async with conn.transaction():
                await conn.execute("select set_config('request.jwt.claim.sub', $1, true)", str(caller.user_id))
                await conn.execute("select set_config('request.jwt.claims', $1, true)", claims)
                new_id = await conn.fetchval(
                    "select public.admin_rotate_api_key($1, $2, $3, $4, $5)",
                    body.existing_key_id,
                    body.name,
                    prefix,
                    digest,
                    body.scopes,
                )
        finally:
            await conn.close()
        return {"id": str(new_id), "key_prefix": prefix, "secret": raw_secret}

    @router.get("/audit-events")
    async def list_audit_events(limit: int = Query(default=50, ge=1, le=200), authorization: str | None = Header(default=None)):
        await _require_admin(authorization, "audit.read")
        conn = await _db_conn()
        try:
            rows = await conn.fetch(
                "select id, actor_user_id, workspace_id, event_type, metadata, created_at from public.audit_events order by created_at desc limit $1",
                limit,
            )
        finally:
            await conn.close()
        return {"events": redact_secrets([dict(r) for r in rows])}

    @router.get("/providers/policy")
    async def get_platform_provider_policy(authorization: str | None = Header(default=None)):
        await _require_admin(authorization, "providers.read")
        conn = await _db_conn()
        try:
            row = await conn.fetchrow(
                "select * from private.provider_routing_policies where scope_type = 'platform' and scope_id = 'global'"
            )
        finally:
            await conn.close()
        return {"policy": dict(row) if row else {}}

    @router.put("/providers/policy")
    async def update_platform_provider_policy(body: ProviderPolicyUpdateRequest, authorization: str | None = Header(default=None)):
        caller = await _require_admin(authorization, "providers.manage")
        if body.paid_enabled and not body.explicit_consent:
            raise HTTPException(400, "Explicit authorization consent required before enabling paid providers")
        conn = await _db_conn()
        try:
            async with conn.transaction():
                row = await conn.fetchrow(
                    """
                    insert into private.provider_routing_policies
                      (scope_type, scope_id, default_mode, paid_enabled, explicit_consent_at, explicit_consent_by,
                       allow_fallback_to_paid, daily_spend_limit_usd, monthly_spend_limit_usd, allowed_providers, updated_by)
                    values ('platform', 'global', $1, $2, case when $2 and $3 then now() else null end,
                            case when $2 and $3 then $4::uuid else null::uuid end, $5, $6, $7, $8, $4::uuid)
                    on conflict (scope_type, scope_id)
                    do update set
                      default_mode = excluded.default_mode,
                      paid_enabled = excluded.paid_enabled,
                      explicit_consent_at = case when excluded.paid_enabled and $3 then coalesce(private.provider_routing_policies.explicit_consent_at, now()) else null end,
                      explicit_consent_by = case when excluded.paid_enabled and $3 then $4::uuid else null::uuid end,
                      allow_fallback_to_paid = excluded.allow_fallback_to_paid,
                      daily_spend_limit_usd = excluded.daily_spend_limit_usd,
                      monthly_spend_limit_usd = excluded.monthly_spend_limit_usd,
                      allowed_providers = excluded.allowed_providers,
                      updated_by = $4::uuid,
                      updated_at = now()
                    returning *
                    """,
                    body.default_mode,
                    body.paid_enabled,
                    body.explicit_consent,
                    caller.user_id,
                    body.allow_fallback_to_paid,
                    body.daily_spend_limit_usd,
                    body.monthly_spend_limit_usd,
                    body.allowed_providers,
                )
                await conn.execute(
                    "insert into public.audit_events (actor_user_id, event_type, metadata) values ($1, 'admin.provider_policy_updated', $2::jsonb)",
                    caller.user_id,
                    json.dumps({"default_mode": body.default_mode, "paid_enabled": body.paid_enabled}),
                )
        finally:
            await conn.close()
        return {"policy": dict(row)}

    @router.get("/training")
    async def list_training_runs(limit: int = Query(default=50, ge=1, le=200), authorization: str | None = Header(default=None)):
        await _require_admin(authorization, "models.read")
        conn = await _db_conn()
        try:
            rows = await conn.fetch("select * from private.model_training_runs order by created_at desc limit $1", limit)
        finally:
            await conn.close()
        return {"training_runs": [dict(r) for r in rows]}

    @router.get("/maintenance")
    async def get_maintenance(authorization: str | None = Header(default=None)):
        await _require_admin(authorization, "dashboard.read")
        conn = await _db_conn()
        try:
            row = await conn.fetchrow("select * from private.admin_maintenance_state where id = true")
        finally:
            await conn.close()
        return {"maintenance": dict(row) if row else {}}

    @router.post("/maintenance")
    async def update_maintenance(body: MaintenanceUpdateRequest, authorization: str | None = Header(default=None)):
        caller = await _require_admin(authorization, "maintenance.manage")
        conn = await _db_conn()
        try:
            async with conn.transaction():
                row = await conn.fetchrow(
                    """
                    update private.admin_maintenance_state
                    set maintenance_mode = $1, draining = $2, reason = $3, updated_by = $4, updated_at = now()
                    where id = true
                    returning *
                    """,
                    body.maintenance_mode,
                    body.draining,
                    body.reason,
                    caller.user_id,
                )
                await conn.execute(
                    "insert into public.audit_events (actor_user_id, event_type, metadata) values ($1, 'admin.maintenance_updated', $2::jsonb)",
                    caller.user_id,
                    json.dumps({"maintenance_mode": body.maintenance_mode, "draining": body.draining, "reason": body.reason}),
                )
        finally:
            await conn.close()
        return {"maintenance": dict(row) if row else {}}

    app.include_router(router)
