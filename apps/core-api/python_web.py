"""Independent Python web candidate. No private API mounting or legacy fallback."""

import asyncio
import hmac
import json
import os
from contextlib import asynccontextmanager
from html import escape
from urllib.parse import parse_qs, urlencode, urlsplit
from uuid import UUID

import httpx
from fastapi import FastAPI, HTTPException, Request
from fastapi.responses import FileResponse, HTMLResponse, RedirectResponse, Response, StreamingResponse
from starlette.middleware.trustedhost import TrustedHostMiddleware

from public_web import ASSETS, HEADERS, app as landing_app
from web_ai import install_ai_routes
from web_account import (INVITE_COOKIE, THEME_COOKIE, install_account_routes,
                         avatar_writes_available, own_avatar, profile_preferences, theme_css)
from web_auth import (CSRF_COOKIE, FLOW_COOKIE, FLOW_SECONDS, SESSION_COOKIE,
                      SESSION_SECONDS, Auth, SharedAuth, DistributedAuth, clear_cookie, https_enabled, local_origin,
                      random_id, set_cookie, valid_id, web_origin)

NAVIGATION = (
    ("Create", (("chat","New Chat"), ("","Dashboard"), ("projects","Projects"), ("library","Library"),
                ("chat-copies","Private chat copies"), ("models","Models"), ("compare","Compare"),
                ("local-ai","Local AI"), ("gemini-chat","Gemini chat"))),
    ("Automate", (("objectives","Objectives"), ("agents","Agents"), ("agent-teams","Agent teams"), ("workflows","Workflows"),
                  ("marketplace","Templates and marketplace"), ("approvals","Approvals"))),
    ("Explore", (("knowledge","Knowledge"), ("documents","Documents"), ("research","Research"),
                 ("coding","Coding"), ("data","Data"), ("creative","Creative"), ("media","Media"))),
    ("Workspace", (("workspaces","Workspaces"), ("team","Team"), ("integrations","Integrations"), ("activity","Activity"),
                   ("providers","Personal providers"), ("usage","Usage"))),
    ("Account", (("profile","Profile"), ("ai-settings","AI settings"),
                 ("account-settings","Account settings"), ("help","Help"))),
)
LINKS = tuple(("/app/" + slug if slug else "/app", title) for _, group in NAVIGATION for slug,title in group)
WEB_HEADERS = {**HEADERS, "Content-Security-Policy": HEADERS["Content-Security-Policy"].replace("form-action 'none'", "form-action 'self'; script-src 'self'; connect-src 'self'")}

# Native POST forms need their actual Origin; no-referrer makes it null.
# Allow referrers only within this origin, and only on form documents.
FORM_HEADERS = {**WEB_HEADERS, "Referrer-Policy": "same-origin"}


def continuation(value: str | None) -> str:
    return value if value in ({path for path, _ in LINKS} | {"/invite/accept","/app/training"}) else "/app"


def field(label: str, name: str, kind: str = "text", *, extra: str = "") -> str:
    return f'<label>{label}<input name="{name}" type="{kind}" required {extra}></label>'


def hidden(name: str, value: str) -> str:
    return f'<input type="hidden" name="{name}" value="{escape(value, quote=True)}">'


def form(action: str, csrf: str, fields: str, label: str) -> str:
    return f'<form class="web-form" method="post" action="{action}">{hidden("csrf", csrf)}{fields}<button class="button primary" type="submit">{label}</button></form>'


def csrf_value(request: Request) -> str:
    value = request.cookies.get(CSRF_COOKIE)
    return value if valid_id(value) else random_id()


def page(title: str, content: str, *, csrf: str | None = None, private=False, status=200) -> HTMLResponse:
    nav = ""
    if private:
        nav = '<a class="button primary" href="/app/chat">New Chat</a><details class="web-nav"><summary>Menu</summary><nav aria-label="Application navigation">'
        for category, group in NAVIGATION:
            nav += f'<section><strong>{category}</strong>'
            for slug,label in group:
                if slug != "chat":
                    path = "/app/" + slug if slug else "/app"
                    nav += f'<a href="{path}">{label}</a>'
            nav += '</section>'
        nav += '</nav>' + form("/auth/signout", csrf or "", "", "Sign out") + '</details>'
    script = '<script defer src="/assets/run-stream.js"></script>' if "data-run-stream=" in content and private else ""
    if private and ("data-import-document=" in content or "data-code-excerpt" in content):
        script += '<script defer src="/assets/import-document.js"></script>'
    if private and "data-comparison-ratings" in content:
        script += '<script defer src="/assets/comparison-ratings.js"></script>'
    if private and "data-media-upload=" in content:
        script += '<script defer src="/assets/media-upload.js"></script>'
    if private and "data-copy-upload" in content:
        script += '<script defer src="/assets/chat-copy.js"></script>'
    if private and "data-local-token-stream=" in content:
        script += '<script defer src="/assets/local-token-stream.js"></script>'
    response = HTMLResponse(f'''<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>{escape(title)} | ThinkFrame</title><link rel="icon" href="/brand/thinkframe.svg"><link rel="stylesheet" href="/assets/thinkframe-landing.css"><link rel="stylesheet" href="/assets/python-web.css">{script}</head><body><div class="frame"><header><a class="brand" href="/" aria-label="ThinkFrame home"><img src="/brand/thinkframe.svg" width="36" height="36" alt="">ThinkFrame</a>{nav}</header><main class="web-main"><h1>{escape(title)}</h1>{content}</main><footer>{'Python secure web' if https_enabled() else 'Python local preview'}</footer></div></body></html>''', status_code=status, headers=FORM_HEADERS if csrf else WEB_HEADERS)
    if csrf:
        set_cookie(response, CSRF_COOKIE, csrf, SESSION_SECONDS)
    return response


