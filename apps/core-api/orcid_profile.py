"""Researcher attribution. Never use an ORCID iD to authorize workspace access."""
import base64
import asyncio
from datetime import datetime, timezone
from hashlib import sha256
import hmac
import json
import os
import re
import secrets
import time
from typing import Literal
from urllib.parse import urlencode, urlsplit
from uuid import UUID, uuid4

from execution_json import InvalidExecutionJSON, checked_command
from fastapi import HTTPException, Request
import httpx
from pydantic import BaseModel, ConfigDict, Field, SecretStr

from github_profile import broker_options, exchange, profile_connection
from knowledge_context import authorize_workspace
from offline_api import Bearer
from public_citation import DOI_PATTERN
from worker_secret import worker_secret

IDENTIFIER = r"^[0-9]{4}-[0-9]{4}-[0-9]{4}-[0-9]{3}[0-9X]$"
capacity = asyncio.Semaphore(3)


class Command(BaseModel):
    model_config = ConfigDict(strict=True, extra="forbid")
    workspace_id: UUID
    operation: Literal["status", "start", "callback", "disconnect", "works"]
    revision: int | None = Field(default=None, ge=0, le=2147483646)
    state: str | None = Field(default=None, pattern=r"^[a-zA-Z0-9_-]{43}$", repr=False)
    code: SecretStr | None = Field(default=None, max_length=256)
    cursor: str | None = Field(default=None, max_length=2048,
                                pattern=r"^[A-Za-z0-9_-]+\.[A-Za-z0-9_-]{43}$", repr=False)


class Work(BaseModel):
    doi: str = Field(pattern=DOI_PATTERN)
    title: str = Field(max_length=240)


class Status(BaseModel):
    model_config = ConfigDict(extra="forbid")
    workspace_id: UUID
    actor_id: UUID
    revision: int = Field(ge=0)
    researcher: str | None = Field(default=None, pattern=IDENTIFIER)
    linked_at: datetime | None = None
    authorize_url: str | None = None
    works: list[Work] | None = Field(default=None, max_length=10)
    next_cursor: str | None = Field(default=None, max_length=2048)


class Continuation(BaseModel):
    model_config = ConfigDict(strict=True, extra="forbid")
    version: Literal[1]
    nonce: UUID
    actor_id: UUID
    workspace_id: UUID
    revision: int = Field(ge=0, le=2147483646)
    researcher: str = Field(pattern=IDENTIFIER)
    snapshot_modified: int = Field(ge=0)
    snapshot_count: int | None = Field(default=None, ge=0)
    page: int = Field(ge=0, le=1000000)
    group_index: int = Field(ge=0, le=1000000)
    summary_index: int = Field(ge=0, le=1000000)
    issued_at: int = Field(ge=0)
    expires_at: int = Field(ge=0)


def checked_id(value):
    if not isinstance(value, str) or not re.fullmatch(IDENTIFIER, value):
        raise ValueError()
    digits = value.replace("-", "")
    total = 0
    for digit in digits[:-1]:
        total = (total + int(digit)) * 2
    if digits[-1] != "0123456789X"[(12 - total % 11) % 11]:
        raise ValueError()
    return value


WORKS_PAGE_SIZE = 10
WORKS_RESPONSE_LIMIT = 1048576
CURSOR_TTL_SECONDS = 900


def _cursor_key():
    name = "THINKFRAME_ORCID_CURSOR_SECRET"
    if not os.getenv(name + "_FILE") or os.getenv(name):
        raise ValueError("ORCID cursor signing file is required")
    secret = worker_secret(name)
    if not re.fullmatch(r"[A-Za-z0-9_-]{43,128}", secret):
        raise ValueError("Invalid ORCID cursor secret")
    return secret.encode("ascii")


def _encode_cursor(cursor, key):
    payload = json.dumps(cursor.model_dump(mode="json"), separators=(",", ":"), sort_keys=True).encode()
    encoded = base64.urlsafe_b64encode(payload).rstrip(b"=").decode("ascii")
    signature = hmac.new(key, encoded.encode("ascii"), sha256).digest()
    signed = base64.urlsafe_b64encode(signature).rstrip(b"=").decode("ascii")
    token = encoded + "." + signed
    if len(token) > 2048:
        raise ValueError("ORCID continuation is too large")
    return token


