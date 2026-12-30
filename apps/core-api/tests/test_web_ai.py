"""Isolated Python-rendered AI features with synthetic Auth/core responses."""

import json
from uuid import UUID

import httpx
import pytest
from fastapi.testclient import TestClient

from python_web import create_app
from web_auth import CSRF_COOKIE
import web_stream

ORIGIN = "http://127.0.0.1:8010"
USER = "10000000-0000-4000-8000-000000000001"
WORKSPACE = "20000000-0000-4000-8000-000000000002"
FOREIGN = "20000000-0000-4000-8000-000000000004"
THREAD = "30000000-0000-4000-8000-000000000001"
RUN = "30000000-0000-4000-8000-000000000002"
COMPARE = "30000000-0000-4000-8000-000000000003"
AGENT = "30000000-0000-4000-8000-000000000004"
AGENT_RUN = "30000000-0000-4000-8000-000000000005"
DOCUMENT = "30000000-0000-4000-8000-000000000006"
MEMORY = "30000000-0000-4000-8000-000000000007"
NEW_RUN = "30000000-0000-4000-8000-000000000008"
BASE = f"/app/workspaces/{WORKSPACE}"
MODEL = "fixture/hub-alpha:free"
SECRET = "synthetic-api-key-never-render"


@pytest.fixture
def web(monkeypatch):
    for key, value in {
        'SUPABASE_URL': 'http://127.0.0.1:55433', 'SUPABASE_PUBLIC_KEY': 'sb_publishable_synthetic',
        'PYTHON_WEB_ORIGIN': ORIGIN, 'PYTHON_OFFLINE_EXECUTION_ENABLED': 'true',
        'RUNNER_ENVIRONMENT': 'github-hosted', 'PYTHON_MODEL_HUB_ENABLED': 'true',
        'PYTHON_MODEL_HUB_PREFERENCES_ENABLED': 'true', 'PYTHON_GEMINI_BYOK_ENABLED': 'false',
        'PYTHON_ACTIVITY_READS_ENABLED': 'true', 'PYTHON_USAGE_READS_ENABLED': 'true',
    }.items():
        monkeypatch.setenv(key, value)
    calls = []
    state = {'role': 'owner', 'workspace': WORKSPACE, 'foreign_result': False, 'bad_gemini': False}
    threads, runs, agents, agent_runs, documents, memories, ingests = {}, {}, {}, {}, {}, {}, {}
    preferences = {'favorites': [], 'recent': []}
    connection = {'state': 'disconnected', 'revision': 0, 'model_id': None, 'updated_at': None, 'verified_until': None, 'inference_enabled': False}

    def auth(request):
        if request.url.path.endswith('/token'):
            return httpx.Response(200, json={'access_token': 'test-access', 'refresh_token': 'test-refresh', 'expires_in': 3600})
        assert request.url.path.endswith('/user')
        assert request.headers['authorization'] == 'Bearer test-access'
        return httpx.Response(200, json={'id': USER, 'email_confirmed_at': '2026-01-01', 'is_anonymous': False})

    def core(request):
        path, method = request.url.path, request.method
        params = dict(request.url.params)
        body = json.loads(request.content) if request.content else {}
        calls.append((method, path, params, body))
        assert request.headers['authorization'] == 'Bearer test-access'
        if path == '/v1/intelligence/objectives':
            assert body['id'] == RUN and body['workspace_id'] == WORKSPACE
            scope = dict(id=RUN, workspace_id=WORKSPACE, actor_id=USER, execution_authorized=False)
            if body['operation'] in ('queue_tools', 'tool_permission', 'stop_tools', 'save_remaining', 'publish_tool_result'):
                return httpx.Response(state['conflict_status'], json={'detail': 'private diagnostic'})
            if body['operation'] == 'save_tool_draft':
                return httpx.Response(200, json=dict(scope, state='ready_for_planning', version=1,
                                                   intake=dict(instructions='Compare')))
            if body['operation'] == 'plans':
                return httpx.Response(200, json=dict(scope, proposals=[]))
            assert body['operation'] == 'review_tools' and body['version'] == 1
            review = dict(summary='Incomplete', capacity='Idle', steps=[], permissions=[], owner=False,
                          activity=dict(summary='Attempt 1', plan=RUN, timing='Done', usage='Local',
                                        performance=['<b>agent</b> · 3 ms'],
                                        impact=['<b>revised</b> failed. Required · line_diff.'], steps=[], events=[]),
                          queue_notice='Outside this run when queued · <b>sha256</b>.',
                          dispatch_notice='Unconfirmed tool outcomes · <b>step</b>.',
                          remaining=dict(draft=NEW_RUN, overview='Recovery run · <b>example</b>'))
            if state.get('optional_offer'):
                review['remaining'] = dict(plan=RUN, digest='f'*64, steps=['hash'],
                                           notice='Required only in the <b>new draft</b>.')
            if state.get('permission_preview'):
                review = dict(summary='No saved tool run.', capacity='Idle', steps=[], permissions=[], owner=False,
                              permission_review=['Unavailable · <b>example</b>'], blocker='Permission required')
            if state.get('permission_owner'):
                review.update(owner=True, permissions=[dict(name='sha256', label='Grant hash', active=False,
                                                           impact='Optional · <b>hash</b>', digest='e'*64)])
            if state.get('child'):
                del review['remaining']
                review['original'] = dict(id=NEW_RUN, overview='<b>Combined</b>')
            return httpx.Response(200, json=dict(scope, state='ready_for_planning', version=state.get('version', 1),
                                               intake=dict(instructions='Compare'), tool_review=review))
        if path == '/v1/aai/availability':
            assert body == {'workspace_id': WORKSPACE}
            return httpx.Response(200, json={'workspace_id': WORKSPACE, 'actor_id': FOREIGN if state['foreign_result'] else USER,
                                            'summary': 'Worker hosts · 2 ready · 1 busy'})
        if path == '/v1/workspaces':
            return httpx.Response(200, json={'workspaces': [{'workspace_id': state['workspace'], 'role': state['role'], 'status': 'active', 'workspaces': {'id': state['workspace'], 'name': 'Personal', 'kind': 'personal', 'organization_id': None}}]})
        if path == '/v1/offline/threads':
            if method == 'POST':
                threads[body['id']] = dict(body)
                return httpx.Response(200, json=threads[body['id']])
            return httpx.Response(200, json=list(threads.values()))
        if path == '/v1/offline/runs':
            if method == 'POST':
                row = {**body, 'kind': 'chat_response' if body.get('thread_id') else 'comparison', 'state': 'queued', 'result': None, 'deltas': [], 'cancelled_models': []}
                runs[body['id']] = row
                return httpx.Response(200, json=row)
            return httpx.Response(200, json=[row for row in runs.values() if not params.get('thread_id') or row.get('thread_id') == params['thread_id']])
        if path.startswith('/v1/offline/runs/'):
            identifier = path.split('/')[4]
            if path.endswith('/cancel'):
                runs[identifier]['state'] = 'cancelled'
                return httpx.Response(200, json={'status': 'CANCEL_REQUESTED'})
            row = runs.get(identifier)
            if row is None:
                return httpx.Response(404)
            if state.get('stream_sequence'):
                row.update(state['stream_sequence'].pop(0))
            if state.get('revoke_on_stream'):
                state['workspace'] = FOREIGN
            return httpx.Response(200, json={**row, 'workspace_id': FOREIGN if state['foreign_result'] else WORKSPACE})
        if path == '/v1/agents':
            operation = body['operation']
            if operation == 'agents':
                data = list(agents.values())
            elif operation == 'save':
                data = {**body, 'version': body['expected_version'] + 1}
                agents[body['id']] = data
            elif operation == 'submit':
                data = {**body, 'state': 'queued', 'steps': [], 'result': None}
                agent_runs[body['id']] = data
            elif operation == 'runs':
                data = [item for item in agent_runs.values() if item['agent_id'] == body['agent_id']]
            elif operation == 'read':
                data = agent_runs[body['id']]
            else:
                assert operation == 'cancel'
                agent_runs[body['id']]['state'] = 'cancelled'
                data = {'status': 'CANCEL_REQUESTED'}
            return httpx.Response(200, json={'operation': operation, 'data': data})
        if path == '/v1/knowledge':
            operation = body['operation']
            if operation == 'documents':
                data = list(documents.values())
            elif operation == 'ingests':
                data = list(ingests.values())
            elif operation == 'memories':
                data = list(memories.values())
            elif operation == 'ingest':
                documents[body['id']] = body
                data = {'id': body['id'], 'document_id': body['id'], 'state': 'queued'}
                ingests[body['id']] = data
            elif operation == 'search':
                data = [{'document_id': DOCUMENT, 'revision': 'a'*64, 'ordinal': 0, 'content': '<script>untrusted chunk</script>'}]
            elif operation == 'remember':
                data = MEMORY
                memories[MEMORY] = {**body, 'id': MEMORY}
            elif operation == 'forget_document':
                data = documents.pop(body['id'], None) is not None
            else:
                assert operation == 'forget_memory'
                data = memories.pop(body['id'], None) is not None
            return httpx.Response(200, json={'operation': operation, 'data': data})
        if path == f'/v1/workspaces/{WORKSPACE}/gemini-connection':
            if method == 'PUT':
                assert body['api_key'] == SECRET
                connection.update(state='pending_verification', revision=body['revision']+1, model_id='models/gemini-fixture')
            if method == 'DELETE':
                connection.update(state='disconnected', revision=body['revision']+1)
            return httpx.Response(200, json={**connection, **({'unexpected_secret': SECRET} if state['bad_gemini'] else {})})
        if path == '/v1/models':
            return httpx.Response(200, json={'provider': params['provider'], 'offset': int(params['offset']), 'limit': 25, 'inferenceEnabled': False, 'nextOffset': None, 'models': [{'providerId': params['provider'], 'providerModelId': MODEL, 'displayName': 'Synthetic Hub Alpha', 'accessClass': 'unknown'}]})
        if path == '/v1/models/detail':
            return httpx.Response(200, json={'executable': False, 'metadata': {'providerId': params['provider'], 'providerModelId': params['model_id'], 'displayName': 'Synthetic Hub Alpha', 'accessClass': 'unknown'}})
        if path == '/v1/models/preferences':
            if method == 'POST':
                key = 'recent' if body['action'] == 'view' else 'favorites'
                item = {'providerId': body['providerId'], 'modelId': body['modelId']}
                preferences[key] = [item] if body.get('favorite', True) else []
            return httpx.Response(200, json=preferences)
        if path == f'/v1/workspaces/{WORKSPACE}/activity':
            return httpx.Response(200, json={'events': [{'workspace_id': WORKSPACE, 'event_type': 'workspace.updated', 'created_at': '2026-01-01T00:00:00Z'}], 'next_cursor': None})
        if path == f'/v1/workspaces/{WORKSPACE}/usage':
            return httpx.Response(200, json={'workspace_id': WORKSPACE, 'counts': {'total': 0}, 'settled_usage': None, 'history': []})
        raise AssertionError(path)

    with TestClient(create_app(httpx.MockTransport(auth), httpx.MockTransport(core)), base_url=ORIGIN) as client:
        yield client, calls, state


