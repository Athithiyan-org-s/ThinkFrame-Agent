"""Caller-scoped account data and avatar lifecycle shared by both web runtimes.

The connection is supplied by trusted server configuration. All object
paths and RPC names are selected by server code; Supabase RLS and the
avatar lifecycle ledger remain the authorization boundary.
"""

import re
from dataclasses import dataclass, field
from urllib.parse import parse_qsl, urlsplit
from uuid import UUID, uuid4

import httpx
from fastapi import HTTPException, Request

from execution_json import decode_execution_json

INVITE_ROLES = ("admin", "manager", "member", "viewer")
MAX_IMAGE = 2 * 1024 * 1024


@dataclass(frozen=True)
class Caller:
    user_id: UUID
    access: str = field(repr=False)


def error(status=400, detail="Invalid account request"):
    raise HTTPException(status, detail)


def uuid_value(value, *, upstream=False):
    try:
        if isinstance(value, str) and str(UUID(value)) == value:
            return value
    except ValueError:
        pass
    error(502 if upstream else 400, "Invalid record identity")


def avatar_format(data):
    if not 4 <= len(data) <= MAX_IMAGE:
        return None
    if len(data) >= 24 and data[:8] == b'\x89PNG\r\n\x1a\n' and data[12:16] == b'IHDR':
        return 'png', 'image/png'
    if data[:3] == b'\xff\xd8\xff' and data[-2:] == b'\xff\xd9':
        return 'jpg', 'image/jpeg'
    if len(data) >= 16 and data[:4] == b'RIFF' and data[8:12] == b'WEBP':
        return 'webp', 'image/webp'
    return None


def own_avatar(user, value):
    return isinstance(value, str) and re.fullmatch(re.escape(str(user)) + r'/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\.(png|jpg|webp)', value) is not None


class AccountRejected(HTTPException):
    """Safe classification of existing PostgREST RPC failures."""

    def __init__(self, status, code=None, cooldown=False):
        super().__init__(status, "Account request rejected")
        self.code = code
        self.cooldown = cooldown


