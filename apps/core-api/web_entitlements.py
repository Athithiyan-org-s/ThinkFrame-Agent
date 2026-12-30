"""Compatibility forms for the authoritative workspace entitlement ledger.

The definition wizard fits the shared CSRF parser's sixteen-field ceiling.
Intermediate forms only carry drafts; only the final, explicitly confirmed
command is sent to the backend. No billing or execution policy is implemented
by these presentation routes.
"""

import json
import re
from uuid import UUID, uuid4

from fastapi import HTTPException, Request

FEATURES = ('chat', 'comparisons', 'agents', 'knowledge', 'workflows', 'tools',
            'local_inference', 'gemini_inference', 'speech', 'media', 'cpu_compute', 'gpu_compute')
LIMITS = (
    ('daily_jobs', 'Workspace jobs per UTC day', 100000),
    ('monthly_jobs', 'Workspace jobs per UTC month', 3100000),
    ('member_daily_jobs', 'Jobs per member per UTC day', 100000),
    ('concurrent_jobs', 'Queued and running jobs', 128),
    ('local_input_tokens_monthly', 'Local input token reservations per UTC month', 9007199254740991),
    ('local_output_tokens_monthly', 'Local output token reservations per UTC month', 9007199254740991),
    ('gemini_tokens_monthly', 'Gemini token reservations per UTC month', 9007199254740991),
    ('media_jobs_monthly', 'Media job reservations per UTC month', 3100000),
    ('cpu_time_reserved_ms_monthly', 'CPU reserved milliseconds per UTC month', 9007199254740991),
    ('gpu_time_reserved_ms_monthly', 'GPU reserved milliseconds per UTC month', 9007199254740991),
)