def post(client, path, **values):
    return client.post(path, data={'csrf': client.cookies[CSRF_COOKIE], **values}, headers={'Origin': ORIGIN}, follow_redirects=False)


def login(client):
    assert client.get('/login').status_code == 200
    assert post(client, '/login', email='user@example.test', password='synthetic').status_code == 303


def test_chat_create_run_cancel_regenerate_and_foreign_result(web):
    client, calls, state = web
    login(client)
    assert client.get('/app/chat', follow_redirects=False).headers['location'] == BASE + '/chat'
    assert client.get(BASE + '/chat').status_code == 200
    assert post(client, BASE + '/chat/new', id=THREAD, title='Synthetic title').headers['location'] == BASE + '/chat/' + THREAD
    assert 'Synthetic title' in client.get(BASE + '/chat/' + THREAD).text
    assert post(client, BASE + '/chat/' + THREAD, id=RUN, model='fixture/alpha', prompt='<script>unsafe</script>').headers['location'] == BASE + '/runs/' + RUN
    result = client.get(BASE + '/runs/' + RUN)
    assert result.status_code == 200 and '&lt;script&gt;unsafe' in result.text and '<script>unsafe' not in result.text
    assert post(client, BASE + '/runs/' + RUN + '/cancel', confirm='yes').status_code == 303
    assert post(client, BASE + '/runs/' + RUN + '/regenerate', id=NEW_RUN, model='fixture/beta').status_code == 303
    assert any(body.get('regenerate_id') == RUN for _, _, _, body in calls)
    state['foreign_result'] = True
    assert client.get(BASE + '/runs/' + RUN).status_code == 502