class AccountData:
    def __init__(self, connection, transport=None):
        self.connection = connection
        self.transport = transport

    async def call(self, session, method, path, *, params=None, body=None, content=None, extra_headers=None, binary=False, limit=256*1024):
        origin, key = self.connection()
        headers = {'apikey': key, 'Accept-Encoding': 'identity', 'Authorization': 'Bearer ' + session.access, **(extra_headers or {})}
        try:
            async with httpx.AsyncClient(base_url=origin, transport=self.transport, timeout=10, follow_redirects=False, trust_env=False) as client:
                async with client.stream(method, path, params=params, headers=headers, json=body, content=content) as response:
                    if not response.is_success:
                        if response.status_code in (400, 401, 403, 404, 409, 410, 429):
                            code, cooldown = None, False
                            if path.startswith('/rest/v1/rpc/'):
                                raw_error = bytearray()
                                async for chunk in response.aiter_bytes():
                                    if len(raw_error) + len(chunk) > 16384:
                                        break
                                    raw_error.extend(chunk)
                                else:
                                    try:
                                        parsed = decode_execution_json(raw_error)
                                        if isinstance(parsed, dict):
                                            code = parsed.get('code') if parsed.get('code') == 'PT409' else None
                                            message = parsed.get('message')
                                            cooldown = isinstance(message, str) and 'cooldown' in message.lower()
                                    except (ValueError, UnicodeError, RecursionError):
                                        pass
                            raise AccountRejected(response.status_code, code, cooldown)
                        error(503, 'Account request could not be confirmed. Reload before retrying.')
                    if binary and (response.status_code != 200 or "content-range" in response.headers
                                   or response.headers.get("content-encoding", "identity").lower() != "identity"):
                        error(502, "Incomplete private file")
                    raw = bytearray()
                    async for chunk in response.aiter_bytes():
                        if len(raw) + len(chunk) > limit:
                            error(502, 'Account response too large')
                        raw.extend(chunk)
                    if binary and (not raw or response.headers.get("content-length", str(len(raw))) != str(len(raw))):
                        error(502, "Incomplete private file")
            return bytes(raw) if binary else decode_execution_json(raw) if raw else None
        except (httpx.HTTPError, ValueError, UnicodeError, RecursionError):
            error(503, 'Account request could not be confirmed. Reload before retrying.')

    async def rpc(self, session, name, body):
        # Every name is selected by fixed route code, never a form field.
        if name not in {'accept_workspace_invitation', 'reject_workspace_invitation', 'resend_workspace_invitation', 'reserve_profile_avatar', 'retire_profile_avatar', 'finish_own_profile_avatar_cleanup'}:
            error(500, 'Unsupported operation')
        return await self.call(session, 'POST', '/rest/v1/rpc/' + name, body=body)

    async def avatar(self, session):
        rows = await self.call(session, 'GET', '/rest/v1/profiles', params={'select': 'user_id,avatar_path', 'user_id': 'eq.' + str(session.user_id), 'limit': '2'})
        if not isinstance(rows, list) or len(rows) != 1 or not isinstance(rows[0], dict) or rows[0].get('user_id') != str(session.user_id):
            error(503, 'Profile unavailable')
        value = rows[0].get('avatar_path')
        if value is not None and not own_avatar(session.user_id, value):
            error(503, 'Avatar path requires reconciliation')
        return value

    async def signed_avatar(self, session) -> str | None:
        """Issue a one-hour avatar preview with the caller's existing Storage authority."""
        path = await self.avatar(session)
        if path is None:
            return None
        endpoint = "/object/sign/profile-avatars/" + path
        try:
            response = await self.call(session, "POST", "/storage/v1" + endpoint,
                                       body={"expiresIn": 3600}, limit=8192)
        except AccountRejected as exc:
            if exc.status_code in (400, 403, 404):
                error(400, "Avatar unavailable")
            raise
        try:
            raw = response["signedURL"]
            if not isinstance(raw, str) or len(raw) > 8192:
                raise ValueError
            url = urlsplit(raw)
            fields = parse_qsl(url.query, strict_parsing=True, max_num_fields=1)
            if (url.scheme or url.netloc or url.fragment or url.path != endpoint
                    or len(fields) != 1 or fields[0][0] != "token"
                    or not re.fullmatch(r"[A-Za-z0-9_.-]{1,4096}", fields[0][1])
                    or raw != endpoint + "?token=" + fields[0][1]):
                raise ValueError
            origin, _ = self.connection()
            return origin + "/storage/v1" + raw
        except (ValueError, TypeError, KeyError):
            error(502, "Avatar unavailable")

    async def cas(self, session, previous, replacement):
        rows = await self.call(session, 'PATCH', '/rest/v1/profiles', params={'select': 'user_id,avatar_path', 'user_id': 'eq.' + str(session.user_id), 'avatar_path': 'is.null' if previous is None else 'eq.' + previous}, body={'avatar_path': replacement}, extra_headers={'Prefer': 'return=representation'})
        if rows == []:
            return False
        if rows != [{'user_id': str(session.user_id), 'avatar_path': replacement}]:
            error(503, 'Avatar transition could not be confirmed')
        return True

    async def retire(self, session, path):
        if path is None:
            return True
        if not own_avatar(session.user_id, path):
            return False
        try:
            if await self.rpc(session, 'retire_profile_avatar', {'p_path': path}) is not True:
                return False
            await self.call(session, 'DELETE', '/storage/v1/object/profile-avatars', body={'prefixes': [path]})
            return await self.rpc(session, 'finish_own_profile_avatar_cleanup', {'p_path': path}) is True
        except HTTPException:
            return False

    async def invitations(self, session, workspace, invitation=None):
        params = {'select': 'id,workspace_id,invited_email,role,status,expires_at', 'workspace_id': 'eq.' + workspace, 'status': 'eq.pending', 'limit': '100', 'order': 'created_at.desc'}
        if invitation:
            params.update(id='eq.' + invitation, limit='2')
        rows = await self.call(session, 'GET', '/rest/v1/invitations', params=params)
        if not isinstance(rows, list) or len(rows) > (1 if invitation else 100):
            error(502, 'Invalid invitation list')
        for row in rows:
            if (not isinstance(row, dict) or row.get('workspace_id') != workspace or row.get('status') != 'pending'
                    or row.get('role') not in INVITE_ROLES or not isinstance(row.get('invited_email'), str)
                    or (invitation and row.get('id') != invitation)):
                error(502, 'Invalid invitation scope')
            uuid_value(row.get('id'), upstream=True)
        return rows



