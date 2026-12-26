"""Account lifecycle checks against synthetic caller-scoped transports."""
import hashlib
import json
import re
from urllib.parse import urlsplit

import httpx
import pytest
from fastapi.testclient import TestClient

from python_web import create_app
from web_account import INVITE_COOKIE, MAX_IMAGE, avatar_format
from web_auth import CSRF_COOKIE

ORIGIN = 'http://127.0.0.1:8010'
USER = '10000000-0000-4000-8000-000000000001'
WORKSPACE = '20000000-0000-4000-8000-000000000002'
FOREIGN = '20000000-0000-4000-8000-000000000003'
ORG = '30000000-0000-4000-8000-000000000001'
INVITE = '40000000-0000-4000-8000-000000000001'
PNG = b'\x89PNG\r\n\x1a\n\x00\x00\x00\rIHDR' + b'\x00' * 20


@pytest.fixture
def account(monkeypatch):
    monkeypatch.setenv('SUPABASE_URL', 'http://127.0.0.1:55433')
    monkeypatch.setenv('SUPABASE_PUBLIC_KEY', 'sb_publishable_synthetic')
    monkeypatch.setenv('PYTHON_WEB_ORIGIN', ORIGIN)
    monkeypatch.setenv('PYTHON_WEB_INVITATIONS_ENABLED', 'true')
    state = {'profile': {'display_name': 'Example', 'preferences': {'theme': 'system'}, 'avatar_path': None}, 'objects': {}, 'invite': None, 'calls': [], 'cas': 'success', 'role': 'owner', 'rotate': True}

    def auth(request):
        path, method = request.url.path, request.method
        assert request.headers['apikey'] == 'sb_publishable_synthetic'
        if path == '/auth/v1/token':
            return httpx.Response(200, json={'access_token': 'synthetic-access', 'refresh_token': 'synthetic-refresh', 'expires_in': 3600})
        assert request.headers['authorization'] == 'Bearer synthetic-access'
        if path == '/auth/v1/user':
            return httpx.Response(200, json={'id': USER, 'email': 'example@example.test', 'email_confirmed_at': '2026-01-01', 'is_anonymous': False})
        if path == '/auth/v1/logout':
            return httpx.Response(204)
        if path.startswith('/storage/v1/object/profile-avatars/'):
            object_path = path.split('/profile-avatars/')[1]
            assert object_path.startswith(USER + '/')
            state['calls'].append((method, path, None))
            if method == 'POST':
                assert request.headers['x-upsert'] == 'false'
                state['objects'][object_path] = request.content
                return httpx.Response(200, json={'Key': object_path})
            return httpx.Response(200, content=state['objects'][object_path])
        body = json.loads(request.content) if request.content else None
        state['calls'].append((method, path, body))
        if path == '/rest/v1/profiles':
            assert request.url.params['user_id'] == 'eq.' + USER
            if method == 'PATCH':
                if state['cas'] == 'unknown':
                    return httpx.Response(503)
                if state['cas'] == 'conflict':
                    return httpx.Response(200, json=[])
                previous = state['profile']['avatar_path']
                assert request.url.params['avatar_path'] == ('is.null' if previous is None else 'eq.' + previous)
                state['profile']['avatar_path'] = body['avatar_path']
            return httpx.Response(200, json=[{'user_id': USER, 'avatar_path': state['profile']['avatar_path']}])
        if path == '/storage/v1/object/profile-avatars' and method == 'DELETE':
            for key in body['prefixes']:
                assert key != state['profile']['avatar_path']
                state['objects'].pop(key, None)
            return httpx.Response(200, json=[])
        if path.startswith('/rest/v1/rpc/'):
            name = path.rsplit('/', 1)[1]
            if name == 'resend_workspace_invitation':
                if state['rotate']:
                    state['invite']['token_hash'] = body['p_token_hash']
                return httpx.Response(200, json=state['rotate'])
            if name in ('accept_workspace_invitation', 'reject_workspace_invitation'):
                if state['invite'] and state['invite']['token_hash'] == hashlib.sha256(body['invitation_token'].encode()).hexdigest() and state['invite']['status'] == 'pending':
                    state['invite']['status'] = 'accepted' if name.startswith('accept') else 'rejected'
                    return httpx.Response(200, json=WORKSPACE)
                return httpx.Response(403)
            assert name in ('reserve_profile_avatar', 'retire_profile_avatar', 'finish_own_profile_avatar_cleanup')
            assert body['p_path'].startswith(USER + '/')
            return httpx.Response(200, json=True)
        if path == '/rest/v1/invitations':
            if method == 'POST':
                assert body['workspace_id'] == WORKSPACE and body['invited_by'] == USER
                state['invite'] = {'id': INVITE, 'status': 'pending', **body}
                return httpx.Response(201, json=[{k: v for k, v in state['invite'].items() if k in ('id','status','workspace_id','invited_email','role')}])
            assert request.url.params['workspace_id'] == 'eq.' + WORKSPACE
            if method == 'PATCH':
                state['invite']['status'] = 'revoked'
                return httpx.Response(200, json=[{'id': INVITE, 'status': 'revoked'}])
            record = state['invite']
            return httpx.Response(200, json=[{k: v for k, v in record.items() if k in ('id','status','workspace_id','invited_email','role','expires_at')}] if record and record['status'] == 'pending' else [])
        raise AssertionError(path)

    def core(request):
        assert request.headers['authorization'] == 'Bearer synthetic-access'
        if request.url.path == '/v1/profile':
            if request.method == 'PATCH':
                state['profile'].update(json.loads(request.content))
            return httpx.Response(200, json={'profile': state['profile']})
        if request.url.path == '/v1/workspaces':
            return httpx.Response(200, json={'workspaces': [{'workspace_id': WORKSPACE, 'role': state['role'], 'status': 'active', 'workspaces': {'id': WORKSPACE, 'name': 'Example', 'kind': 'organization', 'organization_id': ORG}}]})
        raise AssertionError(request.url.path)

    with TestClient(create_app(httpx.MockTransport(auth), httpx.MockTransport(core)), base_url=ORIGIN) as client:
        client.get('/login')
        assert post(client, '/login', email='example@example.test', password='synthetic-password', next='/app').status_code == 303
        yield client, state


