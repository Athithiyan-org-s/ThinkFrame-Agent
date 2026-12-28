"""Opt-in GitHub public profile OAuth. No private repository or write scopes."""
import asyncio
import base64
from hashlib import sha256
import hmac
import json
import os
import re
import secrets
from urllib.parse import unquote, urlencode, urlsplit
from uuid import UUID

import asyncpg
from execution_json import InvalidExecutionJSON, checked_command
from fastapi import HTTPException, Request
import httpx
from pydantic import BaseModel, ConfigDict, Field, SecretStr, model_validator
from typing import Literal

from knowledge_context import authorize_workspace
from offline_api import Bearer
from worker_secret import worker_secret


class Action(BaseModel):
    model_config = ConfigDict(extra="forbid", strict=True)
    workspace_id: UUID
    operation: Literal["status", "start", "reauthorize", "callback", "sync", "repositories", "disconnect", "enable_sync", "disable_sync"]
    revision: int | None = Field(default=None, ge=0, le=2147483646)
    credential_revision: int | None = Field(default=None, ge=0, le=2147483646)
    consent: bool = False
    state: str | None = Field(default=None, pattern=r"^[A-Za-z0-9_-]{43}$", repr=False)
    code: SecretStr | None = Field(default=None, max_length=256)

    @model_validator(mode="after")
    def rotation_consent(self):
        if self.operation == "reauthorize":
            if not self.consent or self.revision is None or self.credential_revision is None or self.state is not None or self.code is not None:
                raise ValueError("Review the exact GitHub credential before reauthorization")
        elif self.credential_revision is not None or self.consent:
            raise ValueError("Credential rotation fields require reauthorization")
        return self


class Repository(BaseModel):
    model_config = ConfigDict(strict=True, extra="forbid")
    name: str = Field(pattern=r"^[A-Za-z0-9._-]{1,100}$")
    language: str | None = Field(max_length=80)
    open_items: int = Field(ge=0)
    stars: int = Field(ge=0)
    archived: bool
    updated_at: str = Field(pattern=r"^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ$")


class Status(BaseModel):
    snapshot: str | None = Field(default=None, pattern=r"^[0-9a-f]{64}$")
    repositories: list[Repository] | None = Field(default=None, max_length=5)
    model_config = ConfigDict(extra="forbid")
    workspace_id: UUID
    actor_id: UUID
    revision: int
    login: str | None = Field(default=None, pattern=r"^[a-zA-Z0-9-]{1,39}$")
    public_repos: int | None = Field(default=None, ge=0)
    synced_at: str | None = None
    authorize_url: str | None = None
    auto_sync: bool = False
    failures: int = Field(default=0, ge=0, le=3)
    credential_revision: int = Field(default=0, ge=0, le=2147483647)
    credential_state: Literal["disconnected", "present", "rejected"] = "disconnected"
    health_observed_at: str | None = None
    last_success_at: str | None = None
    last_outcome: Literal["success", "credential_rejected", "rate_limited", "provider_unavailable", "invalid_response", "unknown_failure"] | None = None
    rotation_pending: bool = False


class Profile(BaseModel):
    id: int = Field(strict=True, gt=0)
    login: str = Field(pattern=r"^[a-zA-Z0-9-]{1,39}$")
    public_repos: int = Field(strict=True, ge=0)


def options(*, consumer=False):
    url = urlsplit(worker_secret("THINKFRAME_SYNC_DSN" if consumer else "THINKFRAME_GITHUB_DSN"))
    prefix = "thinkframe_sync_login" if consumer else "thinkframe_github_login"
    return broker_options(url, prefix)


def broker_options(url, prefix):
    user = unquote(url.username or "")
    if (url.scheme not in {"postgres", "postgresql"} or not url.password
            or not re.fullmatch("[a-zA-Z0-9.-]+", url.hostname or "")
            or not re.fullmatch(prefix + r"(?:_[a-z0-9_]+)?(?:\.[a-z0-9]+)?", user)
            or not re.fullmatch("/[a-zA-Z0-9_-]+", url.path) or url.query or url.fragment):
        raise ValueError()
    return dict(host=url.hostname, user=user, password=unquote(url.password), port=url.port or 5432,
                database=url.path[1:], ssl="verify-full", timeout=3, command_timeout=4,
                statement_cache_size=0)