def public_avatar_failure(status, payload):
    """Bound the public result vocabulary without leaking upstream details."""
    if not isinstance(payload, dict):
        payload = {}
    detail = payload.get("error", payload.get("detail"))
    if status == 401:
        return 401, "Sign in required"
    if status == 400:
        if detail == "PNG/JPEG/WebP up to 2 MB only":
            return 400, detail
        return 400, "Avatar upload not confirmed. Reload before retrying."
    if status == 409:
        return 409, "Avatar changed in another session. Reload before retrying."
    if status == 503 and detail in ("Python writes disabled", "Python avatar mutations disabled"):
        return 503, detail
    return 503, "Avatar update could not be confirmed. Reload before retrying."


class AvatarFailure(HTTPException):
    def __init__(self, status, detail, cleanup_pending=None):
        super().__init__(status, detail)
        self.cleanup_pending = cleanup_pending


async def read_avatar_bytes(request: Request) -> bytes:
    # The legacy client unwraps its multipart form. Do not trust its MIME
    # declaration, filename or byte count.
    image = bytearray()
    async for chunk in request.stream():
        if len(image) + len(chunk) > MAX_IMAGE:
            error(400, "PNG/JPEG/WebP up to 2 MB only")
        image.extend(chunk)
    if avatar_format(image) is None:
        error(400, "PNG/JPEG/WebP up to 2 MB only")
    return bytes(image)


async def publish_avatar(api, caller, data: bytes) -> dict:
    kind = avatar_format(data)
    if kind is None:
        error(400, "PNG/JPEG/WebP up to 2 MB only")
    extension, mime = kind
    previous = await api.avatar(caller)
    path = str(caller.user_id) + "/" + str(uuid4()) + "." + extension
    if await api.rpc(caller, "reserve_profile_avatar", {"p_path": path}) is not True:
        error(503, "Avatar reservation failed")
    try:
        await api.call(caller, "POST", "/storage/v1/object/profile-avatars/" + path,
                       content=data, extra_headers={"Content-Type": mime, "x-upsert": "false"})
    except HTTPException:
        cleaned = await api.retire(caller, path)
        raise AvatarFailure(400, "Avatar upload not confirmed. Reload before retrying.", not cleaned) from None
    try:
        updated = await api.cas(caller, previous, path)
    except HTTPException:
        # The write might already have committed. Preserve both candidates.
        raise AvatarFailure(503, "Avatar update could not be confirmed. Reload before retrying.", True) from None
    if not updated:
        cleaned = await api.retire(caller, path)
        raise AvatarFailure(409, "Avatar changed in another session. Reload before retrying.", not cleaned)
    return {"avatarPath": path, "cleanupPending": not await api.retire(caller, previous)}


async def detach_avatar(api, caller) -> dict:
    previous = await api.avatar(caller)
    if previous is None:
        return {"ok": True}
    try:
        updated = await api.cas(caller, previous, None)
    except HTTPException:
        raise AvatarFailure(503, "Avatar update could not be confirmed. Reload before retrying.", True) from None
    if not updated:
        raise AvatarFailure(409, "Avatar changed in another session. Reload before retrying.", False)
    return {"ok": True, "cleanupPending": not await api.retire(caller, previous)}