def post(client, path, **fields):
    return client.post(path, data={'csrf': client.cookies[CSRF_COOKIE], **fields}, headers={'Origin': ORIGIN}, follow_redirects=False)


def upload(client, content=PNG, origin=ORIGIN):
    return client.post('/app/profile/avatar', data={'csrf': client.cookies[CSRF_COOKIE]}, files={'avatar': ('avatar.png', content, 'image/png')}, headers={'Origin': origin}, follow_redirects=False)


def test_account_preferences_help_and_theme(account):
    client, state = account
    assert 'example@example.test' in client.get('/app/account-settings').text
    assert 'Help and support' in client.get('/app/help').text
    assert post(client, '/app/account-settings/theme', theme='dark').status_code == 303
    assert 'color-scheme:dark;' in client.get('/assets/python-web.css').text
    assert post(client, '/app/account-settings/theme', theme='injected').status_code == 400
    assert post(client, '/app/profile', display_name='Updated', preferences='{"language":"en"}').status_code == 303
    assert state['profile']['preferences'] == {'language': 'en'}
    for value in ('[]', '{"a":1,"a":2}', '{"a":NaN}'):
        assert post(client, '/app/profile', display_name='Updated', preferences=value).status_code == 400
    assert state['profile']['preferences'] == {'language': 'en'}


def test_avatar_reserve_publish_read_and_detach(account):
    client, state = account
    assert upload(client, b'<svg/>').status_code == 400
    assert upload(client, origin='http://evil.example').status_code == 403
    assert avatar_format(b'x' * (MAX_IMAGE + 1)) is None
    assert upload(client).status_code == 303
    first = state['profile']['avatar_path']
    assert first in state['objects']
    image = client.get('/app/profile/avatar')
    assert image.content == PNG and image.headers['content-type'] == 'image/png'
    assert upload(client).status_code == 303
    second = state['profile']['avatar_path']
    assert second != first and first not in state['objects']
    assert post(client, '/app/profile/avatar/remove').status_code == 400
    assert post(client, '/app/profile/avatar/remove', confirm='yes').status_code == 303
    assert state['profile']['avatar_path'] is None and not state['objects']
    assert client.get('/app/profile/avatar').status_code == 404


def test_avatar_uncertain_compare_and_set_keeps_both_candidates(account):
    client, state = account
    assert upload(client).status_code == 303
    previous = state['profile']['avatar_path']
    state['cas'] = 'unknown'
    assert upload(client).status_code == 503
    assert previous == state['profile']['avatar_path'] and len(state['objects']) == 2
    assert not any(method == 'DELETE' for method, _, _ in state['calls'])


def test_avatar_conflict_retires_only_new_candidate(account):
    client, state = account
    assert upload(client).status_code == 303
    previous = state['profile']['avatar_path']
    state['cas'] = 'conflict'
    assert upload(client).status_code == 409
    assert list(state['objects']) == [previous]


def invitation_token(response):
    assert response.status_code == 200
    return re.search(r'/invite/accept\?token=([A-Za-z0-9_-]{43})', response.text).group(1)


def test_invitation_scope_hash_rotation_and_recipient_acceptance(account):
    client, state = account
    path = f'/app/workspaces/{WORKSPACE}/invitations'
    assert client.get(f'/app/workspaces/{FOREIGN}/invitations').status_code == 404
    state['role'] = 'member'
    assert client.get(path).status_code == 403
    state['role'] = 'owner'
    first = invitation_token(post(client, path, email='Invitee@example.test', role='member'))
    assert state['invite']['token_hash'] == hashlib.sha256(first.encode()).hexdigest()
    assert first not in client.get(path).text
    state['rotate'] = False
    assert post(client, path + '/' + INVITE + '/resend', confirm='yes').status_code == 409
    state['rotate'] = True
    second = invitation_token(post(client, path + '/' + INVITE + '/resend', confirm='yes'))
    assert second != first
    for token, expected in ((first, 403), (second, 303)):
        response = client.get('/invite/accept?token=' + token, follow_redirects=False)
        assert response.status_code == 303 and not urlsplit(response.headers['location']).query
        assert 'HttpOnly' in response.headers['set-cookie']
        assert token not in client.get('/invite/accept').text
        assert post(client, '/invite/accept/accept').status_code == expected
    assert INVITE_COOKIE not in client.cookies and state['invite']['status'] == 'accepted'


def test_invitation_decline_revoke_and_disabled_flag(account, monkeypatch):
    client, state = account
    path = f'/app/workspaces/{WORKSPACE}/invitations'
    first = invitation_token(post(client, path, email='invitee@example.test', role='viewer'))
    client.get('/invite/accept?token=' + first, follow_redirects=False)
    assert post(client, '/invite/accept/reject').status_code == 400
    assert post(client, '/invite/accept/reject', confirm='yes').status_code == 200
    assert state['invite']['status'] == 'rejected'
    invitation_token(post(client, path, email='invitee@example.test', role='viewer'))
    assert post(client, path + '/' + INVITE + '/revoke', confirm='yes').status_code == 303
    assert state['invite']['status'] == 'revoked'
    monkeypatch.delenv('PYTHON_WEB_INVITATIONS_ENABLED')
    assert client.get(path).status_code == 404