def test_compare_rejects_duplicate_and_unapproved_models(web):
    client, calls, _ = web
    login(client)
    assert client.get(BASE + '/compare').status_code == 200
    payload = {'id': COMPARE, 'first': 'fixture/alpha', 'second': 'fixture/alpha', 'third': 'none', 'prompt': 'Synthetic comparison'}
    assert post(client, BASE + '/compare', **payload).status_code == 400
    payload['second'] = 'unapproved/hosted'
    assert post(client, BASE + '/compare', **payload).status_code == 400
    assert not any(method == 'POST' and path == '/v1/offline/runs' for method, path, _, _ in calls)
    payload['second'] = 'fixture/beta'
    assert post(client, BASE + '/compare', **payload).status_code == 303
    assert post(client, BASE + '/runs/' + COMPARE + '/cancel', confirm='yes', model='fixture/slow').status_code == 400
    assert post(client, BASE + '/runs/' + COMPARE + '/cancel', confirm='yes', model='fixture/beta').status_code == 303


def test_agent_version_budget_and_run_lifecycle(web):
    client, calls, _ = web
    login(client)
    assert client.get(BASE + '/agents').status_code == 200
    values = {'id': AGENT, 'version': '0', 'title': 'Agent', 'instructions': 'Draft a summary', 'model': 'fixture/alpha', 'steps': '3', 'units': '8192', 'seconds': '60'}
    assert post(client, BASE + '/agents/save', **{**values, 'units': '999999'}).status_code == 400
    assert post(client, BASE + '/agents/save', **values).status_code == 303
    assert client.get(BASE + '/agents/' + AGENT).status_code == 200
    assert post(client, BASE + '/agents/save', **{**values, 'version': '1'}).status_code == 303
    assert post(client, BASE + '/agents/' + AGENT + '/run', id=AGENT_RUN, version='2', prompt='Synthetic task').status_code == 303
    assert client.get(BASE + '/agent-runs/' + AGENT_RUN).status_code == 200
    assert post(client, BASE + '/agent-runs/' + AGENT_RUN + '/cancel', confirm='yes').status_code == 303
    assert any(body.get('agent_version') == 2 for _, _, _, body in calls)


