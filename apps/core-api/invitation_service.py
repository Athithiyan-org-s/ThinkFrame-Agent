"""Python-owned invitation lifecycle and optional fixed-provider delivery.

Both web runtimes use the same caller-scoped RLS and RPC operations.
No service-role key, arbitrary destination origin, or arbitrary RPC name.
"""

import hashlib
import os
import re
import secrets
from dataclasses import dataclass, field
from datetime import UTC, datetime, timedelta
from html import escape
from urllib.parse import urlencode, urlsplit
from uuid import UUID

import httpx
from fastapi import HTTPException

from account_data import AccountRejected, INVITE_ROLES, error, uuid_value

MEMBERSHIP_EXISTS = "A membership already exists for this workspace. Contact a workspace administrator."


def public_invitation_failure(status, payload):
    """Translate only known invitation outcomes across a private HTTP boundary.

    Never echo an arbitrary upstream detail: provider errors and configuration
    may contain sensitive data. Unknown outcomes are not safe to retry.
    """
    if not isinstance(payload, dict):
        payload = {}
    detail = payload.get("error")
    code = payload.get("code")
    if status == 409 and code == "WORKSPACE_MEMBERSHIP_EXISTS":
        return 409, MEMBERSHIP_EXISTS
    if status == 502 and detail == "Invitation email delivery failed; invitation was revoked.":
        return 502, detail
    if status == 500 and detail == "Invitation email delivery failed and invitation cleanup could not be confirmed.":
        return 500, detail
    if status == 503 and detail in (
        "Invitation application URL and delivery mode must be configured.",
        "Invitation email delivery is not configured.",
        "Invitation HTTPS origin does not match the configured delivery origin",
    ):
        return 503, detail
    messages = {
        400: "Invalid invitation or request for this account.",
        401: "Sign in required.",
        403: "Invitation operation not authorized.",
        404: "Invitation not found or not authorized.",
        409: "Invitation operation not confirmed. Reload before retrying.",
        410: "This invitation has expired.",
        429: "Please wait before resending this invitation.",
    }
    if status in messages:
        return status, messages[status]
    return 503, "Invitation operation could not be confirmed. Reload before retrying."


class InvitationFailure(HTTPException):
    def __init__(self, status, detail, code=None):
        super().__init__(status, detail)
        self.code = code


@dataclass(frozen=True)
class IssuedInvitation:
    id: str
    workspace: str
    email: str
    role: str
    expires_at: str
    token: str = field(repr=False)

    def public_row(self):
        return {"id": self.id, "invited_email": self.email, "role": self.role,
                "expires_at": self.expires_at}


@dataclass(frozen=True)
class Delivery:
    origin: str
    mode: str
    key: str = field(repr=False)
    sender: str = ""


def invite_token(value):
    if not isinstance(value, str) or not re.fullmatch(r"[A-Za-z0-9_-]{32,512}", value):
        error(400, "Invalid invitation token")
    return value


def email_address(value):
    if not isinstance(value, str) or len(value) > 254:
        error(400, "Invalid email")
    value = value.strip().lower()
    if re.fullmatch(r"[^\s@]+@[^\s@]+\.[^\s@]+", value) is None:
        error(400, "Invalid email")
    return value


def workspace_uuid(value):
    try:
        if isinstance(value, str):
            return str(UUID(value))
    except ValueError:
        pass
    error(400, "Invalid invitation identity")


def new_credentials():
    token = secrets.token_urlsafe(32)
    return token, hashlib.sha256(token.encode()).hexdigest(), (datetime.now(UTC) + timedelta(days=7)).isoformat()


async def issue_invitation(api, caller, workspace, email, role):
    email = email_address(email)
    if role not in INVITE_ROLES:
        error(400, "Email and supported role required")
    token, digest, expiry = new_credentials()
    body = {"workspace_id": workspace, "invited_email": email, "role": role,
            "token_hash": digest, "expires_at": expiry, "invited_by": str(caller.user_id)}
    try:
        rows = await api.call(caller, "POST", "/rest/v1/invitations",
                              params={"select": "id,workspace_id,invited_email,role,status"},
                              body=body, extra_headers={"Prefer": "return=representation"})
    except AccountRejected as exc:
        if exc.status_code == 401:
            raise
        error(403, "Invitation not authorized or already pending")
    if (not isinstance(rows, list) or len(rows) != 1 or not isinstance(rows[0], dict)
            or any(rows[0].get(key) != body[key] for key in ("workspace_id", "invited_email", "role"))
            or rows[0].get("status") != "pending"):
        error(503, "Invitation creation not confirmed. Reload before retrying.")
    return IssuedInvitation(uuid_value(rows[0].get("id"), upstream=True), workspace, email, role, expiry, token)


