"""Caller-scoped account, invitation and avatar parity for the loopback web.

No service-role key or arbitrary upstream endpoint is accepted. Supabase
RLS and the existing lifecycle RPCs remain authoritative. Invitations in
local mode use manual links; explicit HTTPS mode requires the shared email delivery service.
Avatar lifecycle operations use the shared Python account data service.
"""

import base64
import hmac
import json
import os
from email import policy
from email.parser import BytesParser
from html import escape
from urllib.parse import urlencode
from uuid import UUID

from fastapi import HTTPException, Request
from fastapi.responses import Response

from account_data import (AccountData, INVITE_ROLES, MAX_IMAGE, avatar_format,
                          detach_avatar, error, own_avatar, publish_avatar, uuid_value)
from invitation_service import (invite_token, issue_invitation,
                                respond_invitation as respond_to_invitation,
                                revoke_invitation, rotate_invitation)
from web_auth import (CSRF_COOKIE, clear_cookie, https_enabled, public_key,
                      set_cookie, supabase_origin, valid_id, web_origin)

def core_avatar_writes():
    return (os.getenv("PYTHON_CORE_WRITES_ENABLED") == "true"
            and os.getenv("PYTHON_AVATAR_MUTATIONS_ENABLED") == "true")


def avatar_writes_available():
    # Preserve the original local preview behavior. Hosted writes must
    # use the private core's explicit write gates.
    return not https_enabled() or core_avatar_writes()


INVITE_COOKIE = "tf-preview-invitation"
THEME_COOKIE = "tf-preview-theme"
THEMES = ("system", "light", "dark")


def e(value):
    return escape(str(value), quote=True)


def link(path, label):
    return f'<a href="{e(path)}">{e(label)}</a>'


def select(label, name, options, selected=None):
    return f'<label>{e(label)}<select name="{name}" required>' + ''.join(f'<option value="{e(option)}"{" selected" if option == selected else ""}>{e(option)}</option>' for option in options) + '</select></label>'


def profile_preferences(value):
    if not isinstance(value, str) or len(value.encode('utf-8')) > 16384:
        error(400, "Preferences must be a JSON object of at most 16 KiB")
    def object_pairs(pairs):
        result = {}
        for key, item in pairs:
            if key in result:
                raise ValueError('Duplicate key')
            result[key] = item
        return result
    def reject_constant(_):
        raise ValueError('Invalid constant')
    try:
        result = json.loads(value, object_pairs_hook=object_pairs, parse_constant=reject_constant)
        if not isinstance(result, dict):
            raise ValueError('Expected object')
        json.dumps(result, allow_nan=False, ensure_ascii=False).encode('utf-8')
        return result
    except (ValueError, UnicodeError, RecursionError):
        error(400, "Preferences must be a valid JSON object")


async def avatar_form(request):
    if request.headers.get('origin') != web_origin():
        error(403, 'Invalid request origin')
    content_type = request.headers.get('content-type', '')
    if not content_type.isascii() or len(content_type) > 256 or '\r' in content_type or '\n' in content_type or not content_type.lower().startswith('multipart/form-data;'):
        error(415, 'Expected multipart form data')
    data = bytearray()
    async for chunk in request.stream():
        data.extend(chunk)
        if len(data) > MAX_IMAGE + 8192:
            error(413, 'Avatar exceeds 2 MiB')
    try:
        message = BytesParser(policy=policy.default).parsebytes(('Content-Type: ' + content_type + '\r\nMIME-Version: 1.0\r\n\r\n').encode('ascii') + data)
        if message.defects or not message.is_multipart():
            raise ValueError('Invalid multipart')
        parts = list(message.iter_parts())
        if len(parts) != 2:
            raise ValueError('Unexpected parts')
        result = {}
        for part in parts:
            name = part.get_param('name', header='content-disposition')
            if (part.defects or part.is_multipart() or part.get_content_disposition() != 'form-data'
                    or len(part.get_all('Content-Disposition', [])) != 1 or part.get('Content-Transfer-Encoding')
                    or name not in ('csrf', 'avatar') or name in result):
                raise ValueError('Invalid form part')
            result[name] = part.get_payload(decode=True)
        csrf = result['csrf'].decode('ascii')
        image = result['avatar']
    except (ValueError, KeyError, TypeError, AttributeError, UnicodeError):
        error(400, 'Invalid avatar form')
    cookie = request.cookies.get(CSRF_COOKIE, '')
    if not valid_id(cookie) or not valid_id(csrf) or not hmac.compare_digest(cookie, csrf):
        error(403, 'Invalid form token')
    if avatar_format(image) is None:
        error(400, 'PNG/JPEG/WebP up to 2 MiB only')
    return image