def test_knowledge_ingestion_search_memory_and_confirmed_forget(web):
    client, calls, _ = web
    login(client)
    path = BASE + '/knowledge'
    assert client.get(path).status_code == 200
    values = {'id': DOCUMENT, 'title': 'Synthetic', 'visibility': 'private', 'media_type': 'text/markdown', 'content': 'a'*20000}
    assert post(client, path + '/ingest', **{**values, 'content': 'a'*32769}).status_code == 400
    assert post(client, path + '/ingest', **values).status_code == 303
    result = post(client, path + '/search', query='Synthetic', method='vector')
    assert result.status_code == 200 and '&lt;script&gt;untrusted chunk' in result.text and '<script>untrusted' not in result.text
    assert post(client, path + '/remember', content='Synthetic preference', visibility='private', days='7').status_code == 303
    assert post(client, path + '/forget_memory', id=MEMORY, confirm='no').status_code == 400
    assert post(client, path + '/forget_memory', id=MEMORY, confirm='yes').status_code == 303
    assert post(client, path + '/forget_document', id=DOCUMENT, confirm='yes').status_code == 303
    assert any(body.get('method') == 'vector' for _, _, _, body in calls)


def test_gemini_credentials_never_render_and_require_reviewed_actor(web, monkeypatch):
    client, calls, state = web
    login(client)
    monkeypatch.setenv('PYTHON_GEMINI_BYOK_ENABLED', 'true')
    path = BASE + '/ai-settings'
    assert 'type="password"' in client.get(path).text
    assert post(client, path + '/save', revision='0', api_key=SECRET).status_code == 403
    assert post(client, path + '/save', actor=USER, revision='0', api_key=SECRET).status_code == 303
    response = client.get(path)
    assert 'pending verification' in response.text and SECRET not in response.text
    state['bad_gemini'] = True
    response = client.get(path)
    assert response.status_code == 502 and SECRET not in response.text
    state['bad_gemini'] = False
    state['role'] = 'member'
    assert post(client, path + '/disconnect', revision='1', confirm='yes').status_code == 403
    state['role'] = 'owner'
    assert post(client, path + '/disconnect', actor=USER, revision='1', confirm='yes').status_code == 303
    assert client.get('/app/models/detail?provider=openrouter&model_id=fixture%2Fhub-alpha%3Afree').status_code == 404
    assert not any(path == '/v1/models/detail' for _, path, _, _ in calls)