def _decode_cursor(token, key):
    if not isinstance(token, str) or len(token) > 2048 or not re.fullmatch(
            r"[A-Za-z0-9_-]+\.[A-Za-z0-9_-]{43}", token):
        raise HTTPException(400, "Invalid continuation")
    encoded, supplied = token.split(".", 1)
    expected = base64.urlsafe_b64encode(
        hmac.new(key, encoded.encode("ascii"), sha256).digest()
    ).rstrip(b"=").decode("ascii")
    if not hmac.compare_digest(supplied, expected):
        raise HTTPException(400, "Invalid continuation")
    try:
        raw = base64.b64decode(encoded + "=" * (-len(encoded) % 4), altchars=b"-_", validate=True)
        cursor = Continuation.model_validate_json(raw)
    except Exception:
        raise HTTPException(400, "Invalid continuation") from None
    now = int(time.time())
    if (cursor.expires_at - cursor.issued_at != CURSOR_TTL_SECONDS
            or cursor.issued_at > now + 30 or cursor.expires_at <= now):
        raise HTTPException(409, "Continuation expired")
    return cursor


class PublicWorksReadError(ValueError):
    def __init__(self, outcome):
        self.outcome = outcome
        super().__init__(outcome)


async def public_works(http, researcher, page=0, group_index=0, summary_index=0,
                       expected_modified=None, expected_count=None, check_snapshot=False):
    url = "https://pub.orcid.org/v3.0/" + checked_id(researcher) + "/works?" + urlencode({
        "page": page, "page-size": WORKS_PAGE_SIZE,
    })
    # Public works only. Never attach or forward an OAuth access token.
    async with http.stream("GET", url, headers={"Accept": "application/vnd.orcid+json",
                                                "Accept-Encoding": "identity"}) as response:
        if response.status_code != 200:
            raise PublicWorksReadError("rate_limited" if response.status_code == 429 else "provider_unavailable")
        if response.headers.get("content-encoding", "identity") != "identity":
            raise PublicWorksReadError("invalid_response")
        raw = bytearray()
        async for part in response.aiter_raw():
            if len(raw) + len(part) > WORKS_RESPONSE_LIMIT:
                raise ValueError()
            raw.extend(part)
    record = json.loads(raw)
    if not isinstance(record, dict) or record.get("path") != "/" + researcher + "/works":
        raise ValueError()
    modified_record = record.get("last-modified-date")
    modified = modified_record.get("value") if isinstance(modified_record, dict) else None
    if isinstance(modified, bool) or not isinstance(modified, int) or modified < 0:
        raise ValueError()
    count = record.get("num-found")
    if count is not None and (isinstance(count, bool) or not isinstance(count, int) or count < 0):
        raise ValueError()
    if check_snapshot and (modified != expected_modified or count != expected_count):
        raise HTTPException(409, "Public works snapshot changed")
    groups = record.get("group", [])
    if not isinstance(groups, list) or len(groups) > WORKS_PAGE_SIZE:
        raise ValueError()
    if group_index > len(groups) or (groups and group_index == len(groups)):
        raise HTTPException(409, "Public works continuation changed")
    more_pages = ((page + 1) * WORKS_PAGE_SIZE < count) if count is not None else len(groups) == WORKS_PAGE_SIZE
    found = []
    seen = set()

    def work_from_summary(summary):
        if not isinstance(summary, dict) or summary.get("visibility") != "PUBLIC":
            return None
        title_data = summary.get("title")
        title_data = title_data.get("title") if isinstance(title_data, dict) else None
        title = title_data.get("value") if isinstance(title_data, dict) else None
        if not isinstance(title, str):
            return None
        title = " ".join(title.split())[:240]
        if not title or not title.isprintable():
            return None
        external = summary.get("external-ids")
        identifiers = external.get("external-id", []) if isinstance(external, dict) else []
        if not isinstance(identifiers, list):
            raise ValueError()
        for identifier in identifiers:
            if not isinstance(identifier, dict):
                continue
            doi = identifier.get("external-id-value")
            if (identifier.get("external-id-type") == "doi"
                    and identifier.get("external-id-relationship") == "self"
                    and isinstance(doi, str) and re.fullmatch(DOI_PATTERN, doi)):
                return Work(title=title, doi=doi)
        return None

    for current_group in range(group_index, len(groups)):
        group = groups[current_group]
        if not isinstance(group, dict):
            raise ValueError()
        summaries = group.get("work-summary", [])
        if not isinstance(summaries, list):
            raise ValueError()
        first_summary = summary_index if current_group == group_index else 0
        if first_summary > len(summaries):
            raise HTTPException(409, "Public works continuation changed")
        for current_summary in range(first_summary, len(summaries)):
            work = work_from_summary(summaries[current_summary])
            if work is None or work.doi.lower() in seen:
                continue
            seen.add(work.doi.lower())
            found.append(work)
            if len(found) == WORKS_PAGE_SIZE:
                if current_summary + 1 < len(summaries):
                    position = (page, current_group, current_summary + 1)
                elif current_group + 1 < len(groups):
                    position = (page, current_group + 1, 0)
                elif more_pages:
                    position = (page + 1, 0, 0)
                else:
                    position = None
                return found, position, modified, count
    position = (page + 1, 0, 0) if more_pages else None
    return found, position, modified, count