async def fields(request: Request, *, max_bytes: int = 16 * 1024) -> dict[str, str]:
    if request.headers.get("origin") != web_origin():
        raise HTTPException(403, "Invalid request origin")
    if request.headers.get("content-type", "").split(";", 1)[0].lower() != "application/x-www-form-urlencoded":
        raise HTTPException(415, "Expected form data")
    body = bytearray()
    async for chunk in request.stream():
        body.extend(chunk)
        if len(body) > max_bytes:
            raise HTTPException(413, "Form too large")
    try:
        values = parse_qs(body.decode("utf-8"), keep_blank_values=True, strict_parsing=True, max_num_fields=16, errors="strict")
    except (ValueError, UnicodeError):
        raise HTTPException(400, "Invalid form") from None
    if any(len(v) != 1 for v in values.values()):
        raise HTTPException(400, "Invalid form")
    result = {key: value[0] for key, value in values.items()}
    cookie, submitted = request.cookies.get(CSRF_COOKIE), result.pop("csrf", "")
    if not valid_id(cookie) or not valid_id(submitted) or not hmac.compare_digest(cookie or "", submitted):
        raise HTTPException(403, "Invalid form token")
    return result


def email_address(values: dict) -> str:
    email = values.get("email", "").strip().lower()
    if not 3 <= len(email) <= 254 or email.count("@") != 1 or any(c.isspace() for c in email):
        raise HTTPException(400, "Enter a valid email address")
    return email


def password(values: dict, *, new=False) -> str:
    value = values.get("password", "")
    if not (12 if new else 1) <= len(value) <= 1024 or (new and value != values.get("confirm")):
        raise HTTPException(400, "Invalid password or confirmation")
    return value


def redirect(path: str, status=303) -> RedirectResponse:
    return RedirectResponse(path, status_code=status, headers=WEB_HEADERS)


async def session_response(request: Request, auth: Auth, identifier: str, path: str) -> RedirectResponse:
    await auth.drop_session_async(request.cookies.get(SESSION_COOKIE, ""))
    response = redirect(path)
    set_cookie(response, SESSION_COOKIE, identifier, SESSION_SECONDS)
    set_cookie(response, CSRF_COOKIE, random_id(), SESSION_SECONDS)
    clear_cookie(response, FLOW_COOKIE)
    return response