def test_read_only_catalog_filters_and_preferences(web):
    client, calls, _ = web
    login(client)
    response = client.get('/app/models?provider=openrouter&search=alpha&input_modality=text')
    assert response.status_code == 200 and 'Synthetic Hub Alpha' in response.text and 'Execution disabled' in response.text
    assert client.get('/app/models?provider=openrouter&provider=groq').status_code == 400
    response = client.get('/app/models/detail', params={'provider': 'openrouter', 'model_id': MODEL})
    assert response.status_code == 200 and 'Execution is disabled.' in response.text
    assert post(client, '/app/models/preference', provider='openrouter', model_id=MODEL, operation='favorite').status_code == 303
    assert 'Remove favorite' in client.get('/app/models/detail', params={'provider': 'openrouter', 'model_id': MODEL}).text
    assert post(client, '/app/models/preference', provider='openrouter', model_id=MODEL, operation='unfavorite').status_code == 303
    assert post(client, '/app/models/preference', provider='openrouter', model_id=MODEL, operation='view').status_code == 303
    assert any(params.get('input_modality') == 'text' for _, _, params, _ in calls)


def test_scope_origin_and_offline_guard(web, monkeypatch):
    client, calls, state = web
    assert client.get(BASE + '/chat', follow_redirects=False).status_code == 303
    login(client)
    assert client.get(f'/app/workspaces/{FOREIGN}/chat').status_code == 404
    assert client.post(BASE + '/chat/new', data={'csrf': client.cookies[CSRF_COOKIE], 'id': THREAD, 'title': 'Synthetic'}, headers={'Origin': 'http://evil.test'}).status_code == 403
    monkeypatch.setenv('RUNNER_ENVIRONMENT', 'self-hosted')
    assert 'Synthetic execution is disabled' in client.get(BASE + '/chat').text
    assert post(client, BASE + '/chat/new', id=THREAD, title='Synthetic').status_code == 404
    assert not any(path.startswith('/v1/offline/') for _, path, _, _ in calls)
    assert client.get(BASE + '/activity').status_code == 200
    assert client.get(BASE + '/usage').status_code == 200
    state['role'] = 'viewer'
    assert client.get(BASE + '/activity').status_code == 403
    assert client.get(BASE + '/usage').status_code == 403
    assert UUID(WORKSPACE)


def test_durable_stream_reauth_and_reconnect(web, monkeypatch):
    client, calls, state = web
    monkeypatch.setattr(web_stream, "POLL_SECONDS", 0.01)
    login(client)
    assert post(client, BASE + '/chat/new', id=THREAD, title='Stream').status_code == 303
    assert post(client, BASE + '/chat/' + THREAD, id=RUN, model='fixture/alpha', prompt='Synthetic').status_code == 303
    route = BASE + '/runs/' + RUN
    page = client.get(route)
    assert 'data-run-stream=' in page.text and '/assets/run-stream.js' in page.text
    assert "script-src 'self'" in page.headers['content-security-policy']
    assert client.get('/assets/run-stream.js').status_code == 200
    state['stream_sequence'] = [{'state': 'running', 'deltas': [{'text': '<script>text</script>'}]},
                                {'state': 'succeeded', 'result': {'lanes': [{'model_id': 'fixture/alpha', 'text': 'Done'}]}}]
    start = len(calls)
    response = client.get(route + '/events')
    assert response.status_code == 200 and response.headers['content-type'].startswith('text/event-stream')
    frames = [json.loads(line[6:]) for line in response.text.splitlines() if line.startswith('data: ')]
    assert [frame['state'] for frame in frames] == ['running', 'succeeded']
    assert frames[0]['output'] == '<script>text</script>'
    assert frames[1]['output'] == 'fixture/alpha: Done'
    assert all(method == 'GET' for method, _, _, _ in calls[start:])
    assert sum(path == '/v1/workspaces' for _, path, _, _ in calls[start:]) == 2
    assert client.get(route + '/events', headers={'Sec-Fetch-Site': 'cross-site'}).status_code == 403
    state['foreign_result'] = True
    assert client.get(route + '/events').status_code == 502
    state['foreign_result'] = False
    state['stream_sequence'] = [{'state': 'running', 'result': None, 'deltas': []}]
    state['revoke_on_stream'] = True
    response = client.get(route + '/events')
    assert 'event: unavailable' in response.text
    assert 'Done' not in response.text
    assert client.get(route + '/events').status_code == 404