async def exchange(http, method, url, **kwargs):
    async with http.stream(method, url, **kwargs) as response:
        if response.status_code != 200:
            raise ValueError()
        raw = bytearray()
        async for part in response.aiter_bytes():
            if len(part) + len(raw) > 65536:
                raise ValueError()
            raw.extend(part)
        return json.loads(raw)


def b64(value):
    return base64.urlsafe_b64encode(value).decode().rstrip("=")


async def read_profile(http, token):
    if not re.fullmatch(r"gho_[a-zA-Z0-9]{20,240}", token):
        raise GitHubReadError("invalid_response")
    try:
        async with http.stream("GET", "https://api.github.com/user", headers={"Authorization": "Bearer " + token}) as response:
            if response.status_code != 200:
                outcome = "credential_rejected" if response.status_code == 401 else (
                    "rate_limited" if response.status_code == 429 or response.status_code == 403
                    and response.headers.get("x-ratelimit-remaining") == "0" else "provider_unavailable"
                )
                raise GitHubReadError(outcome)
            raw = bytearray()
            async for part in response.aiter_bytes():
                if len(raw) + len(part) > 65536:
                    raise GitHubReadError("invalid_response")
                raw.extend(part)
        return Profile.model_validate_json(bytes(raw))
    except GitHubReadError:
        raise
    except (ValueError, TypeError, KeyError):
        raise GitHubReadError("invalid_response") from None
    except httpx.HTTPError:
        raise GitHubReadError("provider_unavailable") from None


class GitHubReadError(ValueError):
    """A bounded outcome code; never retain a provider body or credential."""

    def __init__(self, outcome):
        self.outcome = outcome
        super().__init__(outcome)