async def core(transport, session, method: str, path: str, body=None, *, array=False) -> dict | list:
    origin = local_origin(os.getenv("PYTHON_WEB_CORE_URL", "http://127.0.0.1:8000"))
    graph_review = (path in ('/v1/intelligence/routes', '/v1/local/routes')
                    and isinstance(body, dict) and bool(body.get('graph_node'))
                    and body.get('operation') in ('preview', 'submit'))
    response_ceiling = (2 * 1024 * 1024 if path == '/v1/workflows' and isinstance(body, dict)
                        and body.get('operation') in ('caption_revisions', 'caption_regeneration') else 1024 * 1024)
    if path == "/v1/chat/copies" and method == "POST" and isinstance(body,dict) and body.get("action") == "read":
        response_ceiling = 1408000
    semantic_timeout = None
    if method == 'POST' and isinstance(body, dict):
        if (path in ('/v1/local/runs', '/internal/local/command')
                and body.get('operation') == 'submit' and body.get('use_documents') is True):
            semantic_timeout = 100
        elif (path == '/v1/intelligence/objectives' and body.get('operation') == 'source_options'
              and isinstance(body.get('discovery'), dict) and body['discovery'].get('confirmed') is True
              and body['discovery'].get('method') in ('vector', 'hybrid')):
            semantic_timeout = 80
        elif (path == '/v1/knowledge' and body.get('operation') == 'search'
                and body.get('method') in ('vector', 'hybrid')):
            semantic_timeout = 80
        elif (path == '/v1/gemini/chats' and body.get('operation') in ('context_preview', 'context_submit')
                and body.get('method') == 'vector' and isinstance(body.get('document_query'), str)
                and body['document_query'].strip()):
            semantic_timeout = 80
    timeout = (semantic_timeout if semantic_timeout is not None else 50 if graph_review else
               25 if path in ('/v1/autonomous/model-route', '/v1/autonomous/model-dispatch') else
               130 if path == '/internal/local/command' else
               65 if path in ('/internal/invitations', '/internal/profile/avatar') else
               125 if path == '/v1/local/context-chat' else
               75 if path in ("/v1/local/chat", "/v1/providers/chat") else
               20 if path.endswith('/gemini-connection') or path in ('/v1/github-profile','/v1/orcid-profile') else 12)
    try:
        async with asyncio.timeout(semantic_timeout), httpx.AsyncClient(
                base_url=origin, transport=transport, follow_redirects=False, timeout=timeout, trust_env=False) as client:
            headers = {"Authorization": "Bearer " + session.access}
            if isinstance(body, bytes):
                if path != '/internal/profile/avatar' or method != 'POST':
                    raise HTTPException(400, 'Invalid core transport')
                headers["Content-Type"] = "application/octet-stream"
                payload = {"content": body}
            else:
                payload = {"json": body}
            async with client.stream(method, path, headers=headers, **payload) as response:
                if path == '/internal/invitations' and not response.is_success:
                    from invitation_service import public_invitation_failure
                    error_data = bytearray()
                    async for chunk in response.aiter_bytes():
                        if len(error_data) + len(chunk) > 4096:
                            error_data.clear()
                            break
                        error_data.extend(chunk)
                    try:
                        payload = json.loads(error_data)
                    except (ValueError, UnicodeError, RecursionError):
                        payload = {}
                    status, detail = public_invitation_failure(response.status_code, payload)
                    raise HTTPException(status, detail)
                if path == '/internal/profile/avatar' and not response.is_success:
                    from account_data import public_avatar_failure
                    failure = bytearray()
                    async for chunk in response.aiter_bytes():
                        if len(failure) + len(chunk) > 4096:
                            failure.clear()
                            break
                        failure.extend(chunk)
                    try:
                        value = json.loads(failure)
                    except (ValueError, UnicodeError, RecursionError):
                        value = {}
                    status, detail = public_avatar_failure(response.status_code, value)
                    raise HTTPException(status, detail)
                if response.status_code in (400, 401, 403, 404, 409, 429):
                    raise HTTPException(response.status_code, "Core request rejected")
                if not response.is_success:
                    raise HTTPException(503, "Core unavailable" if method == "GET" else "Mutation outcome unknown. Reload before retrying.")
                data = bytearray()
                async for chunk in response.aiter_bytes():
                    data.extend(chunk)
                    if len(data) > response_ceiling:
                        raise HTTPException(502, "Core response too large")
        result = json.loads(data)
        if not isinstance(result, list if array else dict):
            raise ValueError("unexpected response shape")
        return result
    except (ValueError, UnicodeError, httpx.HTTPError, TimeoutError):
        raise HTTPException(503, "Core unavailable" if method == "GET" else "Mutation outcome unknown. Reload before retrying.") from None


ROLES = ("owner", "admin", "manager", "member", "viewer")
ADMIN_ROLES = ("owner", "admin")


def identifier(value: object) -> UUID:
    try:
        if isinstance(value, str) and str(UUID(value)) == value:
            return UUID(value)
    except ValueError:
        pass
    raise HTTPException(502, "Invalid core workspace response")


def membership_rows(data: dict) -> dict:
    records = data.get("workspaces")
    if not isinstance(records, list) or len(records) > 1000:
        raise HTTPException(502, "Invalid core workspace response")
    result = {}
    seen = set()
    for row in records:
        if not isinstance(row, dict) or row.get("role") not in ROLES or row.get("status") != "active":
            raise HTTPException(502, "Invalid core workspace response")
        key = identifier(row.get("workspace_id"))
        if key in seen:
            raise HTTPException(502, "Duplicate workspace membership")
        seen.add(key)
        workspace = row.get("workspaces")
        if workspace is None:
            continue
        if (not isinstance(workspace, dict) or identifier(workspace.get("id")) != key
                or workspace.get("kind") not in ("personal", "organization")
                or not isinstance(workspace.get("name"), str)):
            raise HTTPException(502, "Invalid core workspace response")
        result[key] = row
    return result


def text_input(label: str, name: str, value: str, limit: int) -> str:
    return field(label, name, extra=f'maxlength="{limit}" value="{escape(value, quote=True)}"')


def submitted_uuid(value: str) -> UUID:
    try:
        result = UUID(value)
        if str(result) == value:
            return result
    except ValueError:
        pass
    raise HTTPException(400, "Invalid identifier")


