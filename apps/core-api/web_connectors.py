"""Authenticated compatibility forms for the existing concrete connectors.

Only fixed core routes are invoked. Provider callbacks retain the core's one-use
state and exact actor/workspace binding; this surface owns no provider secrets.
"""
import hmac
import re
from urllib.parse import parse_qsl, urlsplit
from uuid import UUID

from fastapi import HTTPException, Request
from fastapi.responses import RedirectResponse

from connector_contracts import CONNECTORS, ConnectorRegistry
from web_auth import https_enabled, web_origin


def install_connector_forms(app, *, invoke, access, ui, action, hidden, read_form, redirect):
    from web_ai import e, record, rows, uid, invalid, bad_core, integer, exact, confirm, link, query

    def path(workspace):
        return f'/app/workspaces/{workspace}/integrations/connectors'

    async def read(session, workspace, selected=None, offset=0):
        result = ConnectorRegistry.model_validate(await invoke(session, 'POST', '/v1/connectors', {
            'workspace_id': str(workspace), 'connector_id': selected, 'offset': offset,
        }))
        expected = [selected] if selected else list(CONNECTORS)
        if (str(result.workspace_id) != str(workspace) or str(result.actor_id) != str(session.user_id)
                or [entry.id for entry in result.entries] != expected
                or any(selected and event.connector_id != selected for event in result.history)):
            bad_core()
        return result

    def decision_fields(actor, entry, operation):
        fields = hidden('actor', str(actor)) + hidden('revision', str(entry.connection.revision))
        if operation == 'reauthorize':
            fields += hidden('credential_revision', str(entry.connection.credential_revision))
        message = ('Replace the stored credential for this same GitHub account and stop prior synchronization consent'
                   if operation == 'reauthorize' else 'Approve this connection operation: ' + operation.replace('_', ' '))
        return fields + confirm(message)

    def render(request, result, *, selected=None, offset=0):
        base = path(result.workspace_id)
        content = ('<p>Saved caller-owned connection and activity records. This read contacts no external provider and grants no execution.</p>'
                   + '<p>Snapshot ' + e(result.observed_at.isoformat()) + '</p>' + link(base, 'All supported connectors'))
        for identifier in CONNECTORS:
            content += ' · ' + link(query(base, connector=identifier), identifier)
        for entry in result.entries:
            connection, definition, health = entry.connection, entry.definition, entry.health
            content += ('<section><h2>' + e(definition.name) + '</h2><p>' + e(connection.state.replace('_', ' '))
                        + ' · ' + e(connection.identity_label or 'No linked identity') + '</p><p>Connection revision '
                        + e(connection.revision) + ' · Credential revision ' + e(connection.credential_revision if connection.credential_revision is not None else 'Not applicable')
                        + '</p><p>' + e(definition.credential_scope) + '</p><p>Credential lifecycle: '
                        + e(definition.credential_refresh.replace('_', ' ')) + '</p><p>Health: ' + e(health.status.replace('_', ' '))
                        + ' · ' + e(health.evidence_source.replace('_', ' ')) + ' · '
                        + ('Within observation window' if health.observation_within_window else 'No current observation') + '</p>')
            if health.observed_at:
                content += '<p>Observed ' + e(health.observed_at.isoformat()) + ' · ' + e(health.last_outcome) + '</p>'
            if connection.rotation_pending:
                content += '<p role="status">Credential replacement is pending. Its one-use provider handoff must complete or expire.</p>'
            content += '<ul>'
            for capability in definition.capabilities:
                content += ('<li><strong>' + e(capability.label) + '</strong> · '
                            + ('Configured' if capability.operator_enabled else 'Disabled') + '<p>' + e(capability.boundary) + '</p></li>')
            content += '</ul>'
            if entry.synchronization.supported:
                content += ('<p>Automatic synchronization ' + ('enabled' if entry.synchronization.enabled else 'off')
                            + ' · ' + e(entry.synchronization.failures) + ' consecutive failures.</p>')
            if entry.id == 'gemini':
                content += ('<p>Models with current independent route evidence: '
                            + e(', '.join(entry.policy.models_with_current_route_evidence) or 'None')
                            + '. Credential verification alone does not permit inference or context transfer.</p>'
                            + link(f'/app/workspaces/{result.workspace_id}/ai-settings', 'Manage Gemini connection'))
            else:
                for management in definition.management_actions:
                    operation = management.operation
                    if operation == 'status' or not management.operator_enabled:
                        continue
                    if operation == 'start' and connection.state not in {'disconnected', 'pending_authorization'}:
                        continue
                    if operation in {'start', 'reauthorize'} and not https_enabled():
                        content += '<p>Provider authorization requires the configured direct HTTPS callback.</p>'
                        continue
                    if operation == 'reauthorize' and (not connection.credential_stored or connection.rotation_pending):
                        continue
                    if operation not in {'start', 'reauthorize'} and connection.state in {'disconnected', 'pending_authorization'}:
                        continue
                    if operation == 'enable_sync' and entry.synchronization.enabled or operation == 'disable_sync' and not entry.synchronization.enabled:
                        continue
                    content += action(request, base + '/' + entry.id + '/' + operation,
                                      decision_fields(result.actor_id, entry, operation), operation.replace('_', ' ').capitalize())
            content += '</section>'
        content += '<h2>Connection activity</h2><p>Retained server audit and bounded caller activity. Caller reports are not verified provider health.</p><ol start="' + str(offset+1) + '">'
        for event in result.history:
            content += ('<li>' + e(event.connector_id) + ' · ' + e(event.event.replace('_', ' ')) + ' · '
                        + e(event.created_at.isoformat()) + '<p>' + e(event.evidence_source.replace('_', ' '))
                        + ' · ' + e(event.outcome or 'No outcome') + '</p></li>')
        content += '</ol>'
        if not result.history:
            content += '<p>No retained activity on this page.</p>'
        if offset:
            content += link(query(base, connector=selected or '', offset=max(0, offset-50)), 'Previous activity')
        if not result.history_complete and offset < 30000:
            content += link(query(base, connector=selected or '', offset=offset+50), 'Older activity')
            content += '<p>More retained history exists. Concurrent changes can shift subsequent pages.</p>'
        return content

    async def summary(request, session, workspace):
        return render(request, await read(session, workspace))

    @app.get('/app/workspaces/{workspace_id}/integrations/connectors')
    async def page(request: Request, workspace_id: UUID):
        items = list(request.query_params.multi_items())
        if len(items) != len(dict(items)) or any(key not in {'connector', 'offset', 'handoff'} for key, _ in items):
            invalid()
        selected = request.query_params.get('connector') or None
        if selected is not None and selected not in CONNECTORS:
            invalid()
        offset = integer(request.query_params.get('offset', '0'), 0, 30000)
        session, row = await access(request, workspace_id)
        result = await read(session, workspace_id, selected, offset)
        notice = '<p role="status">Provider handoff is unconfirmed. Read the current connection before deciding whether to start a new authorization.</p>' if request.query_params.get('handoff') == 'unconfirmed' else ''
        return ui(request, 'Connections and capabilities', notice + render(request, result, selected=selected, offset=offset), row=row)

    @app.post('/app/workspaces/{workspace_id}/integrations/connectors/{connector}/{operation}')
    async def change(request: Request, workspace_id: UUID, connector: str, operation: str):
        if request.query_params or connector not in {'github', 'orcid'}:
            invalid()
        values = await read_form(request)
        exact(values, 'actor', 'revision', 'confirm', *(['credential_revision'] if operation == 'reauthorize' else []))
        session, row = await access(request, workspace_id)
        if values['actor'] != str(session.user_id) or values['confirm'] != 'yes':
            raise HTTPException(403, 'Explicit caller confirmation required')
        before = await read(session, workspace_id, connector)
        entry = before.entries[0]
        revision = integer(values['revision'], 0, 2147483646)
        if revision != entry.connection.revision:
            raise HTTPException(409, 'Connection changed. Review its current revision.')
        if not any(item.operation == operation and item.operator_enabled for item in entry.definition.management_actions):
            raise HTTPException(403, 'Connection operation is unavailable')
        body = {'workspace_id': str(workspace_id), 'operation': operation, 'revision': revision}
        if operation == 'reauthorize':
            credential = integer(values['credential_revision'], 0, 2147483646)
            if connector != 'github' or credential != entry.connection.credential_revision:
                raise HTTPException(409, 'Credential binding changed')
            body.update(credential_revision=credential, consent=True)
        if operation in {'start', 'reauthorize'} and not https_enabled():
            raise HTTPException(403, 'A configured direct HTTPS callback is required')
        result = record(await invoke(session, 'POST', '/v1/' + connector + '-profile', body))
        if result.get('workspace_id') != str(workspace_id) or result.get('actor_id') != str(session.user_id):
            bad_core()
        if operation in {'start', 'reauthorize'}:
            target = result.get('authorize_url')
            if not isinstance(target, str) or len(target) > 2048:
                bad_core()
            parsed = urlsplit(target)
            expected_host, expected_path = ('github.com', '/login/oauth/authorize') if connector == 'github' else ('orcid.org', '/oauth/authorize')
            params = parse_qsl(parsed.query, keep_blank_values=True, strict_parsing=True, max_num_fields=12)
            fields = dict(params)
            if (parsed.scheme != 'https' or parsed.netloc != expected_host or parsed.path != expected_path
                    or parsed.fragment or len(fields) != len(params)
                    or fields.get('redirect_uri') != web_origin() + '/api/ai/' + connector + '/callback'
                    or fields.get('scope') != ('' if connector == 'github' else '/authenticate')
                    or not re.fullmatch(r'[A-Za-z0-9_-]{43}', fields.get('state', ''))):
                raise HTTPException(409, 'The provider callback is configured for a different application origin. Use its configured authorization surface.')
            response = RedirectResponse(target, status_code=303, headers={'Cache-Control': 'no-store', 'Referrer-Policy': 'no-referrer'})
            response.set_cookie('__Host-thinkframe-compat-' + connector,
                                str(workspace_id) + '.' + str(session.user_id) + '.' + fields['state'],
                                secure=True, httponly=True, samesite='lax', path='/', max_age=300)
            return response
        if operation in {'repositories', 'works'}:
            records = rows(result.get('repositories' if connector == 'github' else 'works'), 5 if connector == 'github' else 10)
            content = '<h2>Public records</h2><p>These are bounded public metadata, not repository source or private works.</p><ul>'
            for item in records:
                if connector == 'github':
                    content += '<li>' + e(item.get('name')) + ' · ' + e(item.get('language')) + ' · ' + e(item.get('updated_at')) + '</li>'
                else:
                    content += '<li>' + e(item.get('title')) + ' · ' + e(item.get('doi')) + '</li>'
            content += '</ul>'
            if connector == 'orcid' and result.get('next_cursor'):
                cursor = result['next_cursor']
                if not isinstance(cursor, str) or len(cursor) > 2048 or not re.fullmatch(r'[A-Za-z0-9_-]+\.[A-Za-z0-9_-]{43}', cursor):
                    bad_core()
                content += action(request, f'/app/workspaces/{workspace_id}/integrations/orcid/continue', hidden('actor', str(session.user_id))
                                  + hidden('revision', str(revision)) + hidden('cursor', cursor) + confirm('Read the next public DOI page'), 'Read next page')
            return ui(request, 'Public connector records', content + link(path(workspace_id), 'Read current connections'), row=row)
        current = await read(session, workspace_id, connector)
        updated = current.entries[0]
        if operation == 'disconnect' and updated.connection.state != 'disconnected' or operation == 'disable_sync' and updated.synchronization.enabled:
            raise HTTPException(409, 'Connection change could not be confirmed')
        return redirect(path(workspace_id))

    @app.post('/app/workspaces/{workspace_id}/integrations/orcid/continue')
    async def continuation(request: Request, workspace_id: UUID):
        if request.query_params:
            invalid()
        values = await read_form(request)
        exact(values, 'actor', 'revision', 'cursor', 'confirm')
        session, row = await access(request, workspace_id)
        if values['actor'] != str(session.user_id) or values['confirm'] != 'yes':
            raise HTTPException(403, 'Explicit caller confirmation required')
        cursor = values['cursor']
        if len(cursor) > 2048 or not re.fullmatch(r'[A-Za-z0-9_-]+\.[A-Za-z0-9_-]{43}', cursor):
            invalid()
        result = record(await invoke(session, 'POST', '/v1/orcid-profile', {
            'workspace_id': str(workspace_id), 'operation': 'works',
            'revision': integer(values['revision'], 0, 2147483646), 'cursor': cursor,
        }))
        if result.get('workspace_id') != str(workspace_id) or result.get('actor_id') != str(session.user_id):
            bad_core()
        content = '<h2>Public DOI works</h2><ul>' + ''.join('<li>' + e(item.get('title')) + ' · ' + e(item.get('doi')) + '</li>' for item in rows(result.get('works'), 10)) + '</ul>'
        following = result.get('next_cursor')
        if following:
            if not isinstance(following, str) or len(following) > 2048 or not re.fullmatch(r'[A-Za-z0-9_-]+\.[A-Za-z0-9_-]{43}', following):
                bad_core()
            content += action(request, f'/app/workspaces/{workspace_id}/integrations/orcid/continue', hidden('actor', str(session.user_id))
                              + hidden('revision', values['revision']) + hidden('cursor', following) + confirm('Read the next public DOI page'), 'Read next page')
        return ui(request, 'Public connector records', content + link(path(workspace_id), 'Read current connections'), row=row)

    @app.get('/api/ai/{connector}/callback')
    async def callback(request: Request, connector: str):
        if connector not in {'github', 'orcid'} or not https_enabled():
            raise HTTPException(404, 'Callback unavailable')
        destination = '/app/integrations'
        try:
            binding = request.cookies.get('__Host-thinkframe-compat-' + connector, '').split('.')
            if len(binding) != 3:
                raise ValueError('Callback binding unavailable')
            workspace = UUID(uid(binding[0]))
            destination = path(workspace)
            session, _ = await access(request, workspace)
            params = list(request.query_params.multi_items())
            fields = dict(params)
            state, code = fields.get('state', ''), fields.get('code', '')
            if (len(params) != len(fields) or set(fields) != {'state', 'code'}
                    or binding[1] != str(session.user_id) or not re.fullmatch(r'[A-Za-z0-9_-]{43}', state)
                    or not hmac.compare_digest(binding[2], state) or not 1 <= len(code) <= 256):
                raise ValueError('Callback changed')
            result = record(await invoke(session, 'POST', '/v1/' + connector + '-profile', {
                'workspace_id': str(workspace), 'operation': 'callback', 'state': state, 'code': code,
            }))
            if result.get('workspace_id') != str(workspace) or result.get('actor_id') != str(session.user_id):
                bad_core()
        except (ValueError, HTTPException):
            destination += '?handoff=unconfirmed'
        response = redirect(destination)
        response.delete_cookie('__Host-thinkframe-compat-' + connector, secure=True, httponly=True, samesite='lax', path='/')
        return response

    return summary