async def rotate_invitation(api, caller, workspace, identifier):
    rows = await api.invitations(caller, workspace, identifier)
    if not rows:
        error(404, "Invitation not found or not authorized")
    invitation = rows[0]
    token, digest, expiry = new_credentials()
    try:
        result = await api.rpc(caller, "resend_workspace_invitation", {
            "p_invitation_id": identifier, "p_token_hash": digest, "p_expires_at": expiry})
    except AccountRejected as exc:
        if exc.cooldown or exc.status_code == 429:
            error(429, "Please wait before resending this invitation.")
        if exc.status_code == 401:
            raise
        error(403, "Invitation resend is not authorized or is no longer available.")
    if result is not True:
        error(409, "Invitation rotation not confirmed")
    return IssuedInvitation(identifier, workspace, email_address(invitation["invited_email"]),
                            invitation["role"], expiry, token)


async def revoke_invitation(api, caller, workspace, identifier, *, expiry=None):
    params = {"select": "id,status", "id": "eq." + identifier,
              "workspace_id": "eq." + workspace, "status": "eq.pending"}
    # A delivery failure must not revoke a concurrently rotated invitation.
    if expiry is not None:
        params["expires_at"] = "eq." + expiry
    try:
        rows = await api.call(caller, "PATCH", "/rest/v1/invitations", params=params,
                              body={"status": "revoked"}, extra_headers={"Prefer": "return=representation"})
    except AccountRejected as exc:
        if exc.status_code == 401:
            raise
        error(403, "Revocation denied by policy")
    expected = {"id": identifier, "status": "revoked"}
    if rows != [expected]:
        error(403, "Revocation denied by policy")
    return expected


async def respond_invitation(api, caller, token, operation):
    token = invite_token(token)
    if operation not in ("accept", "reject"):
        error()
    name = "accept_workspace_invitation" if operation == "accept" else "reject_workspace_invitation"
    try:
        result = await api.rpc(caller, name, {"invitation_token": token})
    except AccountRejected as exc:
        if operation == "accept" and exc.code == "PT409":
            raise InvitationFailure(409, MEMBERSHIP_EXISTS, "WORKSPACE_MEMBERSHIP_EXISTS") from None
        if exc.status_code == 401:
            raise
        error(403 if exc.status_code == 403 else 400,
              "Invitation is invalid or cannot be " + ("accepted" if operation == "accept" else "rejected") + " by this account.")
    if result is None:
        error(410, "This invitation has expired.")
    return uuid_value(result, upstream=True)


async def list_invitations(api, caller, workspace):
    fields = ("id", "invited_email", "role", "status", "expires_at", "created_at")
    try:
        rows = await api.call(caller, "GET", "/rest/v1/invitations", params={
            "select": "workspace_id," + ",".join(fields), "workspace_id": "eq." + workspace,
            "status": "eq.pending", "limit": "1000"}, limit=512 * 1024)
    except AccountRejected as exc:
        if exc.status_code == 401:
            raise
        error(403, "Invitation access denied")
    if not isinstance(rows, list) or len(rows) > 1000:
        error(502, "Invitation list unavailable")
    result = []
    seen = set()
    for row in rows:
        if (not isinstance(row, dict) or row.get("workspace_id") != workspace
                or row.get("role") not in INVITE_ROLES or row.get("status") != "pending"
                or not all(isinstance(row.get(key), str) for key in fields)):
            error(502, "Invitation list unavailable")
        identifier = uuid_value(row["id"], upstream=True)
        if identifier in seen:
            error(502, "Invitation list unavailable")
        seen.add(identifier)
        result.append({key: row[key] for key in fields})
    return result


def delivery_settings(supabase_origin):
    mode = os.getenv("PYTHON_INVITATION_EMAIL_MODE", "required")
    origin = os.getenv("PYTHON_INVITATION_APP_URL", "").rstrip("/")
    key = os.getenv("RESEND_API_KEY", "").strip()
    sender = os.getenv("INVITATION_FROM_EMAIL", "").strip()
    try:
        url = urlsplit(origin)
        _ = url.port
        valid = url.hostname and not (url.username or url.password or url.path or url.query or url.fragment)
        if mode == "required":
            valid = valid and url.scheme == "https"
        elif mode == "preview":
            local = {"localhost", "127.0.0.1", "::1"}
            database = urlsplit(supabase_origin)
            # The approved local TLS edge uses one explicit *.localhost
            # name. Preview still needs a loopback database and never sends
            # mail; a hosted database cannot expose invitation tokens here.
            local_browser = url.hostname in local or (
                url.scheme == "https" and url.hostname is not None
                and re.fullmatch(r"[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?[.]localhost", url.hostname) is not None
            )
            valid = (valid and url.scheme in {"http", "https"} and local_browser
                     and database.scheme == "http" and database.hostname in local)
        else:
            valid = False
    except ValueError:
        valid = False
    if not valid:
        error(503, "Invitation application URL and delivery mode must be configured.")
    if mode == "required" and not (key and sender):
        error(503, "Invitation email delivery is not configured.")
    return Delivery(origin, mode, key, sender)