def install_entitlements(app, *, invoke, access, ui, action, hidden, read_form, redirect):
    from web_ai import e, record, rows, uid, invalid, bad_core, input_box, select, confirm, link

    def path(workspace):
        return '/app/workspaces/' + str(workspace) + '/billing/entitlements'

    def integer(value, low=0, high=9007199254740991):
        if not isinstance(value, str) or not re.fullmatch(r'[0-9]{1,16}', value) or not low <= int(value) <= high:
            invalid()
        return int(value)

    def view(value, workspace, actor, change=None):
        result = record(value)
        if (result.get('workspace_id') != str(workspace) or result.get('actor_id') != str(actor)
                or result.get('kind') != 'internal_execution_policy' or result.get('scope') != 'additional_workspace_restrictions'
                or result.get('payments_enabled') is not False or result.get('execution_granted') is not False
                or type(result.get('revision')) is not int or result['revision'] < 0
                or result.get('state') not in {'unmanaged', 'active', 'renewal_due', 'suspended', 'cancelled', 'expired'}
                or type(result.get('can_edit')) is not bool):
            bad_core()
        rows(result.get('plans'), 64)
        rows(result.get('history'), 100)
        if change and (result.get('command_id') != change['id'] or type(result.get('reused')) is not bool
                       or result['revision'] <= change['revision']):
            bad_core()
        return result

    async def read(session, workspace):
        return view(await invoke(session, 'POST', '/v1/entitlements', {'workspace_id': str(workspace)}), workspace, session.user_id)

    async def owner(request, workspace):
        session, row = await access(request, workspace, admin=True)
        result = await read(session, workspace)
        if row['role'] != 'owner' or not result['can_edit']:
            raise HTTPException(403, 'Owner entitlement changes are unavailable')
        return session, row, result

    def draft(value, result, actor):
        try:
            item = json.loads(value)
        except (TypeError, ValueError, RecursionError):
            invalid()
        if (not isinstance(item, dict) or set(item) != {'actor_id', 'workspace_id', 'change'}
                or item['actor_id'] != str(actor) or item['workspace_id'] != result['workspace_id']):
            invalid()
        change = record(item['change'])
        if (change.get('revision') != result['revision'] or change.get('consent') is not True
                or not isinstance(change.get('id'), str)):
            raise HTTPException(409, 'Shared billing revision changed. Read current entitlements and review again.')
        uid(change['id'])
        return item

    def review_page(request, row, result, bundle):
        target = path(result['workspace_id'])
        content = ('<p>Review this exact owner command. It is bound to the displayed actor, workspace, command identity and shared billing revision. '
                   'This changes workspace restrictions only; execution and private context transfer retain their own independent authorizations. Real payments remain disabled.</p>'
                   '<pre>' + e(json.dumps(bundle, indent=2)) + '</pre>')
        content += action(request, target + '/confirm', hidden('draft', json.dumps(bundle))
                          + confirm('Approve this exact entitlement decision, including any displayed automatic renewal end'), 'Record confirmed decision')
        return ui(request, 'Review entitlement decision', content + link(target, 'Discard and read current entitlements'), row=row)

    @app.get('/app/workspaces/{workspace_id}/billing/entitlements')
    async def entitlement_page(request: Request, workspace_id: UUID):
        session, row = await access(request, workspace_id, admin=True)
        result = await read(session, workspace_id)
        target = path(workspace_id)
        content = ('<p>Owner-configured backend restrictions. Active subscriptions do not authorize execution or transfer private context. Real payments remain disabled.</p>'
                   + link(target, 'Refresh entitlements') + '<p>State: ' + e(result['state']) + ' · Shared billing revision: ' + e(result['revision']) + '</p>')
        members = record(result['members'])
        content += '<p>Members ' + e(members['members']) + ', pending invitations ' + e(members['pending_members']) + '; seats ' + e(members['seats']) + ', pending seats ' + e(members['pending_seats']) + '.</p>'
        subscription = result.get('subscription')
        if subscription:
            subscription = record(subscription)
            definition = record(subscription['definition'])
            content += '<h2>' + e(definition['name']) + '</h2><p>Definition revision ' + e(subscription['definition_revision']) + ' · Subscription revision ' + e(subscription['revision']) + '</p>'
            content += '<p>Member limit ' + e(definition['member_limit']) + ' · Seat limit ' + e(definition['seat_limit']) + ' · Expires ' + e(subscription['expires_at']) + '</p>'
            content += '<p>Renewal ' + e(subscription['renewal_mode']) + ' · Period ' + e(subscription['period_days']) + ' days · Authorized end ' + e(subscription.get('renewal_until') or 'No automatic renewal') + '.</p>'
            content += '<h3>Configured feature restrictions</h3><p>Lifecycle state and current backend policy govern admission. Updating a definition does not replace this immutable subscription snapshot.</p><ul>'
            flags = record(result['features'])
            content += ''.join('<li>' + e(key.replace('_', ' ')) + ': ' + ('Enabled in definition' if flags.get(key) is True else 'Restricted in definition') + '</li>' for key in FEATURES) + '</ul>'
            ceilings = record(definition['limits'])
            content += '<h3>Usage ceilings</h3><ul>' + ''.join('<li>' + e(label) + ': ' + e(ceilings.get(key, 'Not reported')) + '</li>' for key, label, _ in LIMITS) + '</ul>'
        else:
            content += '<p>No entitlement subscription configured. Existing execution policies still apply.</p>'
        usage = record(result['usage'])
        if (usage.get('resource_basis') != 'conservative_reserved_capacity' or usage.get('refunds_applied') is not False
                or usage.get('hardware_utilization_inferred') is not False or usage.get('provider_usage_inferred') is not False):
            bad_core()
        content += '<h2>Current usage</h2><p>Conservative reserved capacity is reported separately from job counts. Refunds, hardware utilization and independently reported provider usage are not inferred.</p><pre>' + e(json.dumps(usage, indent=2)) + '</pre>'
        if result.get('remaining') is not None:
            content += '<h3>Backend-reported remaining capacity</h3><p>Remaining capacity does not establish execution authorization or provider readiness.</p><pre>' + e(json.dumps(result['remaining'], indent=2)) + '</pre>'
        if result.get('history_complete') is False:
            content += '<p>The history view contains the most recent 100 entitlement records. Earlier immutable records remain in the ledger.</p>'
        content += '<details><summary>Plan definitions and immutable administrative history</summary><pre>' + e(json.dumps({'plans': result['plans'], 'history': result['history']}, indent=2)) + '</pre></details>'
        if result['can_edit']:
            content += '<h2>Owner decisions</h2>' + link(target + '/define', 'Create a new plan definition')
            for plan in result['plans']:
                content += '<h3>' + e(plan['record']['definition']['name']) + ' · revision ' + e(plan['revision']) + ' · ' + e(plan['record']['state']) + '</h3>'
                content += link(target + '/define?plan_id=' + uid(plan['plan_id'], upstream=True), 'Prepare an immutable updated definition')
                for operation in ('subscribe', 'withdraw_plan'):
                    fields = hidden('operation', operation) + hidden('actor_id', str(session.user_id)) + hidden('revision', str(result['revision'])) + hidden('plan_id', plan['plan_id']) + hidden('plan_revision', str(plan['revision']))
                    if operation == 'subscribe':
                        fields += renewal_fields()
                    content += action(request, target + '/prepare', fields, 'Review ' + operation.replace('_', ' '))
            if subscription:
                for operation in ('configure_renewal', 'renew', 'restore', 'suspend', 'cancel', 'expire'):
                    fields = hidden('operation', operation) + hidden('actor_id', str(session.user_id)) + hidden('revision', str(result['revision']))
                    if operation in ('configure_renewal', 'renew', 'restore'):
                        fields += renewal_fields(subscription['period_days'])
                    content += action(request, target + '/prepare', fields, 'Review ' + operation.replace('_', ' '))
        else:
            content += '<p>Read only. Owner authority and the entitlement write switch are required.</p>'
        return ui(request, 'Workspace entitlements', content + link('/app/workspaces/' + str(workspace_id) + '/billing', 'Internal invoices'), row=row)

    def renewal_fields(period=30):
        return (input_box('Subscription period (days)', 'period_days', period, kind='number', min_value=1, max_value=366)
                + select('Renewal mode', 'renewal_mode', ('manual', 'automatic'), 'manual')
                + '<label>Exact automatic renewal end (UTC ISO timestamp; leave empty for manual)<input name="renewal_until" maxlength="35" placeholder="YYYY-MM-DDTHH:mm:ssZ"></label>')

    @app.get('/app/workspaces/{workspace_id}/billing/entitlements/define')
    async def definition_page(request: Request, workspace_id: UUID, plan_id: UUID | None = None):
        session, row, result = await owner(request, workspace_id)
        plan = next((p for p in result['plans'] if p['plan_id'] == str(plan_id)), None) if plan_id else None
        if plan_id and plan is None:
            raise HTTPException(404, 'Plan definition unavailable')
        definition = plan['record']['definition'] if plan else {'plan_id': str(uuid4()), 'name': '', 'seat_limit': 1, 'member_limit': 1, 'max_period_days': 30,
                                                               'features': {key: False for key in FEATURES}, 'limits': {key: 0 for key, _, _ in LIMITS}}
        bundle = {'actor_id': str(session.user_id), 'workspace_id': str(workspace_id), 'change': {'id': str(uuid4()), 'revision': result['revision'], 'consent': True, 'action': 'define_plan', 'definition': definition}}
        fields = hidden('draft', json.dumps(bundle)) + input_box('Plan name', 'name', definition['name'], limit=80)
        for key, label, high in (('seat_limit', 'Seat limit', 100000), ('member_limit', 'Member limit', 100000), ('max_period_days', 'Maximum subscription period (days)', 366)):
            fields += input_box(label, key, definition[key], kind='number', min_value=1, max_value=high)
        content = '<p>Step 1 of 3. Changes create an immutable definition. Existing subscription snapshots remain unchanged.</p>'
        return ui(request, 'Plan definition details', content + action(request, path(workspace_id) + '/features', fields, 'Choose feature restrictions'), row=row)

    @app.post('/app/workspaces/{workspace_id}/billing/entitlements/features')
    async def definition_features(request: Request, workspace_id: UUID):
        values = await read_form(request)
        session, row, result = await owner(request, workspace_id)
        if set(values) != {'draft', 'name', 'seat_limit', 'member_limit', 'max_period_days'}:
            invalid()
        bundle = draft(values['draft'], result, session.user_id)
        definition = record(bundle['change'].get('definition'))
        name = values['name'].strip()
        if not 1 <= len(name) <= 80 or any(ord(char) < 32 or ord(char) == 127 for char in name):
            invalid()
        definition.update(name=name, seat_limit=integer(values['seat_limit'], 1, 100000),
                          member_limit=integer(values['member_limit'], 1, 100000), max_period_days=integer(values['max_period_days'], 1, 366))
        if definition['member_limit'] < definition['seat_limit']:
            invalid()
        fields = hidden('draft', json.dumps(bundle))
        flags = record(definition['features'])
        for key in FEATURES:
            fields += select(key.replace('_', ' '), key, ('restricted', 'enabled'), 'enabled' if flags.get(key) is True else 'restricted')
        return ui(request, 'Plan feature restrictions', '<p>Step 2 of 3. Select every feature explicitly. No execution permission is granted by this draft.</p>'
                  + action(request, path(workspace_id) + '/limits', fields, 'Choose resource ceilings'), row=row)

    @app.post('/app/workspaces/{workspace_id}/billing/entitlements/limits')
    async def definition_limits(request: Request, workspace_id: UUID):
        values = await read_form(request)
        session, row, result = await owner(request, workspace_id)
        if set(values) != {'draft', *FEATURES} or any(values[key] not in {'restricted', 'enabled'} for key in FEATURES):
            invalid()
        bundle = draft(values['draft'], result, session.user_id)
        definition = record(bundle['change'].get('definition'))
        definition['features'] = {key: values[key] == 'enabled' for key in FEATURES}
        fields = hidden('draft', json.dumps(bundle))
        limits = record(definition['limits'])
        for key, label, high in LIMITS:
            fields += input_box(label, key, limits.get(key, 0), kind='number', min_value=0, max_value=high)
        return ui(request, 'Plan resource ceilings', '<p>Step 3 of 3. Enter whole units. Zero pauses admission for that resource. Reserved milliseconds do not measure hardware utilization.</p>'
                  + action(request, path(workspace_id) + '/review-definition', fields, 'Review exact definition'), row=row)

    @app.post('/app/workspaces/{workspace_id}/billing/entitlements/review-definition')
    async def definition_review(request: Request, workspace_id: UUID):
        values = await read_form(request)
        session, row, result = await owner(request, workspace_id)
        if set(values) != {'draft', *(key for key, _, _ in LIMITS)}:
            invalid()
        bundle = draft(values['draft'], result, session.user_id)
        definition = record(bundle['change'].get('definition'))
        definition['limits'] = {key: integer(values[key], 0, high) for key, _, high in LIMITS}
        return review_page(request, row, result, bundle)

    @app.post('/app/workspaces/{workspace_id}/billing/entitlements/prepare')
    async def prepare_lifecycle(request: Request, workspace_id: UUID):
        values = await read_form(request)
        session, row, result = await owner(request, workspace_id)
        operation = values.get('operation')
        if values.get('actor_id') != str(session.user_id) or integer(values.get('revision')) != result['revision']:
            raise HTTPException(409, 'Actor or shared billing revision changed. Review current entitlements.')
        change = {'id': str(uuid4()), 'revision': result['revision'], 'consent': True, 'action': operation}
        expected = {'operation', 'actor_id', 'revision'}
        if operation in {'subscribe', 'withdraw_plan'}:
            expected |= {'plan_id', 'plan_revision'}
            selected = next((p for p in result['plans'] if p['plan_id'] == values.get('plan_id') and p['revision'] == integer(values.get('plan_revision'))), None)
            if not selected:
                raise HTTPException(409, 'Plan definition changed. Review current plans.')
            change.update(plan_id=selected['plan_id'], plan_revision=selected['revision'])
        elif operation not in {'restore', 'renew', 'configure_renewal', 'suspend', 'cancel', 'expire'}:
            invalid()
        if operation in {'subscribe', 'restore', 'renew', 'configure_renewal'}:
            expected |= {'period_days', 'renewal_mode', 'renewal_until'}
            if values.get('renewal_mode') not in {'manual', 'automatic'}:
                invalid()
            until = values.get('renewal_until', '').strip()
            if (values['renewal_mode'] == 'manual' and until) or (values['renewal_mode'] == 'automatic' and not until):
                invalid()
            change.update(period_days=integer(values.get('period_days'), 1, 366), renewal_mode=values['renewal_mode'], renewal_until=until or None)
        if set(values) != expected:
            invalid()
        return review_page(request, row, result, {'actor_id': str(session.user_id), 'workspace_id': str(workspace_id), 'change': change})

    @app.post('/app/workspaces/{workspace_id}/billing/entitlements/confirm')
    async def confirm_change(request: Request, workspace_id: UUID):
        values = await read_form(request)
        session, row, result = await owner(request, workspace_id)
        if set(values) != {'draft', 'confirm'} or values.get('confirm') != 'yes':
            raise HTTPException(403, 'Explicit owner confirmation required')
        bundle = draft(values['draft'], result, session.user_id)
        try:
            response = await invoke(session, 'POST', '/v1/entitlements', {'workspace_id': str(workspace_id), 'change': bundle['change']})
            view(response, workspace_id, session.user_id, bundle['change'])
        except HTTPException:
            return ui(request, 'Entitlement decision unconfirmed', '<p>The command is unconfirmed. Read current entitlements before another decision; no retry was sent.</p>' + link(path(workspace_id), 'Read current entitlements'), row=row)
        return redirect(path(workspace_id))