async def manage(body, actor, db):
    async def call(action, version=None, *, state=None, token=None, profile=None):
        value = await db.fetchval(
            "select private.github_profile($1,$2,$3,$4,$5,$6,$7)", body.workspace_id,
            actor, action, version, state, token, json.dumps(profile) if profile else None,
        )
        return json.loads(value)

    def status(data, url=None):
        return Status(workspace_id=body.workspace_id, actor_id=actor, authorize_url=url, **data)

    if body.operation in ("status", "disconnect"):
        return status(await call(body.operation, body.revision))
    if body.operation == "repositories":
        before = status(await call("status", body.revision))
        if before.revision != body.revision or not before.login:
            raise ValueError("Connection required")
        # Public metadata needs no access token. Never dereference a returned URL.
        async with httpx.AsyncClient(timeout=5, follow_redirects=False, trust_env=False,
                                     headers={"Accept":"application/vnd.github+json", "User-Agent":"ThinkFrame"}) as http:
            rows = await exchange(http, "GET", "https://api.github.com/users/" + before.login + "/repos",
                                  params={"type":"owner","sort":"updated","direction":"desc","per_page":5})
        if not isinstance(rows,list) or len(rows)>5:
            raise ValueError("Invalid repository response")
        records = []
        for row in rows:
            if (row["private"] is not False or row["visibility"]!="public"
                    or row["owner"]["login"]!=before.login or row["name"] in (".","..")):
                raise ValueError("Repository scope unavailable")
            records.append(Repository(name=row["name"],language=row["language"],archived=row["archived"],
                                      open_items=row["open_issues_count"],stars=row["stargazers_count"],
                                      updated_at=row["updated_at"]))
        after = status(await call("status",body.revision))
        if after != before:
            raise ValueError("Connection changed")
        binding = [str(actor), str(body.workspace_id), after.login, after.revision,
                   [row.model_dump() for row in records]]
        digest = sha256(json.dumps(binding, sort_keys=True, separators=(",", ":")).encode()).hexdigest()
        return after.model_copy(update={"repositories": records, "snapshot": digest})
    if body.operation == "sync":
        credential = await call("credential", body.revision)
        if (not isinstance(credential, dict) or type(credential.get("credential_revision")) is not int
                or type(credential.get("github_id")) is not int or not isinstance(credential.get("token"), str)):
            raise ValueError("Current credential unavailable")
        async with httpx.AsyncClient(timeout=5, follow_redirects=False, trust_env=False,
                                     headers={"Accept": "application/json", "User-Agent": "ThinkFrame"}) as http:
            try:
                profile = await read_profile(http, credential["token"])
                if profile.id != credential["github_id"]:
                    raise GitHubReadError("credential_rejected")
            except GitHubReadError as error:
                try:
                    await call("failure", body.revision, profile={
                        "outcome": error.outcome, "credential_revision": credential["credential_revision"],
                    })
                except Exception:
                    # A newer credential/membership wins. The failed read never
                    # causes a second dispatch or overwrites newer health.
                    pass
                raise
        return status(await call("sync", body.revision, profile=profile.model_dump()))
    client_id = os.environ["THINKFRAME_GITHUB_CLIENT_ID"]
    secret = worker_secret("THINKFRAME_GITHUB_CLIENT_SECRET")
    callback = os.environ["THINKFRAME_GITHUB_CALLBACK"]
    if (not re.fullmatch(r"https://[a-z0-9.-]+(?::[0-9]{1,5})?/api/ai/github/callback", callback)
            or len(secret) < 20 or not re.fullmatch("[a-zA-Z0-9_-]{6,80}", client_id)):
        raise ValueError()
    state = secrets.token_urlsafe(32) if body.operation in ("start", "reauthorize") else body.state
    if body.operation in ("start", "reauthorize", "callback"):
        if not state:
            raise ValueError()
        digest = sha256(state.encode()).hexdigest()
        verifier = b64(hmac.digest(secret.encode(), f"{actor}:{body.workspace_id}:{state}".encode(), "sha256"))
        if body.operation in ("start", "reauthorize"):
            rotation = {"consent": body.consent, "credential_revision": body.credential_revision} if body.operation == "reauthorize" else None
            data = await call(body.operation, body.revision, state=digest, profile=rotation)
            url = "https://github.com/login/oauth/authorize?" + urlencode({
                "client_id": client_id, "redirect_uri": callback, "state": state, "scope": "",
                "code_challenge": b64(sha256(verifier.encode()).digest()), "code_challenge_method": "S256",
            })
            return status(data, url)

    async with httpx.AsyncClient(timeout=5, follow_redirects=False, trust_env=False,
                                 headers={"Accept":"application/json", "User-Agent":"ThinkFrame"}) as http:
        if body.operation == "callback" and body.code:
            version = (await call("consume", state=digest))["revision"]
            grant = await exchange(http, "POST", "https://github.com/login/oauth/access_token", data={
                "client_id":client_id, "client_secret":secret, "redirect_uri":callback,
                "code":body.code.get_secret_value(), "code_verifier":verifier,
            })
            if grant.get("scope") != "" or grant.get("token_type") != "bearer":
                raise ValueError()
            token = grant["access_token"]
            action = "connect"
        else:
            raise ValueError()
        profile = await read_profile(http, token)
        return status(await call(action, version, token=token if action == "connect" else None,
                                 profile=profile.model_dump()))


async def profile_connection(config=None):
    db = await asyncpg.connect(**(config or options()))
    try:
        if not await db.fetchval("""
            select current_setting('log_parameter_max_length',true)='0'
              and current_setting('log_parameter_max_length_on_error',true)='0'
              and coalesce(current_setting('pgaudit.log_parameter',true),'off')='off'
        """):
            raise ValueError()
        return db
    except BaseException:
        await db.close(timeout=1)
        raise


async def read_granted_snapshot(workspace, actor, grant):
    if os.getenv("THINKFRAME_GITHUB_PROFILE_ENABLED") != "true":
        raise HTTPException(404, "GitHub connection unavailable")
    try:
        async with asyncio.timeout(18):
            db = await profile_connection()
            try:
                result = await manage(Action(workspace_id=workspace, operation="repositories",
                                             revision=grant.revision), actor, db)
            finally:
                await db.close(timeout=1)
            if not result.repositories or not hmac.compare_digest(result.snapshot or "", grant.snapshot):
                raise HTTPException(409, "Public records changed. Review them again.")
            return [row.model_dump() for row in result.repositories]
    except HTTPException:
        raise
    except Exception:
        raise HTTPException(503, "Public repository read unavailable") from None