async def deliver_invitation(api, caller, issued, delivery, *, resend):
    url = delivery.origin + "/invite/accept?" + urlencode({"token": issued.token})
    public = {"expiresAt": issued.expires_at} if resend else {"invitation": issued.public_row()}
    if delivery.mode == "preview":
        return (200 if resend else 201), {
            **public, "delivery": "not_configured", "developmentPreviewUrl": url,
            **({} if resend else {"provider": "none"})}
    try:
        rows = await api.call(caller, "GET", "/rest/v1/workspaces",
                              params={"select": "id,name", "id": "eq." + issued.workspace, "limit": "2"})
        name = (rows[0]["name"] if isinstance(rows, list) and len(rows) == 1
                and isinstance(rows[0], dict) and rows[0].get("id") == issued.workspace
                and isinstance(rows[0].get("name"), str) else "workspace")
    except HTTPException:
        name = "workspace"
    # The provider, URL and sender are configured server-side, never by the invitee.
    expiry = datetime.fromisoformat(issued.expires_at).strftime("%a, %d %b %Y %H:%M:%S GMT")
    html = ("<p>You have been invited to join <strong>" + escape(name) + "</strong> as "
            + escape(issued.role) + '.</p><p><a href="' + escape(url, quote=True)
            + '">Accept invitation</a></p><p>This link expires ' + escape(expiry) + ".</p>")
    sent = False
    try:
        async with httpx.AsyncClient(timeout=10, follow_redirects=False, trust_env=False) as client:
            async with client.stream("POST", "https://api.resend.com/emails",
                                     headers={"Authorization": "Bearer " + delivery.key},
                                     json={"from": delivery.sender, "to": [issued.email],
                                           "subject": "ThinkFrame: Invitation to " + name, "html": html}) as response:
                sent = response.is_success
    except (httpx.HTTPError, ValueError):
        pass
    if sent:
        return (200 if resend else 201), {
            **public, "delivery": "sent", **({} if resend else {"provider": "resend"})}
    # Never return a production invitation token. A failed/uncertain delivery
    # revokes only the issued revision, not a concurrent rotation.
    try:
        await revoke_invitation(api, caller, issued.workspace, issued.id, expiry=issued.expires_at)
    except HTTPException:
        error(500, "Invitation email delivery failed and invitation cleanup could not be confirmed.")
    error(502, "Invitation email delivery failed; invitation was revoked.")


async def invitation_command(api, caller, body, supabase_origin):
    operation = body.get("operation")
    fields = {
        "list": {"operation", "workspaceId"},
        "create": {"operation", "workspaceId", "email", "role"},
        "resend": {"operation", "workspaceId", "invitationId"},
        "revoke": {"operation", "workspaceId", "invitationId"},
        "accept": {"operation", "token"},
        "reject": {"operation", "token"},
    }
    if not isinstance(operation, str) or operation not in fields:
        error(400, "Invalid invitation operation")
    # Optional binding from the HTTPS web transport is a comparison only;
    # it never supplies or overrides the configured destination.
    origin_bound = operation in ("create", "resend") and "expectedOrigin" in body
    expected_fields = fields[operation] | ({"expectedOrigin"} if origin_bound else set())
    if set(body) != expected_fields:
        error(400, "Invalid invitation operation")
    if operation in ("accept", "reject"):
        workspace = await respond_invitation(api, caller, body["token"], operation)
        return 200, {"workspaceId": workspace, **({"rejected": True} if operation == "reject" else {})}
    workspace = workspace_uuid(body["workspaceId"])
    if operation == "list":
        return 200, {"invitations": await list_invitations(api, caller, workspace)}
    if operation == "revoke":
        return 200, {"invitation": await revoke_invitation(api, caller, workspace, workspace_uuid(body["invitationId"]))}
    delivery = delivery_settings(supabase_origin)
    if origin_bound and (delivery.mode != "required" or body["expectedOrigin"] != delivery.origin):
        error(503, "Invitation HTTPS origin does not match the configured delivery origin")
    if operation == "create":
        issued = await issue_invitation(api, caller, workspace, body["email"], body["role"])
    else:
        issued = await rotate_invitation(api, caller, workspace, workspace_uuid(body["invitationId"]))
    return await deliver_invitation(api, caller, issued, delivery, resend=operation == "resend")
