"""ThinkFrame AI Admin Control API (/v1/admin/*)."""

from __future__ import annotations

import asyncio
from decimal import Decimal
from datetime import datetime
from contextlib import asynccontextmanager
import httpx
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
from urllib.parse import urlsplit
from uuid import UUID

import asyncpg
import redis.asyncio as aioredis
from worker_secret import worker_secret
from fastapi import APIRouter, FastAPI, Depends, HTTPException, Query
from pydantic import BaseModel, Field, StrictBool

from fastapi import Request, Response
from admin_merge import MergeAction, queue as merge_queue, send as send_merge
from admin_downloads import Transfer, checked_identity, sources, stage
from admin_ssrf import SSRFBlockedError, pinned_http_probe


_SECRET_KEY_RE = re.compile(
    r"(secret|token|password|passwd|api_key|apikey|authorization|cookie|private_key|credential|service_role|prompt|ciphertext|passphrase|raw_input|message_body)",
    re.IGNORECASE,
)
_SECRET_VALUE_RE = re.compile(r"(Bearer\s+[A-Za-z0-9._\-]+|AIza[0-9A-Za-z\-_]{20,}|sk-[A-Za-z0-9_-]{16,}|tfk_[A-Za-z0-9_-]{16,}|eyJ[\w-]+\.[\w-]+\.[\w-]+)")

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
    if os.name != "nt":
        name = name.removesuffix(".exe")
    bin_dir = Path(os.getenv("THINKFRAME_LLAMA_BIN_DIR", _DEFAULT_LLAMA_BIN_DIR))
    candidate = bin_dir / name
    if candidate.is_file() and os.access(candidate, os.X_OK):
        return candidate
    found = shutil.which(name)
    return Path(found) if found else None


def _db_dsn() -> str:
    try:
        dsn = worker_secret("ADMIN_DATABASE_URL")
        if os.getenv("THINKFRAME_LOCAL_ADMIN_ONLY")=="true":
            target = urlsplit(dsn)
            if (target.scheme not in ("postgres","postgresql") or target.hostname!="127.0.0.1"
                    or target.port!=54322 or target.query or target.fragment
                    or not target.username or not target.password):
                raise ValueError
        else:
            dsn = dsn or os.getenv("DATABASE_URL")
    except ValueError:
        raise HTTPException(503,"Control database configuration unavailable") from None
    if not dsn:
        raise HTTPException(503, "Control database not configured")
    return dsn


def _redis_url() -> str:
    if os.getenv("THINKFRAME_REDIS_ENABLED")=="true":
        from redis_coordination import SOCKET
        return "unix://"+SOCKET
    return os.getenv("REDIS_URL") or "redis://127.0.0.1:56379/0"


async def _db_conn() -> asyncpg.Connection:
    try:
        return await asyncpg.connect(_db_dsn(), timeout=5.0, command_timeout=15.0)
    except (OSError, ValueError, asyncpg.PostgresError):
        raise HTTPException(503, "Control database unavailable") from None


@dataclass
class AdminCaller:
    user_id: UUID
    aal: str
    roles: list[str]
    permissions: set[str]


