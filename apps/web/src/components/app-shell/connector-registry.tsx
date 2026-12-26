'use client';

import { useCallback, useEffect, useRef, useState } from 'react';
import { confirmedConnectors, connectorIds, githubConnection, type ConnectorEntry, type ConnectorRegistry, type ConnectorHandoff } from '@/lib/connectors';
import { connectionStatus } from '@/lib/gemini-connection';
import { researcher } from '@/lib/orcid';

const label = (value: string) => value.replaceAll('_', ' ');

export default function ConnectorRegistryPanel({workspace, actor, handoff}: {workspace: string; actor: string; handoff: ConnectorHandoff | null}) {
  const [view, setView] = useState<ConnectorRegistry | null>(null);
  const [selected, setSelected] = useState<string>(handoff?.connector ?? '');
  const [offset, setOffset] = useState(0);
  const [busy, setBusy] = useState(false);
  const [notice, setNotice] = useState('');
  const request = useRef<AbortController | null>(null);

  const fetchView = useCallback(async (controller: AbortController) => {
    const response = await fetch('/api/ai/connectors', {
      method: 'POST', cache: 'no-store', redirect: 'error',
      headers: {'Content-Type': 'application/json'}, signal: controller.signal,
      body: JSON.stringify({workspace_id: workspace, connector_id: selected || null, offset}),
    });
    if (!response.ok) throw Error();
    return confirmedConnectors((await response.json()).data, workspace, actor, selected || null);
  }, [workspace, actor, selected, offset]);

  const load = useCallback(async () => {
    request.current?.abort();
    const controller = new AbortController();
    request.current = controller;
    setBusy(true); setNotice(''); setView(null);
    try {
      const result = await fetchView(controller);
      if (!controller.signal.aborted && request.current === controller) setView(result);
    } catch {
      if (!controller.signal.aborted && request.current === controller) setNotice('Connection state could not be confirmed. Refresh before making a change.');
    } finally {
      if (request.current === controller) { request.current = null; setBusy(false); }
    }
  }, [fetchView]);

  useEffect(() => { void load(); return () => { request.current?.abort(); request.current = null; }; }, [load]);

  async function manage(entry: ConnectorEntry, operation: 'disconnect' | 'disable_sync' | 'reauthorize' | 'start') {
    if (request.current || !view) return;
    const supported = entry.definition.management_actions.find((action) => action.operation === operation && action.operator_enabled);
    if (!supported) return;
    const consent = operation === 'reauthorize'
      ? 'Replace the GitHub credential for ' + (entry.connection.identity_label ?? 'this account') + '? GitHub will require the same account. Automatic synchronization stops and needs new consent after replacement.'
      : operation === 'start' ? 'Start a ' + entry.definition.name + ' connection for this account and workspace? Review the requested public-only permissions on the provider page.'
      : operation === 'disable_sync' ? 'Stop automatic GitHub profile synchronization?'
      : 'Remove this workspace connection? Existing independent execution grants do not authorize a replacement credential.';
    if (!window.confirm(consent)) return;
    const controller = new AbortController(); request.current = controller; setBusy(true); setNotice('');
    try {
      let endpoint: string;
      let body: Record<string, unknown>;
      let method = 'POST';
      if (entry.id === 'github' || entry.id === 'orcid') {
        if (entry.id === 'orcid' && operation !== 'disconnect' && operation !== 'start') throw Error();
        endpoint = entry.id === 'github' ? '/api/ai/github' : '/api/ai/orcid';
        body = {workspace_id: workspace, operation, revision: entry.connection.revision};
        if (operation === 'reauthorize') {
          if (entry.connection.credential_revision === null) throw Error();
          body = {...body, credential_revision: entry.connection.credential_revision, consent: true};
        }
      } else if (entry.id === 'gemini' && operation === 'disconnect') {
        endpoint = '/api/ai/gemini-connection?workspaceId=' + encodeURIComponent(workspace);
        method = 'DELETE'; body = {revision: entry.connection.revision};
      } else throw Error();
      const response = await fetch(endpoint, {method, cache: 'no-store', redirect: 'error',
        headers: {'Content-Type': 'application/json', 'X-ThinkFrame-Actor': actor}, body: JSON.stringify(body), signal: controller.signal});
      if (!response.ok) throw Error();
      const raw = (await response.json()).data;
      if (entry.id === 'github') {
        const result = githubConnection.parse(raw);
        if (result.workspace_id !== workspace || result.actor_id !== actor) throw Error();
        if (operation === 'reauthorize' || operation === 'start') {
          if (!result.authorize_url || (operation === 'reauthorize' && !result.rotation_pending) || result.revision <= entry.connection.revision) throw Error();
          const target = new URL(result.authorize_url);
          if (target.origin !== 'https://github.com' || target.pathname !== '/login/oauth/authorize') throw Error();
          if (!controller.signal.aborted && request.current === controller) window.location.assign(target.href);
          return;
        }
        if ((operation === 'disconnect' && result.credential_state !== 'disconnected')
            || (operation === 'disable_sync' && result.auto_sync)) throw Error();
      } else if (entry.id === 'orcid') {
        const result = researcher.parse(raw);
        if (result.workspace_id !== workspace || result.actor_id !== actor) throw Error();
        if (operation === 'start') {
          if (!result.authorize_url || result.revision <= entry.connection.revision) throw Error();
          const target = new URL(result.authorize_url);
          if (target.origin !== 'https://orcid.org' || target.pathname !== '/oauth/authorize') throw Error();
          if (!controller.signal.aborted && request.current === controller) window.location.assign(target.href);
          return;
        }
        if (result.researcher !== null) throw Error();
      } else if (connectionStatus.parse(raw).state !== 'disconnected') throw Error();
      const result = await fetchView(controller);
      if (!controller.signal.aborted && request.current === controller) {
        setView(result);
        setNotice(operation === 'disconnect' ? 'Connection removal confirmed. Provider-side authorizations can be managed in your provider account.' : 'Automatic synchronization stopped.');
      }
    } catch {
      if (!controller.signal.aborted && request.current === controller) {
        setView(null); setNotice('The operation or refreshed state is unconfirmed. Refresh the registry before deciding whether to retry.');
      }
    } finally {
      if (request.current === controller) {request.current = null; setBusy(false);}
    }
  }

  const handedEntry = view?.entries.find((entry) => entry.id === handoff?.connector);
  const handoffCurrent = Boolean(handoff && handedEntry && handoff.actor_id === actor && handoff.workspace_id === workspace
    && handedEntry.connection.revision === handoff.revision
    && (handoff.intent === 'connect' || handedEntry.connection.credential_revision === handoff.credential_revision));

  return <section aria-label="Connector registry" aria-busy={busy}>
    <h3>Connections and capabilities</h3>
    <p>This view reads saved connection and activity records. Each execution still needs its own current authorization.</p>
    <label>Connector <select value={selected} disabled={busy} onChange={(event) => {setSelected(event.target.value); setOffset(0);}}>
      <option value="">All supported connectors</option>
      {connectorIds.map((id) => <option key={id} value={id}>{id}</option>)}
    </select></label>
    <button disabled={busy} onClick={() => void load()}>{busy ? 'Reading…' : 'Refresh saved state'}</button>
    <p role="status">{notice}</p>
    {handoff && <section aria-label="Native connection handoff">
      <h4>Review the native connection request</h4>
      <p>{handoff.connector} · {handoff.intent === 'connect' ? 'Connect account' : 'Replace credential'} · Connection revision {handoff.revision}{handoff.credential_revision !== undefined ? ' · Credential revision ' + handoff.credential_revision : ''}</p>
      <p>The signed-in account and selected workspace must match the native request. Opening this page does not start authorization.</p>
      {view && !handoffCurrent && <p role="alert">The requested connection revision is no longer current. Read the native connection state again before starting a new handoff.</p>}
      {handedEntry && handoffCurrent && <button disabled={busy || !handedEntry.definition.operator_enabled}
        onClick={() => void manage(handedEntry, handoff.intent === 'connect' ? 'start' : 'reauthorize')}>Review and continue {handedEntry.definition.name} authorization</button>}
    </section>}
    {view && <>
      <p>Snapshot {new Date(view.observed_at).toLocaleString()} · No remote health probe performed.</p>
      {view.entries.map((entry) => <article className="feedback" key={entry.id}>
        <h4>{entry.definition.name}</h4>
        <p>{label(entry.connection.state)}{entry.connection.identity_label ? ' · ' + entry.connection.identity_label : ''}</p>
        <p>Connection revision {entry.connection.revision} · Credential revision {entry.connection.credential_revision ?? 'Not applicable'}</p>
        <p>{entry.definition.credential_scope}</p>
        <p>Credential lifecycle: {label(entry.definition.credential_refresh)}.</p>
        <p>Health: {label(entry.health.status)} · {label(entry.health.evidence_source)} · {entry.health.observation_within_window ? 'Within observation window' : 'No current observation'}.</p>
        {entry.health.observed_at && <p>Observed {new Date(entry.health.observed_at).toLocaleString()} · {label(entry.health.last_outcome ?? 'unobserved')}</p>}
        {entry.connection.rotation_pending && <p role="status">Credential replacement is pending. Complete the existing provider handoff or refresh after it expires.</p>}
        <ul>{entry.definition.capabilities.map((capability) => <li key={capability.id}>
          <strong>{capability.label}</strong> · {capability.operator_enabled ? 'Configured' : 'Disabled'}{capability.automatic ? ' · Separate synchronization consent required' : ''}<p>{capability.boundary}</p>
        </li>)}</ul>
        {entry.synchronization.supported && <p>Automatic synchronization {entry.synchronization.enabled ? 'enabled' : 'off'} · {entry.synchronization.failures} consecutive failures{entry.synchronization.next_due_at ? ' · Next due ' + new Date(entry.synchronization.next_due_at).toLocaleString() : ''}</p>}
        {entry.id === 'gemini' && <p>Models with current independent route evidence: {entry.policy.models_with_current_route_evidence.join(', ') || 'None'}. Credential verification alone does not permit inference or transfer private context.</p>}
        {entry.id === 'github' && entry.connection.credential_stored && entry.definition.operator_enabled && <button disabled={busy || entry.connection.rotation_pending} onClick={() => void manage(entry, 'reauthorize')}>Replace GitHub credential</button>}
        {entry.id === 'github' && entry.synchronization.enabled && <button disabled={busy} onClick={() => void manage(entry, 'disable_sync')}>Stop automatic synchronization</button>}
        {((entry.id === 'github' || entry.id === 'gemini') && entry.connection.credential_stored || entry.id === 'orcid' && entry.connection.state === 'connected') &&
          <button disabled={busy} onClick={() => void manage(entry, 'disconnect')}>Disconnect {entry.definition.name}</button>}
      </article>)}
      <h4>Connection activity</h4>
      <p>Retained server audit and bounded caller activity. Caller-reported lookup activity does not establish verified provider health.</p>
      {!view.history.length && <p>No retained activity on this page.</p>}
      <ol start={offset + 1}>{view.history.map((event) => <li key={event.id + ':' + event.evidence_source}>
        {event.connector_id} · {label(event.event)} · {new Date(event.created_at).toLocaleString()}<p>{label(event.evidence_source)}{event.outcome ? ' · ' + label(event.outcome) : ''}{event.credential_revision !== null ? ' · Credential revision ' + event.credential_revision : ''}</p>
      </li>)}</ol>
      <button disabled={busy || offset === 0} onClick={() => setOffset(Math.max(0, offset - 50))}>Previous activity</button>
      <button disabled={busy || view.history_complete || offset >= 30000} onClick={() => setOffset(offset + 50)}>Older activity</button>
      {!view.history_complete && <p>More retained activity exists. Concurrent changes can shift subsequent pages.</p>}
    </>}
  </section>;
}