def test_optional_summary_only_saves_normalized_input(web):
    client, calls, _ = web
    login(client)
    response = post(client, BASE + '/intelligence/objectives', op='save_tool_draft', id=RUN,
                    task='summary_optional_sha256', original='a\r\nb', revised='')
    assert response.status_code == 200
    assert 'value="summary_optional_sha256"' in response.text
    requests = [body for method, _, _, body in calls if method == 'POST']
    assert [body['operation'] for body in requests] == ['save_tool_draft', 'plans']
    assert requests[0]['task'] == 'summary_optional_sha256'
    assert requests[0]['original'] == 'a\nb' and 'revised' not in requests[0]


def test_worker_status_does_not_submit_an_objective(web):
    client, calls, state = web
    login(client)
    for foreign in (False, True):
        state['foreign_result'] = foreign
        response = post(client, BASE + '/intelligence/objectives', op='availability')
        assert response.status_code == 200
        assert ('2 ready' in response.text) is not foreign
        assert 'value="revision_report"' in response.text
        assert 'value="revision_report_sha256"' in response.text
        assert 'value="revision_report_optional_sha256"' in response.text
        assert ('Worker status unavailable' in response.text) is foreign
    assert [path for method, path, *_ in calls if method == 'POST'] == ['/v1/aai/availability'] * 2


def test_linked_recovery_overview_is_escaped_and_read_only(web):
    client, calls, _ = web
    login(client)
    response = post(client, BASE + '/intelligence/objectives', op='review_tools', id=RUN, version='1')
    assert response.status_code == 200
    assert 'Recovery run · &lt;b&gt;example&lt;/b&gt;' in response.text and '<b>example</b>' not in response.text
    assert 'Time and agent usage' in response.text and '&lt;b&gt;agent&lt;/b&gt; · 3 ms' in response.text
    assert 'Outside this run when queued · &lt;b&gt;sha256&lt;/b&gt;.' in response.text
    assert 'Unconfirmed tool outcomes · &lt;b&gt;step&lt;/b&gt;.' in response.text and '<b>step</b>' not in response.text
    assert 'Dependency impact' in response.text and '&lt;b&gt;revised&lt;/b&gt; failed.' in response.text
    assert '<b>revised</b>' not in response.text
    assert 'Open recovery draft' in response.text and NEW_RUN in response.text
    assert [body['operation'] for method, _, _, body in calls if method == 'POST'] == ['review_tools', 'plans']


def test_recovery_draft_offers_only_read_navigation_to_original(web):
    client, calls, state = web
    state['child'] = True
    login(client)
    response = post(client, BASE + '/intelligence/objectives', op='review_tools', id=RUN, version='1')
    assert response.status_code == 200
    assert '&lt;b&gt;Combined&lt;/b&gt;' in response.text and 'Open recovery draft' not in response.text
    form = response.text.split('Open original objective')[0].rsplit('<form', 1)[1]
    assert 'Open original objective' in response.text and NEW_RUN in form and 'value="read"' in form
    assert [body['operation'] for method, _, _, body in calls if method == 'POST'] == ['review_tools', 'plans']