def install_github(app, credentials, authenticated_user, client):
    @app.post("/v1/github-profile", response_model=Status)
    async def github(request: Request, authorization: Bearer):
        origin, headers = credentials(authorization)
        try:
            async with asyncio.timeout(18), client(origin) as upstream:
                data = bytearray()
                async for chunk in request.stream():
                    if len(data) + len(chunk) > 2048:
                        raise HTTPException(413, "Invalid input")
                    data.extend(chunk)
                body = Action.model_validate_json(checked_command(data))
                if (body.operation not in ("status", "disconnect", "disable_sync")
                        and os.getenv("THINKFRAME_GITHUB_PROFILE_ENABLED") != "true"):
                    raise HTTPException(404, "Unavailable")
                actor = await authenticated_user(upstream, headers)
                await authorize_workspace(upstream, headers, body.workspace_id, actor)
                db = await profile_connection()
                try:
                    enabled = {"enable_sync": True, "disable_sync": False}.get(body.operation)
                    if enabled and os.getenv("THINKFRAME_GITHUB_SYNC_ENABLED") != "true":
                        raise HTTPException(403, "Automatic sync unavailable")
                    if enabled is not None:
                        await db.fetchval("select private.github_schedule($1,$2,$3,$4)",
                                          body.workspace_id, actor, body.revision, enabled)
                        body = Action(workspace_id=body.workspace_id, operation="status")
                    result = await manage(body, actor, db)
                    schedule = json.loads(await db.fetchval("select private.github_schedule($1,$2,null,null)",
                                                           body.workspace_id, actor))
                    result = Status.model_validate({**result.model_dump(), **schedule})
                finally:
                    await db.close(timeout=1)
                await authorize_workspace(upstream, headers, body.workspace_id, actor)
                return result
        except InvalidExecutionJSON:
            raise HTTPException(400, "Invalid JSON command") from None
        except HTTPException:
            raise
        except Exception:
            raise HTTPException(503, "GitHub connection not confirmed") from None

    @app.post("/internal/github/push", include_in_schema=False)
    async def push(request: Request):
        if (os.getenv("THINKFRAME_GITHUB_SYNC_ENABLED") != "true"
                or os.getenv("THINKFRAME_GITHUB_PROFILE_ENABLED") != "true"):
            raise HTTPException(404, "Unavailable")
        try:
            async with asyncio.timeout(8):
                raw = bytearray()
                async for part in request.stream():
                    if len(raw)+len(part)>131072:
                        raise HTTPException(413, "Payload too large")
                    raw.extend(part)
                secret = worker_secret("THINKFRAME_GITHUB_HOOK_SECRET")
                expected = "sha256=" + hmac.new(secret.encode(), raw, sha256).hexdigest()
                if (len(secret)<32 or request.headers.get("x-github-event")!="push" or
                        not hmac.compare_digest(expected, request.headers.get("x-hub-signature-256",""))):
                    raise HTTPException(403, "Invalid signature")
                payload = json.loads(raw)
                sender = payload["sender"]["id"]
                if (type(sender) is not int or sender<=0 or payload["repository"]["private"] is not False
                        or payload["repository"]["owner"]["id"]!=sender
                        or not re.fullmatch("[a-f0-9]{40}",payload["after"])):
                    raise HTTPException(400, "Unsupported event")
                from datetime import UTC, datetime
                stamp = payload["repository"]["pushed_at"]
                if type(stamp) is not int or abs(datetime.now(UTC).timestamp()-stamp)>300:
                    raise HTTPException(400, "Expired event")
                db = await asyncpg.connect(**options())
                try:
                    await db.execute("select private.github_wake($1,$2)",sender,sha256(raw).hexdigest())
                finally:
                    await db.close(timeout=1)
                return {"received":True}
        except HTTPException:
            raise
        except Exception:
            raise HTTPException(503,"Hook unavailable") from None