async def _require_admin(uid: UUID, permission: str) -> AdminCaller:
    # These routes operate on the entire platform. Scoped grants alone
    # cannot authorize global inspection, mutation or role delegation.
    conn = await _db_conn()
    try:
        rows = await conn.fetch(
            """
            select a.role_key, rp.permission_key
            from private.admin_role_assignments a
            join private.admin_role_permissions rp on rp.role_key = a.role_key
            where a.user_id = $1 and private.admin_account_active(a.user_id)
              and a.revoked_at is null
              and a.suspended_at is null
              and a.organization_id is null and a.workspace_id is null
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
    return AdminCaller(user_id=uid, aal="aal2", roles=roles, permissions=perms)


async def _lock_platform_permission(conn, actor, permission):
    """Serialize sensitive writes with account suspension and grant revocation."""
    if not await conn.fetchval("""
        select 1 from private.admin_role_assignments a
        join private.admin_role_permissions p using(role_key)
        join auth.users u on u.id=a.user_id
        where a.user_id=$1 and a.organization_id is null and a.workspace_id is null
          and a.revoked_at is null and a.suspended_at is null
          and p.permission_key=$2 and private.admin_account_active(a.user_id)
        order by a.id limit 1 for share of a,p,u
    """, actor, permission):
        raise HTTPException(403, "Platform permission changed")


async def _guard_role_change(conn, actor, target, permission, role=None):
    if actor == target:
        raise HTTPException(403, "Self-administration denied")
    await conn.execute("select pg_advisory_xact_lock(hashtext('thinkframe_admin_owner_lock'))")
    grants = await conn.fetch("""
        select a.role_key, r.rank, rp.permission_key
        from private.admin_role_assignments a
        join private.admin_roles r using (role_key)
        join private.admin_role_permissions rp using (role_key)
        where a.user_id=$1 and a.organization_id is null and a.workspace_id is null
          and private.admin_account_active(a.user_id)
          and a.revoked_at is null and a.suspended_at is null for share of a,r,rp
    """, actor)
    permissions = {g["permission_key"] for g in grants}
    if permission not in permissions:
        raise HTTPException(403, "Administrative grant unavailable")
    owner = any(g["role_key"] == "owner" for g in grants)
    rank = max(g["rank"] for g in grants)
    targets = await conn.fetch("""
        select a.id,a.updated_at,r.rank,a.suspended_at from private.admin_role_assignments a
        join private.admin_roles r using (role_key)
        where user_id=$1 and revoked_at is null for update of a
    """, target)
    if not owner and any(t["rank"] >= rank for t in targets):
        raise HTTPException(403, "Target exceeds administrative authority")
    if role is None:
        if not targets:
            raise HTTPException(404, "No administrative assignments")
        return targets
    if any(t["suspended_at"] is not None for t in targets):
        raise HTTPException(409, "Resolve suspended assignments before granting roles")
    requested = await conn.fetch("""
        select r.rank, rp.permission_key from private.admin_roles r
        join private.admin_role_permissions rp using (role_key) where role_key=$1 for share of r,rp
    """, role)
    if not requested or (not owner and any(
            r["rank"] >= rank or r["permission_key"] not in permissions for r in requested)):
        raise HTTPException(403, "Role exceeds delegation authority")
    return sorted(r["permission_key"] for r in requested)


def _gpu_telemetry() -> dict[str, Any]:
    nvidia = shutil.which("nvidia-smi")
    if not nvidia:
        return {"available": False, "gpus": []}
    try:
        res = subprocess.run(
            [
                nvidia,
                "--query-gpu=name,memory.total,memory.used,memory.free,utilization.gpu,temperature.gpu,uuid",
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
            if len(parts)==7 and re.fullmatch(r"GPU-[a-fA-F0-9-]{36}",parts[6]):
                if not all(value.isdecimal() for value in parts[1:4]):
                    continue
                gpus.append(
                    {
                        "name": parts[0], "uuid":parts[6],
                        "vram_total_mib": int(float(parts[1])),
                        "vram_used_mib": int(float(parts[2])),
                        "vram_free_mib": int(float(parts[3])),
                        "utilization_pct": int(parts[4]) if parts[4].isdecimal() else None,
                        "temperature_c": int(parts[5]) if parts[5].isdecimal() else None,
                    }
                )
        return {"available": bool(gpus), "gpus": gpus}
    except Exception as exc:
        return {"available": False, "gpus": [], "error": "Service unavailable"}


# Coalesce overlapping read-only probes. Model admission always samples afresh.
_gpu_sample = None
_gpu_sample_lock = asyncio.Lock()


async def _reported_gpu():
    global _gpu_sample
    async with _gpu_sample_lock:
        if _gpu_sample is None or time.monotonic() - _gpu_sample[0] >= 3:
            result = await asyncio.to_thread(_gpu_telemetry)
            _gpu_sample = (time.monotonic(), result)
        return _gpu_sample[1]


def _cpu_snapshot():
    group = Path("/sys/fs/cgroup")
    if (group / "cpu.max").is_file():
        quota, period = (group / "cpu.max").read_text().split()
        capacity = len(os.sched_getaffinity(0))
        if quota != "max":
            capacity = min(capacity, int(quota) / int(period))
        usage = dict(line.split() for line in (group / "cpu.stat").read_text().splitlines())
        return "cgroup", int(usage["usage_usec"]), time.monotonic_ns() / 1000, capacity
    if os.name == "nt":
        idle, kernel, user = ctypes.c_uint64(), ctypes.c_uint64(), ctypes.c_uint64()
        if not ctypes.windll.kernel32.GetSystemTimes(ctypes.byref(idle),ctypes.byref(kernel),ctypes.byref(user)):
            raise OSError
        total = kernel.value + user.value
        return "host", total - idle.value, total, 1
    ticks = [int(n) for n in Path("/proc/stat").read_text().splitlines()[0].split()[1:9]]
    return "host", sum(ticks)-ticks[3]-ticks[4], sum(ticks), 1


async def _cpu_usage():
    try:
        scope, usage, start, capacity = await asyncio.to_thread(_cpu_snapshot)
        await asyncio.sleep(0.35)
        source, current, end, limit = await asyncio.to_thread(_cpu_snapshot)
        if source==scope and capacity==limit and capacity>0 and current>=usage and end>start:
            percent = 100 * (current-usage) / ((end-start)*capacity)
            return {"scope":scope, "used_pct":round(min(percent,100),1)}
    except (ValueError, OSError, AttributeError, KeyError, IndexError, ZeroDivisionError):
        pass
    return {"scope":None, "used_pct":None}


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
        if not ctypes.windll.kernel32.GlobalMemoryStatusEx(ctypes.byref(stat)):
            return {"total_mib":None,"available_mib":None,"used_pct":None}
        return {
            "total_mib": stat.ullTotalPhys // (1024 * 1024),
            "available_mib": stat.ullAvailPhys // (1024 * 1024),
            "used_pct": stat.dwMemoryLoad,
        }
    try:
        memory = {line.split(":")[0]: int(line.split()[1]) * 1024 for line in
                  Path("/proc/meminfo").read_text().splitlines() if line.startswith(("MemTotal:", "MemAvailable:"))}
        total, free = memory["MemTotal"], memory["MemAvailable"]
        group = Path("/sys/fs/cgroup")
        if (group / "memory.max").is_file():
            maximum = (group / "memory.max").read_text().strip()
            if maximum.isdecimal():
                total = min(total, int(maximum))
                free = min(free, max(0, int(maximum) - int((group / "memory.current").read_text())))
        return {"total_mib": total // 1048576, "available_mib": free // 1048576,
                "used_pct": round(100 * (total - free) / total, 1)}
    except (OSError, KeyError, IndexError, ValueError, ZeroDivisionError):
        return {"total_mib": None, "available_mib": None, "used_pct": None}


_LLAMA_SERVER_PROC: asyncio.subprocess.Process | None = None
_LLAMA_SERVER_MODEL: str | None = None


_LLAMA_LOCK = asyncio.Lock()
@dataclass(frozen=True, repr=False)
class LocalEndpoint:
    port: int
    alias: str
    model_id: str
    authorization: str
    publication: datetime | None = None
    catalog_id: str | None = None
    display_name: str = "Local llama.cpp"

    @property
    def headers(self):
        return {"Authorization":"Bearer "+self.authorization} if self.authorization else {}


_serving: LocalEndpoint | None = None


async def local_endpoint(conn, actor):
    if _LLAMA_SERVER_PROC is None:
        # An independently operated server must be configured explicitly.
        port = os.getenv("LLAMA_SERVER_PORT","")
        if port.isdecimal() and 1024 <= int(port) <= 65535:
            return LocalEndpoint(int(port),"local","local",os.getenv("LLAMA_API_KEY",""))
        return None
    endpoint = _serving
    if not endpoint or _LLAMA_SERVER_PROC.returncode is not None:
        return None
    from hf_models import catalog_actor_allowed
    if not catalog_actor_allowed(actor):
        return None
    if not await conn.fetchval("""
        select 1 from private.local_catalog_publications
        where model_id=$1 and published_at=$2
    """,endpoint.catalog_id,endpoint.publication):
        return None
    return endpoint if endpoint is _serving else None


async def _stop_server():
    global _LLAMA_SERVER_PROC, _LLAMA_SERVER_MODEL, _serving
    proc = _LLAMA_SERVER_PROC
    if proc and proc.returncode is None:
        try:
            proc.terminate()
            await asyncio.wait_for(proc.wait(), timeout=5)
        except asyncio.TimeoutError:
            proc.kill()
            await proc.wait()
        except ProcessLookupError:
            await proc.wait()
    _LLAMA_SERVER_PROC = _LLAMA_SERVER_MODEL = _serving = None


@asynccontextmanager
async def _model_lifespan(app):
    try:
        yield
    finally:
        async with _LLAMA_LOCK:
            await _stop_server()


async def _await_model(proc, port, alias, secret):
    async with httpx.AsyncClient(timeout=2, trust_env=False) as client:
        async with asyncio.timeout(120):
            while proc.returncode is None:
                try:
                    models_url = f"http://127.0.0.1:{port}/v1/models"
                    result = await client.get(models_url, headers={"Authorization":"Bearer "+secret})
                    if result.status_code == 200 and any(
                        row.get("id") == alias for row in result.json().get("data", [])
                    ):
                        if (await client.get(models_url)).status_code not in (401,403):
                            raise HTTPException(503,"Managed runtime does not enforce authentication")
                        health = await client.get(f"http://127.0.0.1:{port}/health",headers={"Authorization":"Bearer "+secret})
                        if health.status_code == 200 and proc.returncode is None:
                            return
                except (httpx.HTTPError, ValueError):
                    pass
                await asyncio.sleep(0.5)
    raise HTTPException(503, "Local server exited during startup")


class ModelResources(BaseModel):
    gpu_uuid: str | None = Field(default=None,pattern=r"^GPU-[a-fA-F0-9-]{36}$")
    threads: int | None = Field(default=None, strict=True, ge=1, le=256)
    min_free_ram_mib: int = Field(default=0, strict=True, ge=0, le=1048576)
    reserve_vram_mib: int = Field(default=0, strict=True, ge=0, le=1048576)


def _cpu_slots():
    try:
        slots = len(os.sched_getaffinity(0))
    except (AttributeError, OSError):
        slots = os.cpu_count() or 1
    try:
        quota, period = Path("/sys/fs/cgroup/cpu.max").read_text().split()
        if quota.isdecimal() and int(period) > 0:
            slots = min(slots, max(1, int(quota) // int(period)))
    except (ValueError, OSError):
        pass
    return max(1, slots)


def _admitted_devices(gpu):
    devices = gpu["gpus"]
    visible = os.getenv("CUDA_VISIBLE_DEVICES")
    if visible is None:
        return devices
    # Do not reinterpret an operator's CUDA ordinals as nvidia-smi indices.
    ids = [value.strip() for value in visible.split(",")]
    if any(not re.fullmatch(r"GPU-[a-fA-F0-9-]{36}", value) for value in ids):
        return []
    return sorted((g for g in devices if g["uuid"] in ids),key=lambda g:ids.index(g["uuid"]))


def _resource_check(body, model_path, gpu):
    device = next((d for d in _admitted_devices(gpu) if not body.gpu_uuid or d["uuid"]==body.gpu_uuid),None)
    free = device["vram_free_mib"] if device else None
    available = _ram_telemetry()["available_mib"]
    estimate = int(model_path.stat().st_size / 1048576 * 1.08) + body.context_length // 8
    required = estimate + body.reserve_vram_mib
    issues = []
    if free is None:
        issues.append("GPU memory telemetry unavailable")
    elif free < required:
        issues.append(f"Need approximately {required} MiB VRAM including reserve, {free} MiB free")
    if body.min_free_ram_mib and (available is None or available < body.min_free_ram_mib):
        issues.append("Free RAM threshold cannot be met")
    if body.threads and body.threads > _cpu_slots():
        issues.append("Thread count exceeds CPU allocation")
    return {"gpu_uuid":device["uuid"] if device else None, "estimated_required_mib":required, "fits_vram":free is not None and free >= required,
            "admissible":not issues, "reason":" · ".join(issues) or f"Resource check passed for approximately {required} MiB VRAM including reserve"}


def _resource_arguments(body, model_path):
    result = _resource_check(body, model_path, _gpu_telemetry())
    if not result["admissible"]:
        raise HTTPException(409, result["reason"])
    args = ["--threads", str(body.threads), "--threads-batch", str(body.threads)] if body.threads else []
    # Do not pass database credentials, BYOK encryption material or service keys
    # into the native inference process.
    env = {k:v for k,v in os.environ.items() if k.upper() in {
        "PATH","SYSTEMROOT","WINDIR","TEMP","TMP","TMPDIR","HOME","USERPROFILE",
        "LD_LIBRARY_PATH","CUDA_PATH","NVIDIA_VISIBLE_DEVICES","NVIDIA_DRIVER_CAPABILITIES",
        "LANG","LC_ALL"
    }}
    env["CUDA_VISIBLE_DEVICES"] = result["gpu_uuid"]
    return args,env


class ObjectiveCancellation(BaseModel, extra="forbid"):
    workspace_id: UUID
    expected_version: int = Field(strict=True,ge=1,le=16)
    reason: str = Field(min_length=1,max_length=256)


class SchedulePause(BaseModel, extra="forbid"):
    workspace_id: UUID
    revision: int = Field(strict=True, ge=1, le=2147483646)
    runs_created: int = Field(strict=True, ge=0, le=99)
    reason: str = Field(min_length=1, max_length=256)


class JobCancellation(BaseModel, extra="forbid"):
    workspace_id: UUID
    kind: str = Field(pattern="^(agent_run|team_run|workflow_run)$")
    fence: int = Field(strict=True, ge=0, le=9007199254740991)
    reason: str = Field(min_length=1, max_length=256)


async def _request_job_cancellation(conn, job_id):
    # Called with the exact authorized job locked. Retain running leases and
    # let workers reconcile effects rather than manufacturing a terminal result.
    await conn.execute("""
        with changed as (
          update private.durable_jobs set cancel_requested_at=clock_timestamp(),
            updated_at=clock_timestamp(),
            state=case when state='queued' then 'cancelled' else state end,
            finished_at=case when state='queued' then clock_timestamp() else null end,
            error_code=case when state='queued' then 'CANCELLED' else null end
          where id=$1 and cancel_requested_at is null and state in ('queued','running')
          returning durable_jobs as job
        ) select private.record_job_event(job,'CANCEL_REQUESTED') from changed
    """, job_id)


class TrainingDecision(BaseModel, extra="forbid"):
    fence: int = Field(strict=True, ge=0, le=9007199254740991)
    expected_state: str = Field(pattern="^(queued|running)$")
    expected_approval: datetime | None
    reason: str = Field(min_length=1,max_length=256)
    workspace_id: UUID
    decision_digest: str = Field(pattern=r"^[a-f0-9]{64}$")
    action: str = Field(pattern="^(approve|cancel)$")
    confirmed: StrictBool


class LocalModelLoadRequest(ModelResources):
    serve_chat: StrictBool = False
    filename: str
    context_length: int = Field(default=2048, ge=512, le=8192)
    n_gpu_layers: int = Field(default=99, ge=1, le=200)
    port: int = Field(default=18088, ge=1024, le=65535)


class PublicationRequest(BaseModel):
    model_id: str = Field(min_length=1, max_length=512)
    config_hash: str = Field(min_length=1, max_length=128)
    published: StrictBool


class LocalModelInspectRequest(ModelResources):
    action: str = Field(pattern="^(scan|check_vram)$")
    filename: str | None = None
    context_length: int = Field(default=2048, ge=512, le=32768)


class ModelHealthProbeRequest(BaseModel):
    url: str
    allow_local_inference: bool = False


class LocalModelInferRequest(ModelResources):
    filename: str
    prompt: str = Field(min_length=1, max_length=8192)
    context_length: int = Field(default=2048, ge=512, le=8192)
    max_tokens: int = Field(default=64, ge=1, le=512)
    n_gpu_layers: int = Field(default=99, ge=1, le=200)


class ListingRestriction(BaseModel, extra="forbid"):
    workspace_id: UUID
    publisher: UUID
    source_id: UUID
    event_id: UUID
    expected_version: int = Field(strict=True,ge=0,le=2147483646)
    blocked: StrictBool
    reason: str = Field(min_length=1,max_length=256)


class DirectorySearch(BaseModel, extra="forbid"):
    query: str = Field(default="",max_length=128)
    before_id: UUID | None = None
    before_created_at: datetime | None = None

    def parameters(self,limit):
        if (self.before_id is None)!=(self.before_created_at is None) or (
                self.before_created_at and not self.before_created_at.tzinfo):
            raise HTTPException(422,"Invalid page cursor")
        return limit+1,self.query.strip(),self.before_created_at,self.before_id


def _page(name,rows,limit):
    more = len(rows)>limit
    return {name:rows[:limit],"next":{
        "before_id":rows[limit-1]["id"],"before_created_at":rows[limit-1]["created_at"]
    } if more else None}


class UserSuspendRequest(BaseModel, extra="forbid"):
    expected_assignments: dict[UUID, datetime] = Field(min_length=1, max_length=1024)
    suspended: StrictBool
    reason: str = Field(min_length=1, max_length=256)


class RoleAssignRequest(BaseModel, extra="forbid"):
    scope: str = Field(pattern="^(platform|organization|workspace)$")
    expected_permissions: list[str] = Field(min_length=1, max_length=256)
    user_id: UUID
    role_key: str
    organization_id: UUID | None = None
    workspace_id: UUID | None = None


class FeatureConfigRequest(BaseModel):
    restore_version: int | None = Field(default=None,strict=True,ge=1,le=2147483646)
    expected_version: int = Field(strict=True, ge=0, le=2147483646)
    scope_type: str = Field(default="global", pattern="^(global|organization|workspace|user|client|role)$")
    scope_id: str = "global"
    client_type: str = Field(default="all", pattern="^(all|web|desktop|android|ios|admin)$")
    role_key: str = "all"
    config_key: str = Field(min_length=1, max_length=128)
    config_value: dict[str, Any] = Field(default_factory=dict)
    enabled: StrictBool = True


class ApiKeyRotateRequest(BaseModel):
    existing_key_id: UUID | None = None
    name: str = Field(default="admin-key", min_length=1, max_length=128)
    scopes: list[str] = Field(default_factory=lambda: ["admin.read"])


def policy_scope(kind, target):
    if kind == "platform" and target == "global":
        return target
    if kind in ("organization", "workspace"):
        try:
            return str(UUID(target))
        except ValueError:
            pass
    raise HTTPException(422, "Invalid provider policy scope")


def validate_provider_policy(body):
    free = {"local_llama_cpp","gemini_free"}
    paid = {"openai","anthropic","gemini","openrouter","compatible"}
    selected = set(body.allowed_providers)
    if body.allow_fallback_to_paid:
        raise HTTPException(422, "Automatic paid fallback is unavailable")
    if body.paid_enabled and not body.explicit_consent:
        raise HTTPException(400, "Explicit consent is required before enabling paid providers")
    if body.paid_enabled and (not body.daily_spend_limit_usd or not body.monthly_spend_limit_usd
            or not selected.intersection(paid)):
        raise HTTPException(422, "Select providers and positive spending limits")
    if len(selected)!=len(body.allowed_providers) or selected - (paid | free):
        raise HTTPException(422, "Unknown or repeated provider")
    if not body.paid_enabled:
        body.allowed_providers = [key for key in body.allowed_providers if key in free]
        if body.default_mode=="paid_authorized":
            body.default_mode = "free_local"
    if body.expected_updated_at and not body.expected_updated_at.tzinfo:
        raise HTTPException(422,"Use the original policy timestamp")


class ProviderPolicyUpdateRequest(BaseModel):
    scope_type: str = "platform"
    scope_id: str = "global"
    expected_updated_at: datetime | None

    default_mode: str = Field(default="free_local", pattern="^(free_local|free_cloud|hybrid|paid_authorized)$")
    paid_enabled: StrictBool = False
    explicit_consent: StrictBool = False
    allow_fallback_to_paid: bool = False
    daily_token_limit: int | None = Field(default=None,strict=True,ge=1,le=1000000000000)
    monthly_token_limit: int | None = Field(default=None,strict=True,ge=1,le=1000000000000)
    daily_spend_limit_usd: Decimal = Field(default=Decimal(0), ge=0, le=100000, decimal_places=4)
    monthly_spend_limit_usd: Decimal = Field(default=Decimal(0), ge=0, lt=1000000, decimal_places=4)
    allowed_providers: list[str] = Field(default_factory=lambda: ["local_llama_cpp", "gemini_free"])


class MaintenanceUpdateRequest(BaseModel, extra="forbid"):
    maintenance_mode: StrictBool
    draining: StrictBool
    expected_updated_at: datetime
    reason: str = Field(min_length=1, max_length=256)


def _scan_gguf_files() -> list[dict[str, Any]]:
    results: list[dict[str, Any]] = []
    for base in _approved_model_dirs():
        for path in sorted(base.rglob("*.gguf")):
            if not path.is_file() or not path.resolve().is_relative_to(base):
                continue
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
    if "mmproj" in filename.lower():
        raise HTTPException(400, "A projector cannot be loaded as a language model")
    matches = {path.resolve() for base in _approved_model_dirs() for path in base.rglob("*.gguf")
               if path.name == filename and path.is_file() and path.resolve().is_relative_to(base)}
    if len(matches) > 1:
        raise HTTPException(409, "Ambiguous approved model filename")
    if matches:
        path = matches.pop()
        with path.open("rb") as model:
            if model.read(4) != b"GGUF":
                raise HTTPException(400, "Invalid GGUF file")
        return path
    raise HTTPException(404, f"Approved GGUF file not found: {filename}")


def install_admin_routes(app: FastAPI, identity) -> None:
    router = APIRouter(prefix="/v1/admin", tags=["admin"], route_class=app.router.route_class, lifespan=_model_lifespan)

    @router.get("/capabilities")
    async def get_capabilities(actor: UUID = Depends(identity)):
        caller = await _require_admin(actor, "dashboard.read")
        gpu = await _reported_gpu() if "telemetry.read" in caller.permissions else None
        model_access = "models.read" in caller.permissions
        count = None
        if model_access:
            try:
                count = len(await asyncio.to_thread(_scan_gguf_files))
            except OSError:
                pass
        llama_cli = _llama_executable("llama-completion.exe") or _llama_executable("llama-cli.exe")
        llama_srv = _llama_executable("llama-server.exe")
        return {
            "user_id": str(caller.user_id),
            "roles": caller.roles,
            "permissions": sorted(caller.permissions),
            "capabilities": {
                "gpu_cuda": bool(_admitted_devices(gpu)) if gpu is not None else None,
                "llama_cpp_cli": llama_cli is not None if model_access else None,
                "llama_cpp_server": llama_srv is not None if model_access else None,
                "local_models_count": count,
                "ollama_disabled": True,
                "free_local_default": True,
                "paid_providers_optional": True,
            },
        }

    @router.get("/telemetry/hardware")
    async def get_hardware_telemetry(actor: UUID = Depends(identity)):
        await _require_admin(actor, "telemetry.read")
        cpu, gpu, disk = await asyncio.gather(
            _cpu_usage(), _reported_gpu(), asyncio.to_thread(shutil.disk_usage,Path.cwd())
        )
        return {
            "cpu_count": _cpu_slots(),
            "sampled_at": int(time.time()*1000),
            "cpu": cpu,
            "ram": _ram_telemetry(),
            "gpu": gpu,
            "disk": {
                "total_gb": round(disk.total / (1024**3), 2),
                "free_gb": round(disk.free / (1024**3), 2),
            },
        }

    @router.get("/infrastructure/services")
    async def get_infrastructure_services(actor: UUID = Depends(identity)):
        await _require_admin(actor, "telemetry.read")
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
            pg_err = "Service unavailable"

        redis_ok = False
        redis_err = None
        try:
            client = aioredis.from_url(_redis_url(), socket_connect_timeout=2.0, socket_timeout=2.0)
            try:
                redis_ok = bool(await client.ping())
            finally:
                await client.aclose()
        except Exception as exc:
            redis_err = "Service unavailable"

        llama_srv = _llama_executable("llama-server.exe")
        return {
            "services": [
                {"name": "core-api", "status": "healthy"},
                {"name": "postgresql", "status": "healthy" if pg_ok else "unavailable", "error": pg_err},
                {"name": "redis", "status": "healthy" if redis_ok else "unavailable", "error": redis_err},
                {
                    "name": "llama-cpp",
                    "status": "available" if llama_srv else "unavailable",

                },
            ]
        }

    @router.post("/models/health")
    async def check_model_health(body: ModelHealthProbeRequest, actor: UUID = Depends(identity)):
        await _require_admin(actor, "providers.read")
        try:
            return await pinned_http_probe(body.url, allow_local_inference=body.allow_local_inference)
        except SSRFBlockedError as exc:
            raise HTTPException(400, "Probe destination not permitted") from exc
        except Exception as exc:
            raise HTTPException(502, "Health probe failed") from exc

    @router.post("/local-models/catalog")
    async def inventory(actor: UUID = Depends(identity)):
        from hf_models import _model_registry, catalog_summary
        await _require_admin(actor, "models.read")
        models = await _model_registry.discover_models("platform", str(actor))
        conn = await _db_conn()
        try:
            existing = {r["model_id"]: json.loads(r["summary"]) for r in await conn.fetch(
                "select model_id,summary from private.local_catalog_publications")}
            await conn.execute("""
                insert into public.audit_events(actor_user_id,event_type,metadata)
                values ($1,'admin.model_inventory_read',$2::jsonb)
            """, actor, json.dumps({"count": len(models)}))
        finally:
            await conn.close()
        result = []
        for model in models:
            prior = existing.pop(model.model_id, None)
            summary = catalog_summary(model)
            result.append({**summary, "published": prior is not None, "changed": prior is not None and prior != summary})
        result.extend({**value, "missing": True, "published": True} for value in existing.values())
        return {"models": result}

    @router.get("/local-models/merge")
    async def get_merge(actor: UUID = Depends(identity)):
        await _require_admin(actor, "models.manage")
        return merge_queue()[1]

    @router.post("/local-models/merge")
    async def control_merge(body: MergeAction, actor: UUID = Depends(identity)):
        await _require_admin(actor, "models.manage")
        conn = await _db_conn()
        try:
            await conn.execute("""
                insert into public.audit_events(actor_user_id,event_type,metadata)
                values ($1,'admin.merge_command_requested',$2::jsonb)
            """, actor, body.model_dump_json())
            if body.action == "start" and await conn.fetchval(
                    "select maintenance_mode or draining from private.admin_maintenance_state where id=true") is not False:
                raise HTTPException(409, "Platform unavailable for dispatch")
            root, report = merge_queue()
            send_merge(root, report, body)
            return {"review":body.review,"action":body.action}
        finally:
            await conn.close()

    @router.get("/local-models/sources")
    async def approved_sources(actor: UUID = Depends(identity)):
        await _require_admin(actor, "models.manage")
        roots = _approved_model_dirs()
        return {"sources":[{"source":s, "installed":s.destination(roots[0]).is_file()}
                           for s in sources(roots)]}

    @router.post("/local-models/transfer")
    async def transfer_model(body: Transfer, request: Request, actor: UUID = Depends(identity)):
        await _require_admin(actor, "models.manage")
        roots = _approved_model_dirs()
        source = body.source
        if source not in sources(roots):
            raise HTTPException(403, "Unapproved model source")
        path = source.destination(roots[0])
        model_id = hashlib.sha256(str(path).encode()).hexdigest()[:16]
        conn = await _db_conn()
        staged = None
        try:
            if not await conn.fetchval("select pg_try_advisory_lock(hashtext('thinkframe_hf_transfer'))"):
                raise HTTPException(409, "Another model transfer is active")
            await conn.execute("""
                insert into public.audit_events(actor_user_id,event_type,metadata)
                values ($1,'admin.model_transfer_requested',$2::jsonb)
            """, actor, body.model_dump_json())
            if body.action == "install":
                if os.path.lexists(path):
                    raise HTTPException(409, "Destination already exists")
                staged = await stage(roots[0], source)
            else:
                prior = await asyncio.to_thread(checked_identity, path, source)
            async with _LLAMA_LOCK, conn.transaction():
                if await identity(request, request.headers.get("authorization")) != actor:
                    raise HTTPException(403, "Administrative session changed")
                await _require_admin(actor, "models.manage")
                await conn.execute("select pg_advisory_xact_lock(hashtext($1))", model_id)
                if roots != _approved_model_dirs() or source not in sources(roots):
                    raise HTTPException(409, "Model directory or source changed")
                if path.name == _LLAMA_SERVER_MODEL or await conn.fetchval(
                        "select 1 from private.local_catalog_publications where model_id=$1", model_id):
                    raise HTTPException(409, "Unload and unpublish the model first")
                if staged:
                    os.link(staged, path)
                else:
                    if path.is_symlink() or not os.path.samestat(path.stat(), prior) or path.stat().st_mtime_ns != prior.st_mtime_ns:
                        raise HTTPException(409, "Model changed during removal")
                    path.unlink()
                await conn.execute("""
                    insert into public.audit_events(actor_user_id,event_type,metadata)
                    values ($1,'admin.model_transfer_completed',$2::jsonb)
                """, actor, body.model_dump_json())
            return {"action":body.action, "sha256":source.sha256}
        except (OSError, ValueError, httpx.HTTPError, TimeoutError):
            raise HTTPException(502, "Transfer unavailable or integrity check failed. Refresh inventory.") from None
        finally:
            await conn.close()
            if staged:
                staged.unlink(missing_ok=True)

    @router.put("/local-models/catalog")
    async def publish_model(body: PublicationRequest, actor: UUID = Depends(identity)):
        from hf_models import _model_registry, catalog_summary
        await _require_admin(actor, "models.manage")
        if body.published:
            models = await _model_registry.discover_models("platform", str(actor))
            model = next((m for m in models if m.model_id == body.model_id), None)
            if not model or model.config_hash != body.config_hash:
                raise HTTPException(409, "Model changed. Refresh the inventory.")
            if model.adapter_type or "vision_projector" in model.capabilities:
                raise HTTPException(422, "Publish the compatible parent model")
            summary = catalog_summary(model)
        conn = await _db_conn()
        try:
            async with conn.transaction():
                await conn.execute("select pg_advisory_xact_lock(hashtext($1))", body.model_id)
                if body.published:
                    if not Path(model.path).exists():
                        raise HTTPException(409, "Source missing. Refresh inventory.")
                    await conn.execute("""
                        insert into private.local_catalog_publications(model_id,summary,published_by)
                        values ($1,$2::jsonb,$3) on conflict (model_id) do update set
                          summary=excluded.summary,published_by=excluded.published_by,published_at=now()
                    """, body.model_id, json.dumps(summary), actor)
                else:
                    await conn.execute("delete from private.local_catalog_publications where model_id=$1", body.model_id)
                await conn.execute("""
                    insert into public.audit_events(actor_user_id,event_type,metadata)
                    values ($1,'admin.catalog_publication_changed',$2::jsonb)
                """, actor, body.model_dump_json())
        finally:
            await conn.close()
        return {"model_id": body.model_id, "published": body.published}

    @router.post("/local-models/inspect")
    async def inspect_local_models(body: LocalModelInspectRequest, actor: UUID = Depends(identity)):
        await _require_admin(actor, "models.read")
        files, gpu = await asyncio.gather(
            asyncio.to_thread(_scan_gguf_files), asyncio.to_thread(_gpu_telemetry)
        )
        devices = _admitted_devices(gpu)
        selected = next((g for g in devices if not body.gpu_uuid or g["uuid"]==body.gpu_uuid),None)
        vram_avail = selected["vram_free_mib"] if selected else None

        if body.action == "scan":
            return {
                "action": "scan",
                "context_length": body.context_length,
                "vram_available_mib": vram_avail,
                "files": files,
                "gpu_available": bool(devices),
                "devices": devices,
                "gpu_restricted":bool(gpu["gpus"] and not devices),
                "cpu_slots": _cpu_slots(),
                "chat_configured":_serving is not None,
                "loaded_filename": _LLAMA_SERVER_MODEL if _LLAMA_SERVER_PROC and _LLAMA_SERVER_PROC.returncode is None else None,
            }

        if not body.filename:
            raise HTTPException(400, "filename is required for check_vram")
        target = next((f for f in files if f["filename"] == body.filename), None)
        if not target:
            raise HTTPException(404, f"GGUF file not found: {body.filename}")

        model_path = _resolve_approved_gguf(body.filename)
        return {"action":"check_vram", "context_length":body.context_length, "files":[target],
                "size_gb":target["size_gb"], "vram_available_mib":vram_avail,
                **_resource_check(body, model_path, gpu)}

    @router.post("/local-models/load")
    async def load_local_model(body: LocalModelLoadRequest, actor: UUID = Depends(identity)):
        caller = await _require_admin(actor, "models.manage")
        if "gpu.manage" not in caller.permissions:
            raise HTTPException(403,"GPU management permission required")
        async with _LLAMA_LOCK:
            return await _load_server(body, caller)

    async def _load_server(body, caller):
        global _LLAMA_SERVER_PROC, _LLAMA_SERVER_MODEL, _serving
        model_path = _resolve_approved_gguf(body.filename)
        exe = _llama_executable("llama-server.exe")
        if not exe:
            raise HTTPException(503, "llama-server unavailable")
        if _LLAMA_SERVER_PROC and _LLAMA_SERVER_PROC.returncode is None:
            raise HTTPException(409, "Unload the active model before starting another")
        resources,environment = await asyncio.to_thread(_resource_arguments, body, model_path)
        before = model_path.stat()

        alias = "local-" + secrets.token_hex(12)
        secret = secrets.token_urlsafe(32)
        environment["LLAMA_API_KEY"] = secret
        conn = await _db_conn()
        try:
            endpoint = None
            if body.serve_chat:
                from hf_models import _gguf, ModelType
                info = await asyncio.to_thread(_gguf,model_path,model_path.parent)
                if not info or info.model_type != ModelType.text_generation:
                    raise HTTPException(409,"Only a published text model can serve chat")
                publication = await conn.fetchval("""
                    select published_at from private.local_catalog_publications
                    where model_id=$1 and summary->>'config_hash'=$2
                """,info.model_id,info.config_hash)
                if not publication:
                    raise HTTPException(409,"Publish this model revision before enabling chat")
                endpoint = LocalEndpoint(body.port,alias,info.model_id+"-"+info.config_hash[:12],
                                         secret,publication,info.model_id,info.alias)
            _LLAMA_SERVER_PROC = await asyncio.create_subprocess_exec(
                str(exe), *resources, "-m", str(model_path), "-ngl", str(body.n_gpu_layers),
                "-c", str(body.context_length), "--port", str(body.port),
                "--host", "127.0.0.1", "--alias", alias, env=environment,
                stdout=asyncio.subprocess.DEVNULL, stderr=asyncio.subprocess.DEVNULL,
            )
            await _await_model(_LLAMA_SERVER_PROC, body.port, alias, secret)
            after = model_path.stat()
            if not os.path.samestat(before,after) or before.st_mtime_ns != after.st_mtime_ns or before.st_size != after.st_size:
                raise HTTPException(409,"Model file changed during load")
            renewed = await _require_admin(caller.user_id,"models.manage")
            if "gpu.manage" not in renewed.permissions:
                raise HTTPException(403,"GPU management permission required")
            result = {**body.model_dump(), "gpu_uuid":environment["CUDA_VISIBLE_DEVICES"], "pid": _LLAMA_SERVER_PROC.pid}
            await conn.execute(
                "insert into public.audit_events (actor_user_id, event_type, metadata) values ($1, 'admin.local_model_loaded', $2::jsonb)",
                caller.user_id, json.dumps(result),
            )
            _LLAMA_SERVER_MODEL = body.filename
            _serving = endpoint
            return {"loaded": True, **result}
        except TimeoutError:
            await _stop_server()
            raise HTTPException(504, "Local model startup timed out") from None
        except BaseException:
            await _stop_server()
            raise
        finally:
            await conn.close()

    @router.post("/local-models/unload")
    async def unload_local_model(actor: UUID = Depends(identity)):
        caller = await _require_admin(actor, "models.manage")
        if "gpu.manage" not in caller.permissions:
            raise HTTPException(403,"GPU management permission required")
        async with _LLAMA_LOCK:
            unloaded_model = _LLAMA_SERVER_MODEL
            if unloaded_model is None:
                raise HTTPException(409, "No managed model loaded in this service")
            conn = await _db_conn()
            try:
                await _stop_server()
                await conn.execute(
                    "insert into public.audit_events (actor_user_id, event_type, metadata) values ($1, 'admin.local_model_unloaded', $2::jsonb)",
                    caller.user_id, json.dumps({"filename": unloaded_model}),
                )
            finally:
                await conn.close()
            return {"unloaded": True, "filename": unloaded_model}

    @router.post("/local-models/infer")
    async def run_local_model_inference(body: LocalModelInferRequest, actor: UUID = Depends(identity)):
        caller = await _require_admin(actor, "models.manage")
        if "gpu.manage" not in caller.permissions:
            raise HTTPException(403,"GPU management permission required")
        async with _LLAMA_LOCK:
            return await _infer_once(body, caller)

    async def _infer_once(body, caller):
        model_path = _resolve_approved_gguf(body.filename)
        exe = _llama_executable("llama-completion.exe") or _llama_executable("llama-cli.exe")
        if not exe:
            raise HTTPException(503, "llama-completion.exe not found")

        resources,environment = await asyncio.to_thread(_resource_arguments, body, model_path)

        conn = await _db_conn()
        try:
            await conn.execute(
                "insert into public.audit_events (actor_user_id,event_type,metadata) values ($1,'admin.local_inference_requested',$2::jsonb)",
                caller.user_id, json.dumps(body.model_dump(exclude={"prompt"})))
        finally:
            await conn.close()
        t0 = time.monotonic()
        proc = await asyncio.create_subprocess_exec(
            str(exe), *resources,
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
            body.prompt, env=environment,
            stdout=asyncio.subprocess.PIPE,
            stderr=asyncio.subprocess.PIPE,
        )
        try:
            stdout, stderr = await asyncio.wait_for(proc.communicate(), timeout=60.0)
        except asyncio.TimeoutError:
            raise HTTPException(504, "Local inference timed out and was cancelled") from None
        finally:
            if proc.returncode is None:
                proc.kill()
                await proc.wait()

        elapsed_ms = round((time.monotonic() - t0) * 1000, 1)
        if proc.returncode != 0:
            raise HTTPException(500, f"llama.cpp exited with code {proc.returncode}")
        return {
            "model": body.filename,
            "output": stdout.decode(errors="replace").strip(),
            "elapsed_ms": elapsed_ms,
            "gpu_layers": body.n_gpu_layers,
            "context_length": body.context_length,
        }

    @router.get("/overview")
    async def get_overview(actor: UUID = Depends(identity)):
        caller = await _require_admin(actor, "dashboard.read")
        conn = await _db_conn()
        try:
            counts = {}
            sources = {
                "users": ("users.read", "public.profiles"),
                "workspaces": ("workspaces.read", "public.workspaces"),
                "agents": ("agents.read", "private.aai_agent_identities"),
                "objectives": ("objectives.read", "private.objective_intakes"),
                "workflows": ("workflows.read", "private.workflow_definitions"),
                "audit_events": ("audit.read", "public.audit_events"),
                "pending_aai": ("objectives.read", "private.aai_execution_requests"),
            }
            for label, (permission, table) in sources.items():
                if permission not in caller.permissions or not await conn.fetchval(
                        "select to_regclass($1) is not null", table):
                    continue
                predicate = " where status='pending'" if label == "pending_aai" else ""
                counts[label] = await conn.fetchval(f"select count(*) from {table}{predicate}")
            if "telemetry.read" in caller.permissions:
                counts.update(dict(await conn.fetchrow("""
                    select count(*) filter (where state='queued') as queued,
                           count(*) filter (where state='running') as running
                    from private.durable_jobs where state in ('running','queued')
                """)))
            maint = await conn.fetchrow("select maintenance_mode, draining, updated_at from private.admin_maintenance_state where id = true")
        finally:
            await conn.close()
        if not maint:
            raise HTTPException(503, "Maintenance state unavailable")
        return {
            "counts": dict(counts) if counts else {},
            "maintenance": dict(maint),
            "gpu": await _reported_gpu() if "telemetry.read" in caller.permissions else None,
        }

    @router.get("/users")
    async def list_users(limit: int = Query(default=50, ge=1, le=200), actor: UUID = Depends(identity)):
        return await search_list_users(DirectorySearch(),limit,actor)

    @router.post("/users/search")
    async def search_list_users(body: DirectorySearch,limit: int = Query(default=50, ge=1, le=200), actor: UUID = Depends(identity)):
        caller = await _require_admin(actor, "users.read")
        conn = await _db_conn()
        try:
            choices = []
            if "roles.assign" in caller.permissions:
                catalog = await conn.fetch("""
                    select r.role_key,r.display_name,r.description,r.rank,
                           array_agg(p.permission_key order by p.permission_key) permissions
                      from private.admin_roles r
                      join private.admin_role_permissions p using(role_key)
                     group by r.role_key order by r.rank,r.role_key
                """)
                rank = max((r["rank"] for r in catalog if r["role_key"] in caller.roles),default=0)
                choices = [dict(r) for r in catalog if "owner" in caller.roles or (
                    r["rank"] < rank and set(r["permissions"]) <= caller.permissions)]
            rows = await conn.fetch(
                """
                select u.id, u.email, u.created_at, u.banned_until, p.display_name,
                       private.admin_account_active(u.id) as eligible,
                       coalesce(array_agg(distinct a.role_key) filter (where a.id is not null and a.revoked_at is null and
                           a.suspended_at is null), '{}') as admin_roles,
                       coalesce(jsonb_agg(jsonb_build_object('id',a.id,'role',a.role_key,
                            'organization',a.organization_id,'workspace',a.workspace_id,
                            'suspended',a.suspended_at is not null,'updated_at',a.updated_at) order by a.created_at)
                            filter (where a.id is not null and a.revoked_at is null),'[]'::jsonb) as assignments
                from auth.users u
                left join public.profiles p on p.user_id = u.id
                left join private.admin_role_assignments a on a.user_id = u.id
                where ($3::timestamptz is null or (u.created_at,u.id)<($3,$4::uuid))
                  and ($2::text='' or strpos(lower(concat_ws(' ',u.email,p.display_name,u.id)),lower($2))>0)
                group by u.id, u.email, u.created_at, u.banned_until, p.display_name
                order by u.created_at desc,u.id desc
                limit $1
                """,
                *body.parameters(limit),
            )
        finally:
            await conn.close()
        return {**_page("users", [{**dict(r), "assignments": json.loads(r["assignments"])} for r in rows],limit),
                "delegable_roles":choices}

    @router.post("/users/{user_id}/suspend")
    async def suspend_user(user_id: UUID, body: UserSuspendRequest, actor: UUID = Depends(identity)):
        caller = await _require_admin(actor, "users.manage")
        conn = await _db_conn()
        try:
            async with conn.transaction():
                grants = await _guard_role_change(conn, actor, user_id, "users.manage")
                if not body.reason.strip():
                    raise HTTPException(422,"An audit reason is required")
                if body.expected_assignments != {g["id"]:g["updated_at"] for g in grants}:
                    raise HTTPException(409,"Assignments changed. Review the current grants.")
                if not body.suspended and not await conn.fetchval(
                    "select private.admin_account_active($1)",user_id
                ):
                    raise HTTPException(409,"Only active confirmed accounts may resume administration")
                changed = await conn.fetch("""
                    update private.admin_role_assignments set updated_at=clock_timestamp(),
                        suspended_at=case when $2 then clock_timestamp() else null end
                    where user_id=$1 and revoked_at is null and (suspended_at is null)=$2
                    returning id
                """,user_id,body.suspended)
                if not changed:
                    raise HTTPException(409,"Grant state already changed. Refresh before retrying.")
                await conn.execute(
                    "insert into public.audit_events (actor_user_id, event_type, metadata) values ($1, 'admin.user_suspension_changed', $2::jsonb)",
                    caller.user_id,
                    json.dumps({"target_user_id": str(user_id), "suspended": body.suspended,
                                "assignments":[str(g["id"]) for g in changed],
                                "reason": redact_secrets(body.reason.strip())}),
                )
        except asyncpg.PostgresError as exc:
            raise HTTPException(409, "Administrative change denied") from None
        finally:
            await conn.close()
        return {"user_id": str(user_id), "suspended": body.suspended, "scope": "admin_assignments"}

    @router.delete("/roles/{assignment_id}")
    async def revoke_role(assignment_id: UUID, actor: UUID = Depends(identity)):
        await _require_admin(actor, "roles.assign")
        conn = await _db_conn()
        try:
            async with conn.transaction():
                target = await conn.fetchval("""
                    select user_id from private.admin_role_assignments
                    where id=$1 and revoked_at is null
                """, assignment_id)
                if not target:
                    raise HTTPException(404, "Active assignment not found")
                await _guard_role_change(conn, actor, target, "roles.assign")
                role = await conn.fetchval("""
                    update private.admin_role_assignments set revoked_at=now(),updated_at=now()
                    where id=$1 and user_id=$2 and revoked_at is null returning role_key
                """, assignment_id, target)
                if not role:
                    raise HTTPException(409, "Assignment changed")
                await conn.execute("""
                    insert into public.audit_events(actor_user_id,event_type,metadata)
                    values ($1,'admin.role_revoked',$2::jsonb)
                """, actor, json.dumps({"assignment_id": str(assignment_id),
                                      "target_user_id": str(target), "role_key": role}))
        except asyncpg.PostgresError:
            raise HTTPException(409, "Role revocation denied") from None
        finally:
            await conn.close()
        return {"revoked": True, "id": str(assignment_id)}

    @router.post("/roles/assign")
    async def assign_role(body: RoleAssignRequest, actor: UUID = Depends(identity)):
        caller = await _require_admin(actor, "roles.assign")
        conn = await _db_conn()
        try:
            async with conn.transaction():
                permissions = await _guard_role_change(conn, actor, body.user_id, "roles.assign", body.role_key)
                if permissions != sorted(body.expected_permissions):
                    raise HTTPException(409, "Role permissions changed. Refresh and review the role.")
                if ((body.organization_id is not None) != (body.scope == "organization")
                        or (body.workspace_id is not None) != (body.scope == "workspace")):
                    raise HTTPException(422, "Select exactly one administrative scope")
                if not await conn.fetchval("select private.admin_account_active($1)",body.user_id):
                    raise HTTPException(409,"An active, confirmed account is required")
                if body.role_key == "owner" and (body.organization_id or body.workspace_id):
                    raise HTTPException(422, "Ownership requires platform scope")
                assignment = await conn.fetchval(
                    """
                    insert into private.admin_role_assignments (user_id, role_key, organization_id, workspace_id, assigned_by)
                    values ($1, $2, $3, $4, $5)
                    on conflict do nothing returning id
                    """,
                    body.user_id,
                    body.role_key,
                    body.organization_id,
                    body.workspace_id,
                    caller.user_id,
                )
                if not assignment:
                    raise HTTPException(409, "Role already assigned")
                await conn.execute(
                    """insert into public.audit_events (actor_user_id, event_type, metadata)
                       values ($1, 'admin.role_assigned', $2::jsonb)""",
                    actor, json.dumps({**body.model_dump(mode="json",exclude={"expected_permissions"}), "assignment_id": str(assignment)}),
                )
        except asyncpg.PostgresError:
            raise HTTPException(409, "Role assignment denied") from None
        finally:
            await conn.close()
        return {"assigned": True, "user_id": str(body.user_id), "role_key": body.role_key}

    @router.post("/marketplace/search")
    async def search_marketplace(body: DirectorySearch,limit: int = Query(default=50,ge=1,le=200),
                                 actor: UUID = Depends(identity)):
        await _require_admin(actor, "marketplace.read")
        conn = await _db_conn()
        try:
            rows = await conn.fetch("""
                with current_listings as (
                    select distinct on (workspace_id,publisher,source_id)
                        id,workspace_id,publisher,source_id,kind,listing_revision,source_revision,
                        fingerprint,metadata->>'status' as status,metadata->>'visibility' as audience,
                        metadata->'blocked'='true'::jsonb as workspace_blocked,created_at
                    from private.template_events where event_class<>'installation' and publisher is not null
                    order by workspace_id,publisher,source_id,listing_revision desc
                ) select e.*,coalesce(r.blocked,false) as platform_blocked,coalesce(r.version,0) as version
                from current_listings e left join private.platform_template_restrictions r
                using(workspace_id,publisher,source_id)
                where ($3::timestamptz is null or (e.created_at,e.id)<($3,$4::uuid))
                  and ($2::text='' or strpos(lower(concat_ws(' ',e.workspace_id,e.publisher,e.source_id,
                    e.kind,e.fingerprint,e.status,case when r.blocked then 'restricted' else 'clear' end)),lower($2))>0)
                order by e.created_at desc,e.id desc limit $1
            """,*body.parameters(limit))
            return _page("listings",[dict(row) for row in rows],limit)
        finally:
            await conn.close()

    @router.put("/marketplace/restriction")
    async def restrict_listing(body: ListingRestriction,actor: UUID = Depends(identity)):
        await _require_admin(actor,"marketplace.restrict")
        if not body.reason.strip():
            raise HTTPException(422,"An audit reason is required")
        conn = await _db_conn()
        try:
            async with conn.transaction():
                scope = (body.workspace_id,body.publisher,body.source_id)
                await conn.execute("select pg_advisory_xact_lock(hashtextextended($1,39))","".join(map(str,scope)))
                current = await conn.fetchval("""
                    select id from private.template_events
                    where workspace_id=$1 and publisher=$2 and source_id=$3 and event_class<>'installation'
                    order by listing_revision desc limit 1
                """,*scope)
                if current != body.event_id:
                    raise HTTPException(409,"Listing changed. Review the current revision.")
                if not await conn.fetchval("""
                    select 1 from private.admin_role_assignments a join private.admin_role_permissions p using(role_key)
                    where a.user_id=$1 and a.organization_id is null and a.workspace_id is null
                      and a.suspended_at is null and a.revoked_at is null and p.permission_key='marketplace.restrict'
                    for share of a,p
                """,actor):
                    raise HTTPException(403,"Listing moderation unavailable")
                if body.expected_version == 0 and body.blocked:
                    version = await conn.fetchval("""
                        insert into private.platform_template_restrictions(workspace_id,publisher,source_id,blocked)
                        values($1,$2,$3,true) on conflict do nothing returning version
                    """,*scope)
                else:
                    version = await conn.fetchval("""
                        update private.platform_template_restrictions set blocked=$4,version=version+1,
                          changed_at=clock_timestamp() where workspace_id=$1 and publisher=$2 and source_id=$3
                          and blocked<>$4 and version=$5 returning version
                    """,*scope,body.blocked,body.expected_version)
                if not version:
                    raise HTTPException(409,"Restriction changed. Review current policy.")
                await conn.execute("""
                    insert into public.audit_events(actor_user_id,workspace_id,event_type,metadata)
                    values($1,$2,'admin.marketplace_restriction',$3::jsonb)
                """,actor,body.workspace_id,json.dumps(redact_secrets({**body.model_dump(mode="json"),"version":version})))
                return {"event_id":current,"version":version,"blocked":body.blocked}
        finally:
            await conn.close()

    @router.get("/workspaces")
    async def list_workspaces(limit: int = Query(default=50, ge=1, le=200), actor: UUID = Depends(identity)):
        return await search_list_workspaces(DirectorySearch(),limit,actor)

    @router.post("/workspaces/search")
    async def search_list_workspaces(body: DirectorySearch,limit: int = Query(default=50, ge=1, le=200), actor: UUID = Depends(identity)):
        await _require_admin(actor, "workspaces.read")
        conn = await _db_conn()
        try:
            rows = await conn.fetch(
                """select w.id,w.name,w.kind,w.organization_id,w.created_at,
                    (select count(*) from public.workspace_members m where m.workspace_id=w.id
                        and m.status='active') as active_members
                   from public.workspaces w
                   where ($3::timestamptz is null or (w.created_at,w.id)<($3,$4::uuid))
                     and ($2::text='' or strpos(lower(concat_ws(' ',w.id,w.name,w.organization_id,w.kind)),lower($2))>0)
                   order by w.created_at desc,w.id desc limit $1""", *body.parameters(limit),
            )
        finally:
            await conn.close()
        return _page("workspaces",[dict(r) for r in rows],limit)

    @router.get("/objectives")
    async def list_objectives(limit: int = Query(default=50, ge=1, le=200), actor: UUID = Depends(identity)):
        return await search_objectives(DirectorySearch(),limit,actor)

    @router.post("/objectives/search")
    async def search_objectives(body: DirectorySearch,limit:int=Query(default=50,ge=1,le=200),
                                actor:UUID=Depends(identity)):
        await _require_admin(actor, "objectives.read")
        conn = await _db_conn()
        try:
            rows = await conn.fetch("""
                with scopes as (
                    select id,workspace_id,actor_id,created_at,expires_at,version,
                        case when erased_at is not null then 'erased'
                             when cancelled_at is not null then 'cancelled'
                             when expires_at<=now() then 'expired' else 'active' end as status
                    from private.objective_intakes
                    where ($3::timestamptz is null or (created_at,id)<($3,$4::uuid))
                )
                select o.id,o.workspace_id,o.created_at,o.expires_at,o.version,o.status,
                    (select count(*) from private.aai_execution_requests r
                     left join private.durable_jobs j on j.id=r.job_id and j.workspace_id=r.workspace_id
                       and j.actor_id=r.actor_id and j.resource_id=r.objective_id and j.kind='team_run'
                     where r.objective_id=o.id and r.workspace_id=o.workspace_id and r.actor_id=o.actor_id
                       and (r.status='pending' or (r.status='dispatched' and j.state in ('queued','running'))))
                    as active_requests,
                    (select j.state from private.objective_model_runs b
                     join private.durable_jobs j on j.id=b.run_id and j.workspace_id=b.workspace_id
                       and j.actor_id=b.actor_id and j.kind='local_chat'
                     where b.objective_id=o.id and b.workspace_id=o.workspace_id and b.actor_id=o.actor_id
                       and b.objective_version=o.version) as local_run
                from scopes o where $2::text='' or strpos(lower(concat_ws(' ',o.workspace_id,o.id,o.status)),lower($2))>0
                order by o.created_at desc,o.id desc limit $1
            """,*body.parameters(limit))
            return _page("objectives",[dict(r) for r in rows],limit)
        finally:
            await conn.close()

    @router.post("/objectives/{objective_id}/cancel")
    async def cancel_objective(objective_id: UUID, body: ObjectiveCancellation, actor: UUID = Depends(identity)):
        caller = await _require_admin(actor, "objectives.cancel")
        if not body.reason.strip():
            raise HTTPException(422,"An audit reason is required")
        conn = await _db_conn()
        try:
            async with conn.transaction():
                requests = await conn.fetch("""
                    select id from private.aai_execution_requests
                    where objective_id=$1 and workspace_id=$2 and status in ('pending','dispatched')
                    order by id for update
                """, objective_id,body.workspace_id)
                row = await conn.fetchrow("""
                    select workspace_id,actor_id,cancelled_at,expires_at>clock_timestamp() as active
                    from private.objective_intakes
                    where id=$1 and workspace_id=$2 and version=$3 and erased_at is null for update
                """, objective_id,body.workspace_id,body.expected_version)
                if not row:
                    raise HTTPException(409,"Objective changed. Refresh and review the latest revision.")
                if not await conn.fetchval("""
                    select 1 from private.admin_role_assignments a
                    join private.admin_role_permissions p using(role_key)
                    where a.user_id=$1 and p.permission_key='objectives.cancel'
                      and a.workspace_id is null and a.organization_id is null
                      and a.revoked_at is null and a.suspended_at is null
                      and private.admin_account_active(a.user_id) for share of a,p
                """,actor):
                    raise HTTPException(403,"Objective administration unavailable")
                scope = (objective_id,row["workspace_id"],row["actor_id"])
                if row["active"] and not row["cancelled_at"]:
                    await conn.execute("""
                        update private.objective_intakes set cancelled_at=clock_timestamp(),version=version+1
                        where id=$1 and workspace_id=$2 and actor_id=$3
                    """, *scope)
                pending = await conn.fetch("""
                    update private.aai_execution_requests set status='cancelled',
                        cancelled_at=clock_timestamp(),updated_at=clock_timestamp()
                    where objective_id=$1 and workspace_id=$2 and actor_id=$3 and status='pending'
                    returning id
                """, *scope)
                jobs = await conn.fetch("""
                    select j.id,j.state from private.durable_jobs j
                    where j.workspace_id=$2 and j.actor_id=$3 and j.state in ('queued','running') and (
                        (j.kind='team_run' and j.resource_id=$1 and exists(
                            select from private.aai_execution_requests r where r.job_id=j.id and r.objective_id=$1
                              and r.workspace_id=$2 and r.actor_id=$3 and r.status='dispatched'))
                        or (j.kind='local_chat' and exists(
                            select from private.objective_model_runs b where b.run_id=j.id and b.objective_id=$1
                              and b.workspace_id=$2 and b.actor_id=$3 and b.objective_version=$4))
                    ) order by j.id for update of j
                """,*scope,body.expected_version)
                if not pending and not jobs and (not row["active"] or row["cancelled_at"]):
                    raise HTTPException(409,"No current objective work to cancel.")
                for job in jobs:
                    await _request_job_cancellation(conn, job["id"])
                status = "cancel_requested" if any(j["state"] == "running" for j in jobs) else "cancelled"
                await conn.execute(
                    "insert into public.audit_events (actor_user_id,workspace_id,event_type,metadata) values ($1,$2,'admin.objective_cancel_requested',$3::jsonb)",
                    caller.user_id,body.workspace_id,
                    json.dumps({"objective_id":str(objective_id),"requests":len(requests),"status":status,
                                "version":body.expected_version,"reason":redact_secrets(body.reason.strip())}),
                )
        finally:
            await conn.close()
        return {"objective_id": str(objective_id), "status": status}

    @router.post("/workflows/schedules/{schedule_id}/pause")
    async def pause_schedule(schedule_id:UUID,body:SchedulePause,actor:UUID=Depends(identity)):
        await _require_admin(actor,"workflows.manage")
        if not body.reason.strip():
            raise HTTPException(422,"An audit reason is required")
        conn=await _db_conn()
        try:
            async with conn.transaction():
                await _lock_platform_permission(conn,actor,"workflows.manage")
                # Dispatch and owner changes lock this same schedule. A new
                # occurrence does not necessarily increment its revision.
                row=await conn.fetchrow("""
                    update private.workflow_schedules
                       set state='paused',revision=revision+1,next_at=null
                     where id=$1 and workspace_id=$2 and revision=$3 and runs_created=$4
                       and state='active' and expires_at>clock_timestamp() and runs_created<max_runs
                     returning id,workspace_id,state,revision,runs_created
                """,schedule_id,body.workspace_id,body.revision,body.runs_created)
                if not row:
                    raise HTTPException(409,"Schedule changed or expired. Refresh before pausing.")
                await conn.execute("""
                    insert into public.audit_events(actor_user_id,workspace_id,event_type,metadata)
                    values ($1,$2,'admin.workflow_schedule_paused',$3::jsonb)
                """,actor,body.workspace_id,json.dumps({"schedule_id":str(schedule_id),
                    "revision":row["revision"],"runs_created":row["runs_created"],
                    "reason":redact_secrets(body.reason.strip())}))
                return dict(row)
        finally:
            await conn.close()

    @router.post("/jobs/{job_id}/cancel")
    async def cancel_active_job(job_id: UUID, body: JobCancellation, actor: UUID = Depends(identity)):
        permission = "workflows.manage" if body.kind == "workflow_run" else "agents.cancel"
        await _require_admin(actor, permission)
        if not body.reason.strip():
            raise HTTPException(422, "An audit reason is required")
        conn = await _db_conn()
        try:
            async with conn.transaction():
                await _lock_platform_permission(conn,actor,permission)
                state = await conn.fetchval("""
                    select state from private.durable_jobs
                    where id=$1 and workspace_id=$2 and kind=$3 and fence=$4
                      and state in ('queued','running') and cancel_requested_at is null
                    for update
                """,job_id,body.workspace_id,body.kind,body.fence)
                if not state:
                    raise HTTPException(409,"Job or permission changed. Refresh before retrying.")
                await _request_job_cancellation(conn,job_id)
                await conn.execute("""
                    insert into public.audit_events(actor_user_id,workspace_id,event_type,metadata)
                    values ($1,$2,'admin.job_cancellation_requested',$3::jsonb)
                """,actor,body.workspace_id,json.dumps({"job_id":str(job_id),"kind":body.kind,
                    "fence":body.fence,"reason":redact_secrets(body.reason.strip())}))
                return {"job_id":job_id,"status":"cancelled" if state=="queued" else "cancel_requested"}
        finally:
            await conn.close()

    # Only operational metadata is searchable. Never include plan bodies, output,
    # secrets, titles or error messages, even in the search predicate.
    projections = {
        "agents": {
            "jobs": "select id,workspace_id,kind,state,fence,attempt,created_at,deadline,heartbeat_at,cancel_requested_at,effect_started_at from private.durable_jobs where kind in ('agent_run','team_run') and state in ('queued','running')",
            "runs": """select j.id,j.workspace_id,j.kind as job_type,j.state,j.attempt,j.created_at,
                       j.deadline,j.cancel_requested_at,r.agent_id,r.agent_version
                       from private.durable_jobs j left join private.offline_agent_runs r
                         on (r.id,r.workspace_id,r.actor_id)=(j.id,j.workspace_id,j.actor_id)
                       where j.kind in ('agent_run','team_run')""",
            "agents": "select id,workspace_id,plan_id,role,budget_tokens,budget_vram_mb,created_at from private.aai_agent_identities",
            "teams": "select id,workspace_id,total_step_limit,allow_parallel,state,created_at,expires_at from private.agent_teams",
        },
        "workflows": {
            "jobs": "select id,workspace_id,kind,state,fence,attempt,created_at,deadline,heartbeat_at,cancel_requested_at,effect_started_at from private.durable_jobs where kind='workflow_run' and state in ('queued','running')",
            "runs": """select j.id,j.workspace_id,j.state,j.attempt,j.created_at,j.deadline,
                       j.cancel_requested_at,jsonb_array_length(r.plan) as total_steps,
                       (select count(*) from jsonb_object_keys(p.results)) as saved_steps
                       from private.durable_jobs j left join private.tool_workflow_runs r
                         on (r.id,r.workspace_id,r.actor_id)=(j.id,j.workspace_id,j.actor_id)
                       left join private.workflow_progress p on p.job_id=r.id
                       where j.kind='workflow_run'""",
            "schedules": "select id,workspace_id,trigger_kind,interval_minutes,max_runs,runs_created,state,revision,next_at,last_outcome,created_at,expires_at from private.workflow_schedules",
            "definitions": "select id,workspace_id,trigger_type,schedule_frequency,created_at from private.workflow_definitions",
            "executions": "select id,workspace_id,workflow_id,status,current_step,total_steps,attempt,created_at from private.workflow_executions",
        }
    }

    async def operations(area,actor,limit,view=None,body=None):
        await _require_admin(actor,area+".read")
        sources=projections[area]
        if view is not None and view not in sources:
            raise HTTPException(422,"Invalid operations category")
        conn=await _db_conn()
        try:
            async with conn.transaction():
                await _lock_platform_permission(conn,actor,area+".read")
                if view is None:
                    result={}
                    for name,source in sources.items():
                        if name=="runs":
                            continue
                        order={"jobs":"deadline,id","schedules":"(state='active') desc,created_at desc,id desc"}
                        result[name]=[dict(r) for r in await conn.fetch(
                            source+" order by "+order.get(name,"created_at desc,id desc")+" limit $1",limit)]
                    return result
                rows=await conn.fetch(f"""
                    select r.* from ({sources[view]}) r
                     where ($3::timestamptz is null or (created_at,id)<($3,$4::uuid))
                       and ($2::text='' or exists (
                            select 1 from jsonb_each_text(to_jsonb(r)) field
                             where strpos(lower(field.value),lower($2))>0))
                     order by created_at desc,id desc limit $1
                """,*body.parameters(limit))
                return _page("records",[dict(row) for row in rows],limit)
        finally:
            await conn.close()

    @router.get("/agents")
    async def list_agents(limit:int=Query(default=50,ge=1,le=200),actor:UUID=Depends(identity)):
        return await operations("agents",actor,limit)

    @router.get("/workflows")
    async def list_workflows(limit:int=Query(default=50,ge=1,le=200),actor:UUID=Depends(identity)):
        return await operations("workflows",actor,limit)

    @router.post("/agents/search")
    async def search_agents(body:DirectorySearch,view:str,limit:int=Query(default=50,ge=1,le=200),
                            actor:UUID=Depends(identity)):
        return await operations("agents",actor,limit,view,body)

    @router.post("/workflows/search")
    async def search_workflows(body:DirectorySearch,view:str,limit:int=Query(default=50,ge=1,le=200),
                               actor:UUID=Depends(identity)):
        return await operations("workflows",actor,limit,view,body)

    @router.get("/usage")
    async def get_usage(actor: UUID = Depends(identity)):
        await _require_admin(actor, "usage.read")
        conn = await _db_conn()
        try:
            accounts = await conn.fetch("select id,provider_id,enabled,verified_at,expires_at from public.ai_free_accounts limit 50")
            health = await conn.fetch("select account_id,provider_id,observed_at,last_successful,failures,circuit_until,rate_limit_until from public.ai_provider_account_health limit 50")
            daily = await conn.fetch("""
                select (created_at at time zone 'UTC')::date as day,provider_key,
                    is_paid_execution as paid,settlement_status,count(*) as receipts,
                    case when settlement_status in ('reported','overrun') then sum(input_tokens) end as input_tokens,
                    case when settlement_status in ('reported','overrun') then sum(output_tokens) end as output_tokens,
                    case when settlement_status in ('reported','overrun') then sum(estimated_cost_usd)::text end as estimated_usd,
                    case when settlement_status in ('reserved','unreported') then sum(reservation_usd)::text end as unresolved_usd
                from private.provider_usage_receipts
                where created_at >= (date_trunc('day',now() at time zone 'UTC')-interval '29 days') at time zone 'UTC'
                  and created_at<=now()
                group by 1,2,3,4 order by 1 desc,2,3,4
            """)
        finally:
            await conn.close()
        return {
            "daily":[dict(r) for r in daily],
            "free_accounts": redact_secrets([dict(r) for r in accounts]),
            "provider_health": [dict(r) for r in health],
        }

    @router.get("/features")
    async def list_features(actor: UUID = Depends(identity)):
        await _require_admin(actor, "features.read")
        conn = await _db_conn()
        try:
            rows = await conn.fetch("select * from private.admin_feature_configs order by updated_at desc")
        finally:
            await conn.close()
        return {"features": [dict(r) for r in rows]}

    @router.get("/features/{feature_id}/history")
    async def feature_history(feature_id: UUID, before: int = Query(2147483648,ge=1,le=2147483648),
                              actor: UUID = Depends(identity)):
        await _require_admin(actor, "features.read")
        conn = await _db_conn()
        try:
            rows = await conn.fetch("""
                select (metadata->>'version')::bigint as version,
                       (metadata->>'enabled')::boolean as enabled,created_at
                  from public.audit_events
                 where workspace_id is null and event_type='admin.feature_updated'
                   and metadata->>'id'=$1 and jsonb_typeof(metadata->'enabled')='boolean'
                   and (metadata->>'version')::bigint < $2
                 order by version desc limit 51
            """,str(feature_id),before)
            return {"versions":[dict(r) for r in rows[:50]],"more":len(rows)>50}
        finally:
            await conn.close()

    @router.put("/features")
    async def upsert_feature(body: FeatureConfigRequest, actor: UUID = Depends(identity)):
        caller = await _require_admin(actor, "features.manage")
        if body.scope_type in ("organization", "workspace", "user"):
            try:
                body.scope_id = str(UUID(body.scope_id))
            except ValueError:
                raise HTTPException(422, "Invalid feature scope") from None
        if body.scope_type == "global" and body.scope_id != "global":
            raise HTTPException(422, "Invalid global scope")
        conn = await _db_conn()
        try:
            async with conn.transaction():
                await _lock_platform_permission(conn, actor, "features.manage")
                table = {"organization":"public.organizations", "workspace":"public.workspaces",
                         "user":"auth.users"}.get(body.scope_type)
                if table and not await conn.fetchval(f"select id from {table} where id=$1 for share", UUID(body.scope_id)):
                    raise HTTPException(404, "Feature target unavailable")
                if body.scope_type == "role" and body.scope_id not in {"owner","admin","manager","member","viewer"}:
                    raise HTTPException(422, "Unknown workspace role")
                if body.scope_type == "client" and body.scope_id not in {"web","desktop","android","ios","admin"}:
                    raise HTTPException(422, "Unknown client")
                key = (body.scope_type, body.scope_id, body.client_type, body.role_key, body.config_key)
                if body.restore_version is not None:
                    if body.restore_version >= body.expected_version or not await conn.fetchval("""
                        select 1 from private.admin_feature_configs f join public.audit_events e
                          on e.metadata->>'id'=f.id::text and e.workspace_id is null
                         and e.event_type='admin.feature_updated'
                        where f.scope_type=$1 and f.scope_id=$2 and f.client_type=$3
                          and f.role_key=$4 and f.config_key=$5 and f.enabled<>$6
                          and e.metadata->'enabled'=to_jsonb($6::boolean)
                          and e.metadata->'version'=to_jsonb($7::integer)
                    """, *key,body.enabled,body.restore_version):
                        raise HTTPException(409,"Prior feature state unavailable. Refresh before restoring.")
                    body.config_value = {"enabled":body.enabled}
                if body.expected_version == 0:
                    row = await conn.fetchrow("""
                        insert into private.admin_feature_configs
                          (scope_type,scope_id,client_type,role_key,config_key,config_value,enabled,updated_by)
                        values ($1,$2,$3,$4,$5,$6::jsonb,$7,$8)
                        on conflict (scope_type,scope_id,client_type,role_key,config_key) do nothing
                        returning *
                    """, *key, json.dumps(body.config_value), body.enabled, caller.user_id)
                else:
                    row = await conn.fetchrow("""
                        update private.admin_feature_configs
                        set config_value=config_value || $6::jsonb, enabled=$7, updated_by=$8,
                            version=version+1, updated_at=now()
                        where scope_type=$1 and scope_id=$2 and client_type=$3 and role_key=$4
                          and config_key=$5 and version=$9
                        returning *
                    """, *key, json.dumps(body.config_value), body.enabled, caller.user_id, body.expected_version)
                if not row:
                    raise HTTPException(409, "Feature changed. Refresh and review the latest version.")
                await conn.execute(
                    """insert into public.audit_events(actor_user_id,event_type,metadata)
                       values ($1,'admin.feature_updated',$2::jsonb)""",
                    caller.user_id, json.dumps({"id": str(row["id"]), "version": row["version"],
                                               "enabled": body.enabled, "restored_from":body.restore_version}),
                )
        finally:
            await conn.close()
        return {"feature": dict(row)}

    @router.get("/api-keys")
    async def list_api_keys(actor: UUID = Depends(identity)):
        await _require_admin(actor, "api_keys.read")
        conn = await _db_conn()
        try:
            rows = await conn.fetch(
                "select id, name, key_prefix, scopes, organization_id, workspace_id, revoked_at, expires_at, created_at from private.admin_api_keys order by created_at desc"
            )
        finally:
            await conn.close()
        return {"api_keys": [dict(r) for r in rows]}

    @router.post("/api-keys/rotate")
    async def rotate_api_key(body: ApiKeyRotateRequest, response: Response, actor: UUID = Depends(identity)):
        caller = await _require_admin(actor, "api_keys.rotate")
        response.headers["Cache-Control"] = "private, no-store"
        if body.scopes != ["admin.read"]:
            raise HTTPException(422,"Only read keys can be issued")
        raw_secret = f"tfk_{secrets.token_urlsafe(32)}"
        prefix = raw_secret[:12]
        digest = hashlib.sha256(raw_secret.encode("utf-8")).hexdigest()
        claims = json.dumps({"sub": str(caller.user_id), "role": "authenticated", "aal": caller.aal})
        conn = await _db_conn()
        try:
            async with conn.transaction():
                await _lock_platform_permission(conn, actor, "api_keys.rotate")
                await conn.execute("select set_config('request.jwt.claim.sub', $1, true)", str(caller.user_id))
                await conn.execute("select set_config('request.jwt.claims', $1, true)", claims)
                new_id = await conn.fetchval(
                    "select public.admin_rotate_api_key($1, $2, $3, $4, $5)",
                    body.existing_key_id,
                    body.name,
                    prefix,
                    digest,
                    None if body.existing_key_id else body.scopes,
                )
        except asyncpg.PostgresError:
            raise HTTPException(409,"Key unavailable for rotation") from None
        finally:
            await conn.close()
        return {"id": str(new_id), "key_prefix": prefix, "secret": raw_secret}

    @router.delete("/api-keys/{key_id}")
    async def revoke_api_key(key_id: UUID, actor: UUID = Depends(identity)):
        await _require_admin(actor, "api_keys.rotate")
        conn = await _db_conn()
        try:
            async with conn.transaction():
                await _lock_platform_permission(conn, actor, "api_keys.rotate")
                if not await conn.fetchval("""
                    update private.admin_api_keys set revoked_at=clock_timestamp()
                    where id=$1 and revoked_at is null returning id
                """, key_id):
                    raise HTTPException(409,"Active key or permission unavailable")
                await conn.execute("""
                    insert into public.audit_events(actor_user_id,event_type,metadata)
                    values($1,'admin.api_key_revoked',$2::jsonb)
                """, actor,json.dumps({"target_id":str(key_id)}))
        finally:
            await conn.close()
        return {"id":key_id,"revoked":True}

    @router.get("/audit-events")
    async def list_audit_events(limit: int = Query(default=50, ge=1, le=200), actor: UUID = Depends(identity)):
        return await search_list_audit_events(DirectorySearch(),limit,actor)

    @router.post("/audit-events/search")
    async def search_list_audit_events(body: DirectorySearch,limit: int = Query(default=50, ge=1, le=200), actor: UUID = Depends(identity)):
        await _require_admin(actor, "audit.read")
        conn = await _db_conn()
        try:
            rows = await conn.fetch(
                """select id,actor_user_id,workspace_id,event_type,metadata,created_at
                   from public.audit_events
                   where ($3::timestamptz is null or (created_at,id)<($3,$4::uuid))
                     and ($2::text='' or strpos(lower(concat_ws(' ',id,actor_user_id,workspace_id,event_type)),lower($2))>0)
                   order by created_at desc,id desc limit $1""", *body.parameters(limit),
            )
        finally:
            await conn.close()
        return _page("events",redact_secrets([{**dict(r),"metadata":json.loads(r["metadata"])} for r in rows]),limit)

    @router.get("/providers/rates")
    async def provider_rates(actor: UUID = Depends(identity)):
        await _require_admin(actor,"providers.read")
        from provider_budget import rate_inventory
        from provider_execution import compatible_destination
        result = await asyncio.to_thread(rate_inventory)
        target = compatible_destination()
        return {**result,"compatible_origin":target["origin"] if target else None}

    @router.get("/providers/policy")
    async def get_platform_provider_policy(scope_type: str = "platform", scope_id: str = "global", actor: UUID = Depends(identity)):
        await _require_admin(actor, "providers.read")
        target = policy_scope(scope_type, scope_id)
        conn = await _db_conn()
        try:
            row = await conn.fetchrow(
                "select * from private.provider_routing_policies where scope_type=$1 and scope_id=$2", scope_type, target
            )
        finally:
            await conn.close()
        return {"policy": dict(row) if row else {}}

    @router.put("/providers/policy")
    async def update_platform_provider_policy(body: ProviderPolicyUpdateRequest, actor: UUID = Depends(identity)):
        caller = await _require_admin(actor, "providers.manage")
        target = policy_scope(body.scope_type, body.scope_id)
        validate_provider_policy(body)
        conn = await _db_conn()
        try:
            async with conn.transaction():
                await _lock_platform_permission(conn, actor, "providers.manage")
                # Serialize creation of previously absent scope rows with paid
                # reservations, which also lock the platform policy.
                await conn.execute("select id from private.provider_routing_policies where scope_type='platform' and scope_id='global' for update")
                if body.scope_type != "platform":
                    table = "public.workspaces" if body.scope_type == "workspace" else "public.organizations"
                    if not await conn.fetchval(f"select id from {table} where id=$1 for share", UUID(target)):
                        raise HTTPException(404, "Target unavailable")
                previous = await conn.fetchval("""
                    select updated_at from private.provider_routing_policies
                    where scope_type=$1 and scope_id=$2 for update
                """, body.scope_type, target)
                if previous != body.expected_updated_at:
                    raise HTTPException(409, "Policy changed. Reload and review the current policy.")
                row = await conn.fetchrow(
                    """
                    insert into private.provider_routing_policies
                      (scope_type, scope_id, default_mode, paid_enabled, explicit_consent_at, explicit_consent_by,
                       allow_fallback_to_paid, daily_spend_limit_usd, monthly_spend_limit_usd, allowed_providers, updated_by,daily_token_limit,monthly_token_limit)
                    values ($9, $10, $1, $2, case when $2 and $3 then now() else null end,
                            case when $2 and $3 then $4::uuid else null::uuid end, $5, $6, $7, $8, $4::uuid,$11,$12)
                    on conflict (scope_type, scope_id)
                    do update set
                      default_mode = excluded.default_mode,
                      paid_enabled = excluded.paid_enabled,
                      explicit_consent_at = case when excluded.paid_enabled and $3 then clock_timestamp() else null end,
                      explicit_consent_by = case when excluded.paid_enabled and $3 then $4::uuid else null::uuid end,
                      allow_fallback_to_paid = excluded.allow_fallback_to_paid,
                      daily_spend_limit_usd = excluded.daily_spend_limit_usd,
                      monthly_spend_limit_usd = excluded.monthly_spend_limit_usd,
                      daily_token_limit=case when $13::boolean then excluded.daily_token_limit else private.provider_routing_policies.daily_token_limit end,
                      monthly_token_limit=case when $14::boolean then excluded.monthly_token_limit else private.provider_routing_policies.monthly_token_limit end,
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
                    body.allowed_providers, body.scope_type, target,
                    body.daily_token_limit,body.monthly_token_limit,
                    "daily_token_limit" in body.model_fields_set,"monthly_token_limit" in body.model_fields_set,
                )
                await conn.execute(
                    "insert into public.audit_events (actor_user_id, event_type, metadata) values ($1, 'admin.provider_policy_updated', $2::jsonb)",
                    caller.user_id,
                    json.dumps({"default_mode": body.default_mode, "paid_enabled": body.paid_enabled,
                                "scope_type": body.scope_type, "scope_id": target,
                                "daily_usd":str(body.daily_spend_limit_usd),"monthly_usd":str(body.monthly_spend_limit_usd),
                                "daily_tokens":row["daily_token_limit"],"monthly_tokens":row["monthly_token_limit"],
                                "providers":body.allowed_providers}),
                )
        finally:
            await conn.close()
        return {"policy": dict(row)}

    @router.get("/training")
    async def list_training_runs(limit: int = Query(default=50, ge=1, le=200), actor: UUID = Depends(identity)):
        return await search_training(DirectorySearch(),False,limit,actor)

    @router.post("/training/search")
    async def search_training(body: DirectorySearch, active: bool = False,
                              limit: int = Query(default=50,ge=1,le=200), actor: UUID = Depends(identity)):
        await _require_admin(actor, "training.read")
        conn = await _db_conn()
        try:
            rows = await conn.fetch("""
                select r.id,j.workspace_id,j.state,j.created_at,j.deadline,j.attempt,j.fence,j.cancel_requested_at,
                  j.finished_at,r.dispatched_at,r.retained_until,r.profile_sha256,r.decision_digest,
                  r.route->>'device' as device, a.approved_at,
                  private.training_reviewer_active(j.id) as reviewer_active,
                  case when r.retained_until>now() and r.erase_requested_at is null then r.profile->>'model_id' end as model_id,
                  case when r.retained_until>now() and r.erase_requested_at is null then r.profile->>'max_steps' end as max_steps,
                  case when r.retained_until>now() and r.erase_requested_at is null then r.profile->>'mode' end as mode,
                  case when r.retained_until>now() and r.erase_requested_at is null then r.profile->>'memory_mib' end as memory_mib,
                  case when r.retained_until>now() and r.erase_requested_at is null then r.profile->>'max_seconds' end as max_seconds,
                  case when r.retained_until>now() and r.erase_requested_at is null then r.profile->>'storage_bytes' end as storage_bytes,
                  private.training_execution_allowed(j.id) as approved,
                  j.deadline>now()+interval '30 seconds' and j.state='queued'
                    and j.cancel_requested_at is null and r.dispatched_at is null
                    and r.erase_requested_at is null and r.retained_until>now() and r.profile is not null
                    and (r.profile->>'expires_at')::timestamptz>now()
                    and private.training_actor_allowed(j.workspace_id,j.actor_id)
                    and private.workload_admitted(j.actor_id,j.workspace_id,'model_training_enabled') as reviewable
                from private.model_training_runs r join private.durable_jobs j on j.id=r.id
                left join private.training_execution_approvals a on a.job_id=j.id
                where j.kind='model_training'
                  and (not $5::boolean or j.state in ('queued','running'))
                  and ($3::timestamptz is null or (j.created_at,j.id)<($3,$4::uuid))
                  and ($2::text='' or strpos(lower(concat_ws(' ',j.id,j.workspace_id,j.state,r.route->>'device',
                    case when r.retained_until>now() and r.erase_requested_at is null then r.profile->>'model_id' end)),lower($2))>0)
                order by j.created_at desc,j.id desc limit $1""", *body.parameters(limit), active)
        finally:
            await conn.close()
        return {**_page("training_runs",[dict(r) for r in rows],limit),
                "execution_enabled":os.getenv("THINKFRAME_TRAINING_ENABLED") == "true"}

    @router.post("/training/{job_id}/decision")
    async def decide_training(job_id: UUID, body: TrainingDecision, actor: UUID = Depends(identity)):
        caller = await _require_admin(actor, "training.manage")
        if not body.confirmed or not body.reason.strip() or (body.expected_approval and not body.expected_approval.tzinfo):
            raise HTTPException(400, "Confirm the reviewed training request and provide an audit reason")
        conn = await _db_conn()
        try:
            async with conn.transaction():
                await _lock_platform_permission(conn, actor, "training.manage")
                row = await conn.fetchrow("""
                    select j.state,j.actor_id,j.deadline>clock_timestamp()+interval '30 seconds'
                      and r.retained_until>clock_timestamp() and r.erase_requested_at is null
                      and r.dispatched_at is null and r.profile is not null
                      and (r.profile->>'expires_at')::timestamptz>clock_timestamp()
                      and private.training_actor_allowed(j.workspace_id,j.actor_id)
                      and private.workload_admitted(j.actor_id,j.workspace_id,'model_training_enabled') as eligible
                    from private.durable_jobs j join private.model_training_runs r on r.id=j.id
                    where j.id=$1 and j.workspace_id=$2 and r.decision_digest=$3
                      and j.kind='model_training' and j.state in ('queued','running')
                      and j.cancel_requested_at is null and j.fence=$4 and j.state::text=$5
                      for update of j,r
                """,job_id,body.workspace_id,body.decision_digest,body.fence,body.expected_state)
                approved = await conn.fetchval("""
                    select approved_at from private.training_execution_approvals where job_id=$1 for update
                """,job_id)
                if not row or approved != body.expected_approval:
                    raise HTTPException(409, "Training request changed. Refresh the queue.")
                if body.action == "approve":
                    if (os.getenv("THINKFRAME_TRAINING_ENABLED") != "true" or not row["eligible"]
                            or row["state"] != "queued"):
                        raise HTTPException(409, "Training admission unavailable")
                    if not await conn.fetchval("""
                        insert into private.training_execution_approvals(job_id,decision_digest,reviewer)
                        values($1,$2,$3) on conflict(job_id) do update
                          set reviewer=excluded.reviewer,approved_at=clock_timestamp(),
                              decision_digest=excluded.decision_digest
                          where not private.training_reviewer_active($1)
                        returning job_id
                    """,job_id,body.decision_digest,caller.user_id):
                        raise HTTPException(409, "Training request already reviewed")
                else:
                    await _request_job_cancellation(conn, job_id)
                await conn.execute("""
                    insert into public.audit_events(actor_user_id,workspace_id,event_type,metadata)
                    values($1,$2,'admin.training_decision',$3::jsonb)
                """,caller.user_id,body.workspace_id,json.dumps({"job_id":str(job_id),"action":body.action,
                    "decision_digest":body.decision_digest,"fence":body.fence,
                    "reason":redact_secrets(body.reason.strip())}))
        finally:
            await conn.close()
        return {"job_id":job_id,"action":body.action}

    @router.get("/maintenance")
    async def get_maintenance(actor: UUID = Depends(identity)):
        await _require_admin(actor, "dashboard.read")
        conn = await _db_conn()
        try:
            row = await conn.fetchrow("select * from private.admin_maintenance_state where id = true")
        finally:
            await conn.close()
        return {"maintenance": dict(row) if row else {}}

    @router.post("/maintenance")
    async def update_maintenance(body: MaintenanceUpdateRequest, actor: UUID = Depends(identity)):
        caller = await _require_admin(actor, "maintenance.manage")
        if not body.reason.strip() or body.expected_updated_at.tzinfo is None:
            raise HTTPException(422,"Supply a reason and the last observed maintenance timestamp")
        conn = await _db_conn()
        try:
            async with conn.transaction():
                await _lock_platform_permission(conn, actor, "maintenance.manage")
                row = await conn.fetchrow(
                    """
                    update private.admin_maintenance_state
                    set maintenance_mode = $1, draining = $2, reason = $3, updated_by = $4, updated_at = now()
                    where id = true and updated_at=$5
                    returning *
                    """,
                    body.maintenance_mode,
                    body.draining,
                    redact_secrets(body.reason.strip()),
                    caller.user_id,
                    body.expected_updated_at,
                )
                if not row:
                    raise HTTPException(409,"Maintenance state or permission changed. Refresh before retrying.")
                await conn.execute(
                    "insert into public.audit_events (actor_user_id, event_type, metadata) values ($1, 'admin.maintenance_updated', $2::jsonb)",
                    caller.user_id,
                    json.dumps({"maintenance_mode": body.maintenance_mode, "draining": body.draining, "reason": redact_secrets(body.reason[:256])}),
                )
        finally:
            await conn.close()
        return {"maintenance": dict(row) if row else {}}

    app.include_router(router)