@pytest.mark.parametrize("task", ["revision_report_sha256", "revision_report_optional_sha256"])
def test_revision_digest_form_preserves_unicode_and_normalizes_newlines(web, task):
    client, calls, _ = web
    login(client)
    values = dict(op='save_tool_draft', id=RUN, task=task, original='🌲'*492, revised='a\r\nb')
    path = BASE + '/intelligence/objectives'
    assert post(client, path, **values).status_code == 200
    requests = [body for method, _, _, body in calls if method == 'POST']
    assert [body['operation'] for body in requests] == ['save_tool_draft', 'plans']
    assert requests[0]['task'] == values['task']
    assert requests[0]['original'] == values['original'] and requests[0]['revised'] == 'a\nb'
    values['original'] += '🌲'
    assert post(client, path, **values).status_code == 400
    assert [body for method, _, _, body in calls if method == 'POST'] == requests


def test_sandbox_permission_preview_escapes_steps_and_cannot_queue_when_blocked(web):
    client, calls, state = web
    state['permission_preview'] = True
    login(client)
    response = post(client, BASE + '/intelligence/objectives', op='review_tools', id=RUN, version='1')
    assert response.status_code == 200
    assert 'Permissions by step' in response.text and 'Unavailable · &lt;b&gt;example&lt;/b&gt;' in response.text
    assert 'Queue tool run' not in response.text and 'Permission required' in response.text
    assert [body['operation'] for method, _, _, body in calls if method == 'POST'] == ['review_tools', 'plans']


@pytest.mark.parametrize("operation", ["queue_tools", "tool_permission", "stop_tools", "save_remaining", "publish_tool_result"])
@pytest.mark.parametrize("status,revision", [(409, 1), (409, 2), (503, 1)])
def test_tool_conflict_can_only_refresh_same_revision(web, operation, status, revision):
    client, calls, state = web
    state.update(conflict_status=status, version=revision, permission_preview=True)
    login(client)
    fields = {
        'queue_tools': dict(digest='d'*64),
        'tool_permission': dict(capability='sha256', enabled='yes', digest='e'*64),
        'stop_tools': dict(request_id=NEW_RUN, request_version='1'),
        'save_remaining': dict(plan_id=NEW_RUN, digest='f'*64),
        'publish_tool_result': dict(plan_id=NEW_RUN, artifact_id=RUN, artifact_version='1', digest='a'*64),
    }[operation]
    response = post(client, BASE + '/intelligence/objectives', op=operation, id=RUN, version='1', confirm='yes', **fields)
    commands = [body for method, _, _, body in calls if method == 'POST']
    assert commands[0]['operation'] == operation and commands[0]['confirmed'] is True
    assert commands[0].get('digest') == fields.get('digest')
    assert 'private diagnostic' not in response.text
    if status == 503:
        assert response.status_code == 503 and len(commands) == 1
        return
    assert commands[1] == dict(operation='review_tools', workspace_id=WORKSPACE, id=RUN, version=1)
    if revision == 2:
        assert response.status_code == 502 and len(commands) == 2
        return
    assert response.status_code == 200 and 'Action unconfirmed' in response.text
    assert 'Permission required' in response.text and 'Queue tool run' not in response.text
    assert len(commands) == 3 and commands[2]['operation'] == 'plans'


def test_owner_change_renders_escaped_scope_and_bound_digest(web):
    client, calls, state = web
    state.update(permission_preview=True, permission_owner=True)
    login(client)
    response = post(client, BASE + '/intelligence/objectives', op='review_tools', id=RUN, version='1')
    assert response.status_code == 200
    assert 'Optional · &lt;b&gt;hash&lt;/b&gt;' in response.text
    assert 'e'*64 in response.text
    assert [body['operation'] for method, _, _, body in calls if method == 'POST'] == ['review_tools', 'plans']


def test_optional_recovery_draft_notice_is_visible_before_save(web):
    client, calls, state = web
    login(client)
    state['optional_offer'] = True
    response = post(client, BASE + '/intelligence/objectives', op='review_tools', id=RUN, version='1')
    assert response.status_code == 200
    assert response.text.index('Required only in the &lt;b&gt;new draft&lt;/b&gt;.') < response.text.index('Save recovery draft')
    assert '<b>new draft</b>' not in response.text
    assert all(body.get('operation') != 'save_remaining' for method, _, _, body in calls if method == 'POST')