class CallerAPI(AccountData):
    """Preserve the local web connection policy and existing adapter API."""

    def __init__(self, transport=None):
        def connection():
            origin = supabase_origin()
            key = os.getenv('SUPABASE_PUBLIC_KEY', '')
            if not public_key(key):
                error(503, 'Account service unavailable')
            return origin, key

        super().__init__(connection, transport)


def theme_css(theme):
    if theme == 'light':
        return ':root{color-scheme:light;--bg:#f7f8fc;--fg:#0f172a;--muted:#475569;--border:#d8deeb;--surface:#fff;--accent:#5b36b8;--button-text:#fff;--highlight:#0759bf}'
    if theme == 'dark':
        return ':root{color-scheme:dark;--bg:#101522;--fg:#e2e8f0;--muted:#b3bfd0;--border:#374151;--surface:#192030;--accent:#b6a2ff;--button-text:#171126;--highlight:#8ac1ff}'
    return ''


def install_account_routes(app, auth, visible, transport, *, render, form, hidden, csrf_value, read_form, redirect, invoke=None, session_response=None):
    api = CallerAPI(transport)

    def ui(request, title, content):
        return render(title, content, csrf=csrf_value(request), private=True)

    def action(request, path, fields, label):
        return form(path, csrf_value(request), fields, label)

    async def administrator(request, workspace_id):
        session = await auth.current(request)
        membership = (await visible(session)).get(workspace_id)
        if membership is None:
            error(404, 'Workspace not found')
        if membership['role'] not in ('owner', 'admin') or membership['workspaces']['kind'] != 'organization':
            error(403, 'Organization administrator required')
        return session

    def require_invitations():
        if os.getenv('PYTHON_WEB_INVITATIONS_ENABLED') != 'true':
            error(404, 'Invitations are disabled')

    async def hosted_invitation(session, operation, **fields):
        if not https_enabled() or invoke is None:
            error(503, 'Hosted invitation service unavailable')
        payload = {'operation': operation, **fields}
        if operation in ('create', 'resend'):
            payload['expectedOrigin'] = web_origin()
        result = await invoke(session, 'POST', '/internal/invitations', payload)
        if not isinstance(result, dict):
            error(502, 'Invitation operation could not be confirmed')
        return result

    def sent_invitation(request, workspace_id, result, *, resend):
        if (result.get('delivery') != 'sent'
                or 'developmentPreviewUrl' in result
                or (not resend and result.get('provider') != 'resend')):
            error(502, 'Invitation email delivery could not be confirmed. Reload before retrying.')
        if resend:
            if not isinstance(result.get('expiresAt'), str):
                error(502, 'Invitation rotation could not be confirmed')
        else:
            row = result.get('invitation')
            if not isinstance(row, dict) or row.get('role') not in INVITE_ROLES:
                error(502, 'Invitation creation could not be confirmed')
            uuid_value(row.get('id'), upstream=True)
        return ui(request, 'Invitation email accepted',
                  '<p>The email provider accepted the invitation request. Delivery to the recipient inbox is not guaranteed.</p>'
                  + link(f'/app/workspaces/{workspace_id}/invitations', 'Back to invitations'))

    async def security_identity(access, actor):
        # Decode assurance only after GoTrue has authenticated this exact bearer.
        identity = await auth.call('GET', '/user', bearer=access)
        if (identity.get('id') != str(actor) or not identity.get('email_confirmed_at')
                or identity.get('is_anonymous') is True):
            error(401, 'Verified identity required')
        factors = identity.get('factors') or []
        if not isinstance(factors, list) or any(not isinstance(f, dict) for f in factors):
            error(502, 'Invalid factor response')
        authenticators = [uuid_value(f.get('id'), upstream=True) for f in factors
                          if f.get('status') == 'verified' and f.get('factor_type') == 'totp']
        elevated = False
        try:
            _, payload, _ = access.split('.')
            claims = json.loads(base64.urlsafe_b64decode(payload + '==='))
            elevated = isinstance(claims, dict) and claims.get('sub') == str(actor) and claims.get('aal') == 'aal2'
        except (ValueError, UnicodeError, RecursionError):
            pass
        return identity, authenticators, elevated

    @app.post('/app/account-settings/security')
    async def security_change(request: Request):
        values = await read_form(request)
        session = await auth.current(request)
        if values.get('actor') != str(session.user_id):
            error(403, 'Account changed')
        _, factors, elevated = await security_identity(session.access, session.user_id)
        if values == {'actor':str(session.user_id), 'others':'confirmed'}:
            if not elevated or not factors:
                error(403, 'Verify your authenticator first')
            await auth.call('POST', '/logout', bearer=session.access, params={'scope':'others'})
            return ui(request, 'Other sessions signed out',
                      '<p>Existing access tokens may remain valid until expiry.</p>'+link('/app/account-settings','Account settings'))
        if set(values) != {'actor','factor','code'} or values['factor'] not in factors or not session_response:
            error(403, 'Authenticator unavailable')
        code = values['code']
        if len(code) != 6 or not code.isascii() or not code.isdigit():
            error(400, 'Enter a six-digit verification code')
        path = '/factors/' + values['factor']
        challenge = await auth.call('POST', path+'/challenge', bearer=session.access, body={})
        result = await auth.call('POST', path+'/verify', bearer=session.access, body={
            'challenge_id':uuid_value(challenge.get('id'),upstream=True), 'code':code})
        access, _, _ = auth.credentials(result)
        _, current, verified = await security_identity(access, session.user_id)
        if not verified or values['factor'] not in current:
            error(403, 'Verification could not be confirmed')
        identifier = await auth.start(result)
        return await session_response(request, auth, identifier, '/app/account-settings')

    @app.get('/app/account-settings')
    async def account_settings(request: Request):
        session = await auth.current(request)
        identity, factors, elevated = await security_identity(session.access, session.user_id)
        theme = request.cookies.get(THEME_COOKIE, 'system')
        content = '<p>Sign-in email: ' + e(identity.get('email') or 'Unavailable') + '</p><p>Verified account.</p>'
        content += action(request, '/app/account-settings/theme', select('Appearance theme', 'theme', THEMES, theme), 'Save appearance')
        content += '<p>' + link('/app/profile', 'Edit profile') + ' · ' + link('/forgot-password', 'Request password recovery') + ' · ' + link('/app/ai-settings', 'Gemini connection') + ' · ' + link('/app/training', 'My training requests and results') + '</p>'
        content += '<h2>Session security</h2><p>' + ('Two-factor assurance (AAL2)' if elevated else 'Two-factor assurance not confirmed')
        content += f' · Verified authenticators: {len(factors)}</p>'
        actor = hidden('actor',str(session.user_id))
        if elevated and factors:
            content += action(request, '/app/account-settings/security', actor +
                '<label><input type="checkbox" name="others" value="confirmed" required>Sign out every other session, including Admin and mobile. Existing access tokens may remain valid until expiry.</label>',
                'Sign out other sessions')
        elif factors and session_response:
            options = ''.join(f'<option value="{factor}">Authenticator {i}</option>' for i,factor in enumerate(factors,1))
            content += action(request, '/app/account-settings/security', actor +
                '<label>Authenticator<select name="factor" required>'+options+'</select></label>'
                '<label>Verification code<input name="code" inputmode="numeric" pattern="[0-9]{6}" maxlength="6" autocomplete="one-time-code" required></label>',
                'Verify this session')
        return ui(request, 'Account settings', content)

    @app.post('/app/account-settings/theme')
    async def account_theme(request: Request):
        values = await read_form(request)
        await auth.current(request)
        if set(values) != {'theme'} or values['theme'] not in THEMES:
            error()
        response = redirect('/app/account-settings')
        set_cookie(response, THEME_COOKIE, values['theme'], 365*24*3600)
        return response

    @app.get('/app/help')
    async def help_page(request: Request):
        await auth.current(request)
        content = '<h2>Account and workspace</h2><p>Choose a workspace on the dashboard. Workspace owners and administrators can manage their teams.</p><h2>AI models</h2><p>One user-owned Gemini connection is supported. Live inference remains disabled until eligibility and runtime acceptance.</p><h2>Sessions</h2><p>Sessions are single-process, with optional encrypted persistence in local mode and required encrypted persistence in HTTPS mode. Synthetic AI execution is limited to disposable CI.</p>'
        return ui(request, 'Help and support', content)

    @app.get('/app/profile/avatar')
    async def get_avatar(request: Request):
        session = await auth.current(request)
        path = await api.avatar(session)
        if path is None:
            error(404, 'Avatar not set')
        data = await api.call(session, 'GET', '/storage/v1/object/profile-avatars/' + path, binary=True, limit=MAX_IMAGE)
        kind = avatar_format(data)
        if kind is None or not path.endswith('.' + kind[0]):
            error(502, 'Avatar unavailable')
        return Response(data, media_type=kind[1], headers={'Cache-Control': 'no-store', 'X-Content-Type-Options': 'nosniff'})

    async def avatar_write(session, method, image=None):
        if https_enabled() or core_avatar_writes():
            if not core_avatar_writes() or invoke is None:
                error(503, 'Python avatar mutations disabled')
            result = await invoke(session, method, '/internal/profile/avatar', image)
            if not isinstance(result, dict):
                error(502, 'Avatar update could not be confirmed. Reload before retrying.')
            if method == 'POST':
                if (not own_avatar(session.user_id, result.get('avatarPath'))
                        or type(result.get('cleanupPending')) is not bool):
                    error(502, 'Avatar update could not be confirmed. Reload before retrying.')
            elif (result.get('ok') is not True
                    or ('cleanupPending' in result and type(result['cleanupPending']) is not bool)):
                error(502, 'Avatar update could not be confirmed. Reload before retrying.')
            return result
        # Existing isolated local preview remains a Python AccountData path,
        # never a fallback after a core operation has been attempted.
        return await publish_avatar(api, session, image) if method == 'POST' else await detach_avatar(api, session)

    @app.post('/app/profile/avatar')
    async def upload_avatar(request: Request):
        session = await auth.current(request)
        data = await avatar_form(request)
        result = await avatar_write(session, 'POST', data)
        if result["cleanupPending"]:
            return ui(request, 'Avatar saved', '<p>Avatar updated. Previous object cleanup is pending.</p>' + link('/app/profile', 'Back to profile'))
        return redirect('/app/profile')

    @app.post('/app/profile/avatar/remove')
    async def remove_avatar(request: Request):
        values = await read_form(request)
        session = await auth.current(request)
        if values != {'confirm': 'yes'}:
            error(400, 'Confirm avatar removal')
        result = await avatar_write(session, 'DELETE')
        if result.get("cleanupPending"):
            return ui(request, 'Avatar removed', '<p>Avatar detached. Object cleanup is pending.</p>' + link('/app/profile', 'Back to profile'))
        return redirect('/app/profile')

    @app.get('/app/workspaces/{workspace_id}/invitations')
    async def invitation_list(request: Request, workspace_id: UUID):
        require_invitations()
        session = await administrator(request, workspace_id)
        path = f'/app/workspaces/{workspace_id}/invitations'
        if https_enabled():
            result = await hosted_invitation(session, 'list', workspaceId=str(workspace_id))
            rows = result.get('invitations')
            if not isinstance(rows, list) or len(rows) > 1000 or any(
                    not isinstance(row, dict) or row.get('role') not in INVITE_ROLES
                    or row.get('status') != 'pending'
                    or not all(isinstance(row.get(key), str) for key in ('id','invited_email','expires_at'))
                    for row in rows):
                error(502, 'Invitation list unavailable')
        else:
            rows = await api.invitations(session, str(workspace_id))
        content = ('<p>Invitations are delivered by email; tokens are never displayed in HTTPS mode.</p>'
                   if https_enabled() else '<p>Local preview links only. No email is sent.</p>')
        content += action(request, path, '<label>Invitee email<input name="email" type="email" maxlength="254" required></label>' + select('Role', 'role', INVITE_ROLES, 'member'), 'Create invitation')
        for row in rows:
            identifier = uuid_value(row['id'], upstream=True)
            content += '<section><p>' + e(row['invited_email']) + ' · ' + e(row['role']) + ' · expires ' + e(row['expires_at']) + '</p>'
            for operation, label in (('resend', 'Rotate invitation link'), ('revoke', 'Revoke invitation')):
                content += action(request, path + '/' + identifier + '/' + operation, '<label><input type="checkbox" name="confirm" value="yes" required>Confirm ' + e(label.lower()) + '</label>', label)
            content += '</section>'
        return ui(request, 'Workspace invitations', content)

    def show_invitation(request, workspace_id, token):
        url = web_origin() + '/invite/accept?' + urlencode({'token': token})
        content = '<p>Invitation created or rotated. This one-time link is shown only in this response. Share it only with the intended invitee. No email was sent.</p><p>' + link(url, 'Open invitation link') + '</p><p><code>' + e(url) + '</code></p>'
        return ui(request, 'Invitation link', content + link(f'/app/workspaces/{workspace_id}/invitations', 'Back to invitations'))

    @app.post('/app/workspaces/{workspace_id}/invitations')
    async def create_invitation(request: Request, workspace_id: UUID):
        require_invitations()
        values = await read_form(request)
        session = await administrator(request, workspace_id)
        if set(values) != {'email', 'role'} or values['role'] not in INVITE_ROLES:
            error()
        if https_enabled():
            result = await hosted_invitation(session, 'create', workspaceId=str(workspace_id),
                                             email=values['email'], role=values['role'])
            return sent_invitation(request, workspace_id, result, resend=False)
        issued = await issue_invitation(api, session, str(workspace_id), values['email'], values['role'])
        return show_invitation(request, workspace_id, issued.token)

    @app.post('/app/workspaces/{workspace_id}/invitations/{invitation_id}/{operation}')
    async def change_invitation(request: Request, workspace_id: UUID, invitation_id: UUID, operation: str):
        require_invitations()
        values = await read_form(request)
        session = await administrator(request, workspace_id)
        if values != {'confirm': 'yes'} or operation not in ('resend', 'revoke'):
            error()
        if https_enabled():
            result = await hosted_invitation(session, operation, workspaceId=str(workspace_id),
                                             invitationId=str(invitation_id))
            if operation == 'resend':
                return sent_invitation(request, workspace_id, result, resend=True)
            row = result.get('invitation')
            if not isinstance(row, dict) or row.get('id') != str(invitation_id) or row.get('status') != 'revoked':
                error(502, 'Invitation revocation could not be confirmed')
            return redirect(f'/app/workspaces/{workspace_id}/invitations')
        if operation == 'revoke':
            rows = await api.invitations(session, str(workspace_id), str(invitation_id))
            if not rows:
                error(404, 'Invitation not found')
            await revoke_invitation(api, session, str(workspace_id), str(invitation_id))
            return redirect(f'/app/workspaces/{workspace_id}/invitations')
        issued = await rotate_invitation(api, session, str(workspace_id), str(invitation_id))
        return show_invitation(request, workspace_id, issued.token)

    @app.get('/invite/accept')
    async def invite_accept_page(request: Request):
        require_invitations()
        token = request.query_params.get('token')
        if token is not None:
            if len(request.query_params.multi_items()) != 1:
                error()
            response = redirect('/invite/accept')
            set_cookie(response, INVITE_COOKIE, invite_token(token), 15*60)
            return response
        if not request.cookies.get(INVITE_COOKIE):
            return render('Workspace invitation', '<p>Open a valid invitation link.</p>')
        invite_token(request.cookies[INVITE_COOKIE])
        try:
            await auth.current(request)
        except HTTPException as exc:
            if exc.status_code != 401:
                raise
            return render('Workspace invitation', '<p>Sign in with the invited email address.</p>' + link('/login?next=%2Finvite%2Faccept', 'Sign in') + ' · ' + link('/signup', 'Create account'))
        content = '<p>Confirm whether to join the workspace. The database verifies the recipient and token.</p>'
        content += action(request, '/invite/accept/accept', '', 'Accept invitation') + action(request, '/invite/accept/reject', '<label><input type="checkbox" name="confirm" value="yes" required>Confirm decline</label>', 'Decline invitation')
        return ui(request, 'Workspace invitation', content)

    @app.post('/invite/accept/{operation}')
    async def respond_invitation(request: Request, operation: str):
        require_invitations()
        values = await read_form(request)
        session = await auth.current(request)
        if operation not in ('accept', 'reject') or values != ({} if operation == 'accept' else {'confirm': 'yes'}):
            error()
        token = invite_token(request.cookies.get(INVITE_COOKIE))
        if https_enabled():
            result = await hosted_invitation(session, operation, token=token)
            if operation == 'reject' and result.get('rejected') is not True:
                error(502, 'Invitation response could not be confirmed')
            workspace = UUID(uuid_value(result.get('workspaceId'), upstream=True))
        else:
            workspace = UUID(await respond_to_invitation(api, session, token, operation))
        if operation == 'accept':
            # The RPC has returned successfully; do not repeat it if selection
            # refresh is temporarily unavailable. Dashboard revalidates scope.
            await auth.select_workspace_async(session, workspace)
        response = redirect('/app') if operation == 'accept' else ui(request, 'Invitation declined', link('/app', 'Back to dashboard'))
        clear_cookie(response, INVITE_COOKIE)
        return response