def create_app(auth_transport=None, core_transport=None) -> FastAPI:
    if os.getenv("PYTHON_WEB_SESSION_POSTGRES_DSN"):
        auth = DistributedAuth(auth_transport)
    elif os.getenv("PYTHON_WEB_SESSION_SHARED_DB"):
        auth = SharedAuth(auth_transport)
    else:
        auth = Auth(auth_transport)

    @asynccontextmanager
    async def lifespan(_app):
        await auth.open_store_async()
        try:
            yield
        finally:
            await auth.close_store_async()

    app = FastAPI(openapi_url=None, docs_url=None, redoc_url=None, lifespan=lifespan)
    hosts = [urlsplit(web_origin()).hostname] if https_enabled() else ["127.0.0.1", "localhost"]
    app.add_middleware(TrustedHostMiddleware, allowed_hosts=hosts, www_redirect=False)
    app.state.auth = auth

    async def visible(session):
        return membership_rows(await core(core_transport, session, "GET", "/v1/workspaces"))

    async def scoped(session, workspace_id, *, admin=False):
        row = (await visible(session)).get(workspace_id)
        if row is None:
            raise HTTPException(404, "Workspace not found")
        if admin and row["role"] not in ADMIN_ROLES:
            raise HTTPException(403, "Workspace administrator required")
        return row

    async def details(session, workspace_id, row):
        data = await core(core_transport, session, "GET", f"/v1/workspaces/{workspace_id}")
        workspace, organization = data.get("workspace"), data.get("organization")
        if (not isinstance(workspace, dict) or identifier(workspace.get("id")) != workspace_id
                or workspace.get("kind") != row["workspaces"]["kind"]
                or not isinstance(workspace.get("name"), str)):
            raise HTTPException(502, "Invalid workspace details")
        if workspace["kind"] == "organization":
            if (not isinstance(organization, dict) or not isinstance(organization.get("name"), str)
                    or not isinstance(organization.get("slug"), str)
                    or identifier(organization.get("id")) != identifier(workspace.get("organization_id"))
                    or organization["id"] != row["workspaces"].get("organization_id")):
                raise HTTPException(502, "Invalid organization details")
        elif organization is not None or workspace.get("organization_id") is not None:
            raise HTTPException(502, "Invalid personal workspace details")
        return workspace, organization

    async def team_members(session, workspace_id):
        data = await core(core_transport, session, "GET", f"/v1/workspaces/{workspace_id}/members")
        rows = data.get("members")
        if not isinstance(rows, list) or len(rows) > 1000:
            raise HTTPException(502, "Invalid team response")
        result = {}
        for row in rows:
            if (not isinstance(row, dict) or row.get("role") not in ROLES
                    or row.get("status") not in ("active", "pending", "suspended", "revoked")):
                raise HTTPException(502, "Invalid team response")
            user = identifier(row.get("user_id"))
            if user in result:
                raise HTTPException(502, "Duplicate team member")
            result[user] = row
        return result

    @app.middleware("http")
    async def security(request: Request, call_next):
        # Check the actual ASGI transport scheme and exact configured host.
        # Run the TLS listener with --no-proxy-headers, never trust a forwarded
        # protocol or forwarded host to turn plaintext into secure sessions.
        origin = urlsplit(web_origin())
        if (request.headers.get("host") != origin.netloc
                or request.scope.get("scheme") != origin.scheme):
            return Response(status_code=400, headers=WEB_HEADERS)
        response = await call_next(request)
        # Form documents opt into same-origin; callbacks and redirects retain no-referrer.
        headers = FORM_HEADERS if response.headers.get("referrer-policy") == "same-origin" else WEB_HEADERS
        response.headers.update(headers)
        if response.headers.get("Content-Disposition","").startswith("attachment;"):
            response.headers["Content-Security-Policy"] = "default-src 'none'; sandbox"
            response.headers["Cache-Control"] = "private, no-store"
        if https_enabled():
            response.headers["Strict-Transport-Security"] = "max-age=31536000"
        return response

    @app.exception_handler(HTTPException)
    async def problem(request: Request, exc: HTTPException):
        if exc.status_code == 401 and request.method == "GET" and request.url.path.startswith("/app"):
            return redirect("/login?" + urlencode({"next": continuation(request.url.path)}))
        return page("Request not completed", f'<p role="alert">{escape(str(exc.detail))}</p><a href="/login">Sign in</a>', status=exc.status_code)

    @app.get("/health")
    async def health():
        return {"status": "ok", "service": "python-web-preview"}

    @app.get("/assets/chat-copy.js")
    async def chat_copy_script():
        return FileResponse(ASSETS / "chat-copy.js",media_type="text/javascript")

    @app.get("/assets/import-document.js")
    async def import_document_script():
        return FileResponse(ASSETS / "import-document.js",media_type="text/javascript")

    @app.get("/assets/comparison-ratings.js")
    async def comparison_ratings_script():
        return FileResponse(ASSETS / "comparison-ratings.js",media_type="text/javascript")

    @app.get("/assets/media-upload.js")
    async def media_upload_script():
        return FileResponse(ASSETS / "media-upload.js",media_type="text/javascript")

    @app.get("/assets/run-stream.js")
    async def run_stream_script():
        return FileResponse(ASSETS / "run-stream.js", media_type="text/javascript")

    @app.get("/assets/local-token-stream.js")
    async def local_token_script():
        return FileResponse(ASSETS / "local-token-stream.js", media_type="text/javascript")

    @app.get("/assets/python-web.css")
    async def web_css(request: Request):
        return Response(".provider-answers{display:grid;grid-template-columns:repeat(auto-fit,minmax(min(100%,300px),1fr));gap:1rem}.provider-answers section{min-width:0;overflow-wrap:anywhere}.provider-answers pre{white-space:pre-wrap}header:has(.web-nav){flex-wrap:wrap;height:auto;gap:.75rem}.web-nav summary{cursor:pointer}.web-nav[open]{width:100%}.web-nav nav{display:grid;grid-template-columns:repeat(auto-fit,minmax(9rem,1fr));gap:1rem;padding-block:1rem}.web-nav section{display:grid;align-content:start;gap:.6rem}.web-nav a{color:inherit}.web-main{text-align:left;max-width:52rem;justify-content:flex-start}.web-main h1{font-size:2rem}.web-form{display:grid;gap:.8rem;max-width:30rem;margin:1rem 0}.web-form label{display:grid;gap:.3rem}.web-form input,.web-form select,.web-form textarea{font:inherit;padding:.65rem;background:var(--surface);color:var(--fg);border:1px solid var(--border);border-radius:.5rem}.web-form button{font:inherit;cursor:pointer}.web-main a{text-decoration:underline}.web-main li{margin:.5rem 0;overflow-wrap:anywhere}.web-main pre{white-space:pre-wrap;overflow-wrap:anywhere}" + theme_css(request.cookies.get(THEME_COOKIE)), media_type="text/css")

    @app.get("/login")
    async def login_page(request: Request):
        csrf = csrf_value(request)
        destination = continuation(request.query_params.get("next"))
        inputs = hidden("next", destination) + field("Email", "email", "email", extra='autocomplete="email"') + field("Password", "password", "password", extra='autocomplete="current-password"')
        return page("Sign in", form("/login", csrf, inputs, "Sign in") + '<p><a href="/signup">Create account</a> · <a href="/forgot-password">Forgot password?</a> · <a href="/auth/resend">Resend verification email</a></p>', csrf=csrf)

    @app.post("/login")
    async def login(request: Request):
        values = await fields(request)
        data = await auth.call("POST", "/token", params={"grant_type": "password"}, body={"email": email_address(values), "password": password(values)})
        identifier = await auth.start(data)
        return await session_response(request, auth, identifier, continuation(values.get("next")))

    @app.get("/signup")
    async def signup_page(request: Request):
        csrf = csrf_value(request)
        inputs = field("Full name", "name", extra='minlength="2" maxlength="120"') + field("Email", "email", "email") + field("Password", "password", "password", extra='minlength="12" autocomplete="new-password"') + field("Confirm password", "confirm", "password", extra='autocomplete="new-password"')
        return page("Create your account", form("/signup", csrf, inputs, "Create account") + '<p><a href="/login">Sign in</a></p>', csrf=csrf)

    @app.post("/signup")
    async def signup(request: Request):
        values = await fields(request)
        name = values.get("name", "").strip()
        if not 2 <= len(name) <= 120:
            raise HTTPException(400, "Enter your full name")
        email, secret = email_address(values), password(values, new=True)
        identifier, challenge = await auth.begin_flow_async(False)
        try:
            data = await auth.call("POST", "/signup", params={"redirect_to": web_origin() + "/auth/callback"}, body={"email": email, "password": secret, "data": {"display_name": name}, **challenge})
            if data.get("access_token"):
                session = await auth.start(data)
                await auth.drop_flow_async(identifier)
                return await session_response(request, auth, session, "/invite/accept" if request.cookies.get(INVITE_COOKIE) and os.getenv("PYTHON_WEB_INVITATIONS_ENABLED") == "true" else "/app")
        except HTTPException:
            await auth.drop_flow_async(identifier)
            raise
        response = page("Check your email", '<p>Check your inbox for a verification link. Open it in this browser.</p><p><a href="/auth/resend">Request another verification email</a></p>')
        set_cookie(response, FLOW_COOKIE, identifier, FLOW_SECONDS)
        return response

    @app.get("/auth/resend")
    async def resend_page(request: Request):
        csrf = csrf_value(request)
        return page("Resend verification email", form("/auth/resend", csrf,
            field("Email", "email", "email", extra='autocomplete="email"'),
            "Request verification email") + '<p><a href="/login">Return to sign in</a></p>', csrf=csrf)

    @app.post("/auth/resend")
    async def resend(request: Request):
        values = await fields(request)
        email = email_address(values)
        identifier, challenge = await auth.begin_flow_async(False)
        try:
            # Use a fresh, one-time verifier for the new email. Do not fall
            # back to an implicit token-bearing redirect if PKCE is rejected.
            await auth.call("POST", "/resend",
                params={"redirect_to": web_origin() + "/auth/callback"},
                body={"type": "signup", "email": email, **challenge})
        except HTTPException as exc:
            if exc.status_code != 401:
                await auth.drop_flow_async(identifier)
                raise
            # Same public result for an unavailable or unknown address.
        previous = request.cookies.get(FLOW_COOKIE, "")
        if valid_id(previous) and previous != identifier:
            await auth.drop_flow_async(previous)
        response = page("Check your email",
            '<p>If a verification email is available for this address, a new link has been requested. Open it in this browser.</p>'
            '<p><a href="/login">Return to sign in</a></p>')
        set_cookie(response, FLOW_COOKIE, identifier, FLOW_SECONDS)
        return response

    @app.get("/forgot-password")
    async def forgot_page(request: Request):
        csrf = csrf_value(request)
        return page("Reset password", form("/forgot-password", csrf, field("Email", "email", "email"), "Send recovery email"), csrf=csrf)

    @app.post("/forgot-password")
    async def forgot(request: Request):
        values = await fields(request)
        email = email_address(values)
        identifier, challenge = await auth.begin_flow_async(True)
        try:
            await auth.call("POST", "/recover", params={"redirect_to": web_origin() + "/auth/callback"}, body={"email": email, **challenge})
        except HTTPException as exc:
            if exc.status_code != 401:
                await auth.drop_flow_async(identifier)
                raise
        response = page("Check your email", "<p>If the account exists, a recovery email has been requested. Open the link in this browser.</p>")
        set_cookie(response, FLOW_COOKIE, identifier, FLOW_SECONDS)
        return response

    @app.get("/auth/callback")
    async def callback(request: Request):
        identifier, recovery = await auth.exchange(request, request.query_params.get("code", ""))
        return await session_response(request, auth, identifier, "/reset-password" if recovery else "/invite/accept" if request.cookies.get(INVITE_COOKIE) and os.getenv("PYTHON_WEB_INVITATIONS_ENABLED") == "true" else "/app")

    @app.get("/reset-password")
    async def reset_page(request: Request):
        await auth.current(request, recovery=True)
        csrf = csrf_value(request)
        inputs = field("Password", "password", "password", extra='minlength="12" autocomplete="new-password"') + field("Confirm password", "confirm", "password")
        return page("New password", form("/reset-password", csrf, inputs, "Update password"), csrf=csrf)

    @app.post("/reset-password")
    async def reset(request: Request):
        values = await fields(request)
        session = await auth.current(request, recovery=True)
        await auth.call("PUT", "/user", bearer=session.access, body={"password": password(values, new=True)})
        await auth.drop_session_async(request.cookies.get(SESSION_COOKIE, ""))
        response = page("Password updated", '<p>Sign in with your new password.</p><a href="/login">Sign in</a>')
        clear_cookie(response, SESSION_COOKIE)
        return response

    @app.post("/auth/signout")
    async def signout(request: Request):
        await fields(request)
        session = await auth.drop_session_async(request.cookies.get(SESSION_COOKIE, ""))
        response = redirect("/login")
        if session:
            try:
                await auth.call("POST", "/logout", bearer=session.access, params={"scope": "local"})
            except HTTPException:
                response = page("Signed out locally", "<p>Remote sign-out could not be confirmed.</p>")
        for name in (SESSION_COOKIE, CSRF_COOKIE, FLOW_COOKIE):
            clear_cookie(response, name)
        return response

    @app.get("/app")
    async def dashboard(request: Request):
        session = await auth.current(request)
        rows = await visible(session)
        previous = session.active_workspace
        selected = previous if previous in rows else next(iter(rows), None)
        await auth.select_workspace_async(session, selected)
        query = "?" + urlencode({"workspace_id": str(selected)}) if selected else ""
        data = await core(core_transport, session, "GET", "/v1/dashboard/summary" + query)
        workspace = data.get("workspace")
        if ((selected is None and workspace is not None)
                or (selected is not None and (not isinstance(workspace, dict)
                    or identifier(workspace.get("id")) != selected))):
            raise HTTPException(502, "Invalid dashboard workspace response")
        name = workspace["name"] if workspace else "No active workspace"
        count = data.get("visible_workspace_count", 0)
        csrf = csrf_value(request)
        content = f'<p>Active workspace: {escape(str(name))}</p><p>Visible workspaces: {escape(str(count))}</p>'
        if previous is not None and previous not in rows:
            content += '<p role="status">The previously selected workspace is no longer available.</p>'
        if rows:
            options = "".join(f'<option value="{key}"{" selected" if key == selected else ""}>{escape(row["workspaces"]["name"])}</option>' for key, row in rows.items())
            content += form("/app/workspaces/active", csrf, '<label>Active workspace<select name="workspace_id" required>' + options + '</select></label>', "Switch workspace")
        if data.get("active_member_count") is not None:
            content += f'<p>Active members: {escape(str(data["active_member_count"]))}</p>'
        return page("Dashboard", content, csrf=csrf, private=True)

    @app.post("/app/workspaces/active")
    async def switch_workspace(request: Request):
        values = await fields(request)
        session = await auth.current(request)
        selected = submitted_uuid(values.get("workspace_id", ""))
        await scoped(session, selected)
        await auth.select_workspace_async(session, selected)
        return redirect("/app")

    @app.get("/app/profile")
    async def profile(request: Request):
        session = await auth.current(request)
        data = await core(core_transport, session, "GET", "/v1/profile")
        profile_data = data.get("profile") or {}
        name = profile_data.get("display_name") or ""
        csrf = csrf_value(request)
        inputs = field("Display name", "display_name", extra='maxlength="120" value="' + escape(str(name), quote=True) + '"')
        preferences = json.dumps(profile_data.get("preferences") or {}, ensure_ascii=False, indent=2)
        inputs += '<label>Preferences JSON<textarea name="preferences" rows="8">' + escape(preferences) + '</textarea></label>'
        content = form("/app/profile", csrf, inputs, "Save profile")
        content += '<h2>Avatar</h2>'
        if own_avatar(session.user_id, profile_data.get("avatar_path")):
            content += '<img src="/app/profile/avatar" alt="Current avatar" width="96" height="96">'
            if avatar_writes_available():
                content += form("/app/profile/avatar/remove", csrf, '<label><input type="checkbox" name="confirm" value="yes" required>Confirm removal</label>', "Remove avatar")
        elif profile_data.get("avatar_path"):
            content += '<p>Existing avatar path needs reconciliation.</p>'
        if avatar_writes_available():
            content += '<form class="web-form" action="/app/profile/avatar" method="post" enctype="multipart/form-data">' + hidden("csrf", csrf) + '<label>PNG, JPEG or WebP (2 MiB maximum)<input name="avatar" type="file" accept="image/png,image/jpeg,image/webp" required></label><button type="submit">Upload avatar</button></form>'
        else:
            content += '<p role="status">Avatar changes are disabled by the current write configuration.</p>'
        return page("Profile", content, csrf=csrf, private=True)

    @app.post("/app/profile")
    async def save_profile(request: Request):
        values = await fields(request, max_bytes=64 * 1024)
        session = await auth.current(request)
        name = values.get("display_name", "").strip()
        if not 1 <= len(name) <= 120:
            raise HTTPException(400, "Enter a display name")
        if set(values) - {"display_name", "preferences"}:
            raise HTTPException(400, "Invalid profile fields")
        body = {"display_name": name}
        if "preferences" in values:
            body["preferences"] = profile_preferences(values["preferences"])
        await core(core_transport, session, "PATCH", "/v1/profile", body)
        return redirect("/app/profile")

    @app.get("/app/workspaces")
    async def workspaces(request: Request):
        session = await auth.current(request)
        rows = []
        for key, membership in (await visible(session)).items():
            workspace = membership["workspaces"]
            rows.append(f'<li><a href="/app/workspaces/{key}">{escape(workspace["name"])}</a> · {escape(membership["role"])}</li>')
        csrf = csrf_value(request)
        inputs = field("Organization name", "name") + field("Organization slug", "slug") + field("Workspace name", "workspaceName")
        return page("Workspaces", '<ul>' + "".join(rows) + '</ul>' + form("/app/workspaces", csrf, inputs, "Create organization workspace"), csrf=csrf, private=True)

    @app.post("/app/workspaces")
    async def create_workspace(request: Request):
        values = await fields(request)
        session = await auth.current(request)
        body = {key: values.get(key, "").strip() for key in ("name", "slug", "workspaceName")}
        await core(core_transport, session, "POST", "/v1/workspaces", body)
        return redirect("/app/workspaces")

    @app.get("/app/workspaces/{workspace_id}")
    async def workspace(request: Request, workspace_id: UUID):
        session = await auth.current(request)
        row = await scoped(session, workspace_id)
        workspace, organization = await details(session, workspace_id, row)
        content = f'<p>Type: {escape(workspace["kind"])}</p><p>Your role: {escape(row["role"])}</p>'
        if organization:
            content += f'<p>Organization: {escape(organization["name"])}</p>'
        if row["role"] in ADMIN_ROLES:
            content += f'<p><a href="/app/workspaces/{workspace_id}/settings">Workspace settings</a> · <a href="/app/workspaces/{workspace_id}/team">Manage team</a></p>'
        if organization and row["role"] in ADMIN_ROLES and os.getenv("PYTHON_WEB_INVITATIONS_ENABLED") == "true":
            content += f'<p><a href="/app/workspaces/{workspace_id}/invitations">Manage invitations</a></p>'
        return page(workspace["name"], content + '<a href="/app/workspaces">Back to workspaces</a>', csrf=csrf_value(request), private=True)

    @app.get("/app/workspaces/{workspace_id}/settings")
    async def workspace_settings(request: Request, workspace_id: UUID):
        session = await auth.current(request)
        row = await scoped(session, workspace_id, admin=True)
        workspace, organization = await details(session, workspace_id, row)
        csrf = csrf_value(request)
        inputs = text_input("Workspace name", "workspaceName", workspace["name"], 120)
        if organization:
            inputs += text_input("Organization name", "organizationName", organization["name"], 120)
            inputs += text_input("Organization slug", "organizationSlug", organization["slug"], 80)
        return page("Workspace settings", form(f"/app/workspaces/{workspace_id}/settings", csrf, inputs, "Save settings"), csrf=csrf, private=True)

    @app.post("/app/workspaces/{workspace_id}/settings")
    async def update_settings(request: Request, workspace_id: UUID):
        values = await fields(request)
        session = await auth.current(request)
        row = await scoped(session, workspace_id, admin=True)
        keys = ("workspaceName", "organizationName", "organizationSlug") if row["workspaces"]["kind"] == "organization" else ("workspaceName",)
        if set(values) != set(keys) or any(not 1 <= len(values[key].strip()) <= 120 for key in keys):
            raise HTTPException(400, "Invalid workspace settings")
        result = await core(core_transport, session, "PATCH", f"/v1/workspaces/{workspace_id}", {key: values[key].strip() for key in keys})
        if identifier(result.get("workspaceId")) != workspace_id:
            raise HTTPException(502, "Mutation outcome unknown. Reload before retrying.")
        return redirect(f"/app/workspaces/{workspace_id}/settings")

    @app.get("/app/workspaces/{workspace_id}/team")
    async def team(request: Request, workspace_id: UUID):
        session = await auth.current(request)
        await scoped(session, workspace_id, admin=True)
        members = await team_members(session, workspace_id)
        csrf = csrf_value(request)
        rows = []
        for user, member in members.items():
            role = member["role"]
            content = f'<p>{user} · {escape(role)} · {escape(member["status"])}</p>'
            if role != "owner" and user != session.user_id and member["status"] == "active":
                options = "".join(f'<option value="{r}"{" selected" if r == role else ""}>{r}</option>' for r in ROLES if r != "owner")
                inputs = hidden("userId", str(user)) + '<label>Member role<select name="role" required>' + options + '</select></label>'
                content += form(f"/app/workspaces/{workspace_id}/team/role", csrf, inputs, "Update role")
                inputs = hidden("userId", str(user)) + '<label><input type="checkbox" name="confirm" value="yes" required>Confirm member removal</label>'
                content += form(f"/app/workspaces/{workspace_id}/team/remove", csrf, inputs, "Remove member")
            rows.append('<li>' + content + '</li>')
        return page("Workspace team", '<ul>' + "".join(rows) + '</ul>', csrf=csrf, private=True)

    @app.post("/app/workspaces/{workspace_id}/team/{action}")
    async def update_team(request: Request, workspace_id: UUID, action: str):
        values = await fields(request)
        session = await auth.current(request)
        await scoped(session, workspace_id, admin=True)
        target = submitted_uuid(values.get("userId", ""))
        member = (await team_members(session, workspace_id)).get(target)
        if target == session.user_id or not member or member["role"] == "owner" or member["status"] != "active":
            raise HTTPException(403, "Member change not allowed")
        path = f"/v1/workspaces/{workspace_id}/members"
        if action == "role" and set(values) == {"userId", "role"} and values["role"] in ROLES[1:]:
            result = await core(core_transport, session, "PATCH", path, {"userId": str(target), "role": values["role"]})
            updated = result.get("member")
            if (not isinstance(updated, dict) or identifier(updated.get("user_id")) != target
                    or identifier(updated.get("workspace_id")) != workspace_id or updated.get("role") != values["role"]):
                raise HTTPException(502, "Mutation outcome unknown. Reload before retrying.")
        elif action == "remove" and set(values) == {"userId", "confirm"} and values["confirm"] == "yes":
            result = await core(core_transport, session, "DELETE", path, {"userId": str(target)})
            if result.get("ok") is not True:
                raise HTTPException(502, "Mutation outcome unknown. Reload before retrying.")
        else:
            raise HTTPException(400, "Invalid member change")
        return redirect(f"/app/workspaces/{workspace_id}/team")

    async def invoke(session, method, path, body=None, *, array=False):
        return await core(core_transport, session, method, path, body, array=array)

    async def invoke_local_stream(request, session, body):
        origin=local_origin(os.getenv("PYTHON_WEB_CORE_URL","http://127.0.0.1:8000"))
        async def events():
            try:
                async with asyncio.timeout(82),httpx.AsyncClient(base_url=origin,transport=core_transport,
                    trust_env=False,follow_redirects=False,timeout=80) as upstream:
                    async with upstream.stream("POST","/v1/local/chat-stream",json=body,headers={
                        "Authorization":"Bearer "+session.access,"Accept":"text/event-stream","Accept-Encoding":"identity",
                    }) as response:
                        if (response.status_code!=200 or response.headers.get("content-encoding","identity")!="identity"
                            or response.headers.get("content-type","").split(";",1)[0]!="text/event-stream"):
                            raise ValueError("Local stream unavailable")
                        total=0
                        async for chunk in response.aiter_raw():
                            if await request.is_disconnected():
                                return
                            total+=len(chunk)
                            if total>1024*1024:
                                raise ValueError("Local stream exceeds bound")
                            yield chunk
            except (TimeoutError,httpx.HTTPError,ValueError):
                # A truncated response never becomes a completed result. Do
                # not start another local generation or return raw diagnostics.
                return
        return StreamingResponse(events(),media_type="text/event-stream",headers={
            "Cache-Control":"no-store, no-transform","X-Accel-Buffering":"no","X-Content-Type-Options":"nosniff",
        })

    install_account_routes(app, auth, visible, auth_transport, render=page, form=form, hidden=hidden,
                           csrf_value=csrf_value, read_form=fields, redirect=redirect, invoke=invoke, session_response=session_response)
    install_ai_routes(app, auth, invoke, visible, render=page, form=form, hidden=hidden,
                      csrf_value=csrf_value, read_form=fields, redirect=redirect,invoke_local_stream=invoke_local_stream,storage_transport=auth_transport)
    app.mount("/", landing_app)
    return app


app = create_app()