async def manage(body, actor, authorize):
    config = broker_options(urlsplit(worker_secret("THINKFRAME_ORCID_DSN")), "thinkframe_orcid_login")

    async def call(action, revision=None, digest=None, researcher=None):
        await authorize()
        db = await profile_connection(config)
        try:
            raw = await db.fetchval("select private.orcid_identity($1,$2,$3,$4,$5,$6)",
                                    body.workspace_id, actor, action, revision, digest, researcher)
            return Status(workspace_id=body.workspace_id, actor_id=actor, **json.loads(raw))
        finally:
            await db.close(timeout=1)

    async def cursor_action(action, token, cursor):
        await authorize()
        db = await profile_connection(config)
        try:
            value = await db.fetchval(
                "select private.orcid_work_cursor($1,$2,$3,$4,$5,$6)",
                body.workspace_id, actor, action, cursor.revision,
                sha256(token.encode("ascii")).hexdigest(),
                datetime.fromtimestamp(cursor.expires_at, timezone.utc),
            )
            if value is not True:
                if action == "consume":
                    raise HTTPException(409, "Continuation already used or expired")
                raise HTTPException(503, "Continuation unavailable")
        finally:
            await db.close(timeout=1)

    async def observe_works(revision, outcome):
        await authorize()
        db = await profile_connection(config)
        try:
            recorded = await db.fetchval("select private.observe_orcid_public_works($1,$2,$3,$4)",
                                         body.workspace_id, actor, revision, outcome)
            if recorded is not True:
                raise HTTPException(409, "Researcher identity changed")
        finally:
            await db.close(timeout=1)

    if body.operation != "works" and body.cursor is not None:
        raise HTTPException(400, "Continuation is only valid for public works")
    if body.operation in ("status", "disconnect"):
        return await call(body.operation, body.revision)
    async with httpx.AsyncClient(timeout=6, trust_env=False, follow_redirects=False,
                                 headers={"User-Agent": "ThinkFrame", "Accept": "application/json"}) as http:
        if body.operation == "works":
            link = await call("status")
            if not link.researcher or body.revision != link.revision:
                raise HTTPException(409, "Refresh researcher identity")
            key = _cursor_key()
            cursor = _decode_cursor(body.cursor, key) if body.cursor else None
            if cursor and (cursor.actor_id != actor or cursor.workspace_id != body.workspace_id
                           or cursor.revision != link.revision or cursor.researcher != link.researcher):
                raise HTTPException(409, "Researcher identity changed")
            if cursor:
                await cursor_action("consume", body.cursor, cursor)
            page, group_index, summary_index = (
                (cursor.page, cursor.group_index, cursor.summary_index) if cursor else (0, 0, 0)
            )
            try:
                works, position, modified, count = await public_works(
                    http, link.researcher, page, group_index, summary_index,
                    cursor.snapshot_modified if cursor else None,
                    cursor.snapshot_count if cursor else None,
                    check_snapshot=cursor is not None,
                )
            except (httpx.HTTPError, ValueError, TypeError, KeyError) as error:
                outcome = error.outcome if isinstance(error, PublicWorksReadError) else (
                    "provider_unavailable" if isinstance(error, httpx.HTTPError) else "invalid_response"
                )
                try:
                    await observe_works(link.revision, outcome)
                except Exception:
                    pass
                raise
            if await call("status") != link:
                raise HTTPException(409, "Researcher identity changed")
            await observe_works(link.revision, "success")
            next_cursor = None
            if position:
                issued_at = int(time.time())
                next_state = Continuation(
                    version=1, nonce=uuid4(), actor_id=actor, workspace_id=body.workspace_id,
                    revision=link.revision, researcher=link.researcher,
                    snapshot_modified=modified, snapshot_count=count,
                    page=position[0], group_index=position[1], summary_index=position[2],
                    issued_at=issued_at, expires_at=issued_at + CURSOR_TTL_SECONDS,
                )
                next_cursor = _encode_cursor(next_state, key)
                await cursor_action("issue", next_cursor, next_state)
            return link.model_copy(update={"works": works, "next_cursor": next_cursor})
        callback = os.environ["THINKFRAME_ORCID_CALLBACK"]
        client_id = os.environ["THINKFRAME_ORCID_CLIENT_ID"]
        secret = worker_secret("THINKFRAME_ORCID_CLIENT_SECRET")
        if (not re.fullmatch(r"https://[a-z0-9.-]+(?::[0-9]{1,5})?/api/ai/orcid/callback", callback)
                or not re.fullmatch(r"APP-[A-Za-z0-9]{12,32}", client_id) or len(secret) < 16):
            raise ValueError()
        if body.operation == "start":
            state = secrets.token_urlsafe(32)
            pending = await call("start", body.revision, sha256(state.encode()).hexdigest())
            url = "https://orcid.org/oauth/authorize?" + urlencode({
                "client_id": client_id, "redirect_uri": callback, "scope": "/authenticate",
                "response_type": "code", "state": state,
            })
            return pending.model_copy(update={"authorize_url": url})
        if not body.state or not body.code or not body.code.get_secret_value():
            raise ValueError()
        fence = await call("consume", digest=sha256(body.state.encode()).hexdigest())
        grant = await exchange(http, "POST", "https://orcid.org/oauth/token", data={
            "client_id": client_id, "client_secret": secret, "grant_type": "authorization_code",
            "code": body.code.get_secret_value(), "redirect_uri": callback,
        })
        if (grant.get("scope", "").strip() != "/authenticate"
                or grant.get("token_type", "").lower() != "bearer" or not grant.get("access_token")):
            raise ValueError()
        researcher = checked_id(grant["orcid"])
        grant.clear()
        return await call("connect", fence.revision, researcher=researcher)


def install_orcid(app, credentials, authenticated_user, client):
    @app.post("/v1/orcid-profile", response_model=Status)
    async def profile(request: Request, authorization: Bearer):
        origin, headers = credentials(authorization)
        try:
            async with asyncio.timeout(18), client(origin) as upstream:
                raw = bytearray()
                async for part in request.stream():
                    if len(raw) + len(part) > 2048:
                        raise HTTPException(413, "Invalid input")
                    raw.extend(part)
                body = Command.model_validate_json(checked_command(raw))
                if (body.operation not in ("status", "disconnect")
                        and os.getenv("THINKFRAME_ORCID_ENABLED") != "true"):
                    raise HTTPException(404, "Unavailable")
                actor = await authenticated_user(upstream, headers)

                async def authorize():
                    await authorize_workspace(upstream, headers, body.workspace_id, actor)

                async with capacity:
                    result = await manage(body, actor, authorize)
                    await authorize()
                    return result
        except InvalidExecutionJSON:
            raise HTTPException(400, "Invalid JSON command") from None
        except HTTPException:
            raise
        except Exception:
            raise HTTPException(503, "Researcher connection not confirmed") from None
