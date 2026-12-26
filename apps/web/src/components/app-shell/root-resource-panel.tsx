'use client';

import { useEffect, useRef, useState } from 'react';
import { rootLimits, rootResourceFields, rootResourceView, type RootLimits, type RootResourceView } from '@/lib/workflows';

const label = (value: string) => value.replaceAll('_', ' ');
const amount = (value: number | null, unit: string) => value === null ? 'Not reported' :
  String(value) + ' ' + unit + (unit === 'milliseconds' ? ' (' + String(value / 1000) + ' seconds)' : '');

export default function RootResourcePanel({ workspace, actor, root, graphDigest }: {
  workspace: string; actor: string; root: string; graphDigest?: string;
}) {
  const [view, setView] = useState<RootResourceView>();
  const [draft, setDraft] = useState<Partial<Record<keyof RootLimits, string>>>({});
  const [confirmed, setConfirmed] = useState(false);
  const [busy, setBusy] = useState(false);
  const [uncertain, setUncertain] = useState(false);
  const [notice, setNotice] = useState('');
  const identity = workspace + ':' + actor + ':' + root;
  const current = useRef(identity); current.current = identity;
  const active = useRef(false);
  const request = useRef<AbortController | undefined>(undefined);
  useEffect(() => {
    active.current = true; setView(undefined); setDraft({}); setConfirmed(false); setUncertain(false); setBusy(false); setNotice('');
    return () => { active.current = false; request.current?.abort(); request.current = undefined; };
  }, [identity]);

  const parsed = rootLimits.safeParse(Object.fromEntries(rootResourceFields.map((field) => [field.key,
    draft[field.key]?.trim() ? Number(draft[field.key]) : undefined])));
  const editable = !!view && view.budget_revision < 64 && !uncertain;

  async function send(action: 'read' | 'configure') {
    if (request.current || !active.current) return;
    const reviewed = view;
    const requested = parsed.success ? parsed.data : undefined;
    const mutation = action === 'configure';
    if (mutation && (!editable || !reviewed || !confirmed || !requested)) return;
    const controller = new AbortController(); request.current = controller;
    setBusy(true); setConfirmed(false); setNotice(mutation ? 'Submitting the reviewed resource ceilings…' : 'Reading objective resource records…');
    try {
      const response = await fetch('/api/ai/workflows', {
        method: 'POST', cache: 'no-store', signal: controller.signal, headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ operation: 'root_resources', workspace_id: workspace, root_id: root, action,
          ...(mutation ? { expected_revision: reviewed!.budget_revision, expected_digest: reviewed!.budget_digest,
            limits: requested, consent: true } : {}) }),
      });
      if (!response.ok) {
        if (active.current && current.current === identity && [401, 403].includes(response.status)) setView(undefined);
        throw Error();
      }
      const result = rootResourceView.parse((await response.json()).data);
      if (result.workspace_id !== workspace || result.actor_id !== actor || result.root_id !== root) {
        if (active.current && current.current === identity) { setView(undefined); setDraft({}); }
        throw Error();
      }
      if (mutation && (result.budget_revision !== reviewed!.budget_revision + 1 || rootResourceFields.some((field) =>
            result.limits.find((row) => row.resource === field.resource && row.unit === (field.scale === 1000 ? 'milliseconds' : field.unit))?.ceiling !== requested![field.key] * field.scale))) throw Error();
      if (!active.current || current.current !== identity || request.current !== controller) return;
      setView(result); setUncertain(false);
      setDraft(Object.fromEntries(rootResourceFields.map((field) => {
        const limit = result.limits.find((row) => row.resource === field.resource && row.unit === (field.scale === 1000 ? 'milliseconds' : field.unit));
        return [field.key, limit && Number.isInteger(limit.ceiling / field.scale) ? String(limit.ceiling / field.scale) : ''];
      })));
      setNotice(mutation ? 'Resource budget revision confirmed. Current reservations and remaining capacity are refreshed. Existing operation reviews may need renewal.' : 'Authoritative resource records loaded.');
    } catch {
      if (active.current && current.current === identity && request.current === controller) {
        if (mutation) setUncertain(true);
        setNotice(mutation ? 'Budget change is unconfirmed or reservations changed. Read current resources before another change; no retry was sent.' : 'Resource records are unavailable for this objective and session.');
      }
    } finally {
      if (request.current === controller) request.current = undefined;
      if (active.current && current.current === identity) setBusy(false);
    }
  }

  return <details>
    <summary>Objective resources and budget ceilings</summary>
    <p>Reserved capacity, process-slot occupancy, observed durations and independently reported provider usage use separate units. Missing observations remain unavailable. Hardware utilization is not reported by this ledger.</p>
    <button type="button" disabled={busy} onClick={() => void send('read')}>Read current resources</button>
    <p role="status">{notice}</p>
    {view && <>
      <p>Objective: {view.root_id} · Observed: {view.observed_at} · Budget revision: {view.budget_revision}</p>
      {view.media_history_uncertain && <p>Retained media history contains unresolved accounting. Some historical usage cannot yet be established; its resource holds remain in force.</p>}
      <details><summary>Graph and budget identity</summary><p>{view.graph_digest ?? 'Graph not bound'}</p><p>{view.budget_digest}</p></details>
      {graphDigest && view.graph_digest !== graphDigest && <p>The resource snapshot belongs to a newer or different graph revision. Refresh graph activity before reviewing another operation.</p>}
      <h4>Root ceilings and retained reservations</h4>
      <table><thead><tr><th>Resource</th><th>Ceiling</th><th>Reserved</th><th>Remaining</th><th>Overcommitted</th></tr></thead>
        <tbody>{view.limits.map((row) => <tr key={row.resource + ':' + row.unit}>
          <th scope="row">{label(row.resource)}</th><td>{amount(row.ceiling, row.unit)}</td><td>{amount(row.reserved, row.unit)}</td><td>{amount(row.remaining, row.unit)}</td><td>{amount(row.overcommitted, row.unit)}</td>
        </tr>)}</tbody></table>
      <form onSubmit={(event) => { event.preventDefault(); void send('configure'); }}>
        <fieldset disabled={busy || !editable}>
          <legend>Review a resource budget revision</legend>
          <p>These ceilings govern this objective. Execution and context transfer still require their own exact authorization. The backend rejects stale revisions, changed reservations and ceilings below outstanding holds.</p>
          {rootResourceFields.map((field) => <label key={field.key} style={{ display: 'block' }}>
            {field.label} ({field.unit})
            <input type="number" required step="1" min={field.minimum} max={field.maximum} value={draft[field.key] ?? ''}
              onChange={(event) => { setDraft((values) => ({ ...values, [field.key]: event.target.value })); setConfirmed(false); }} />
          </label>)}
          {parsed.success && <table><caption>Exact proposed ceilings</caption><thead><tr><th>Resource</th><th>Current</th><th>Proposed</th></tr></thead>
            <tbody>{rootResourceFields.map((field) => {
              const currentLimit = view.limits.find((row) => row.resource === field.resource);
              return <tr key={field.key}><th scope="row">{field.label}</th>
                <td>{currentLimit ? String(currentLimit.ceiling / field.scale) + ' ' + field.unit : 'Not reported'}</td>
                <td>{parsed.data[field.key]} {field.unit}</td></tr>;
            })}</tbody></table>}
          <label><input type="checkbox" checked={confirmed} onChange={(event) => setConfirmed(event.target.checked)} />
            Apply these exact seven ceilings to objective {root}, using the displayed budget revision and reservation digest.</label>
          <button disabled={!confirmed || !parsed.success}>Confirm resource budget revision</button>
        </fieldset>
      </form>
      {view.budget_revision >= 64 && <p>The retained budget revision limit has been reached. Resource reporting remains available.</p>}
      <h4>Usage by evidence source</h4>
      <p>Totals cover retained records. A partially observed total includes only records with observations; its missing-record count remains visible.</p>
      <table><thead><tr><th>Resource</th><th>Evidence basis</th><th>Reserved</th><th>Observed</th><th>Unobserved records</th></tr></thead>
        <tbody>{view.totals.map((row) => <tr key={row.resource + ':' + row.unit + ':' + row.basis}>
          <th scope="row">{label(row.resource)}</th><td>{label(row.basis)}</td><td>{amount(row.reserved, row.unit)}</td>
          <td>{amount(row.observed, row.unit)}</td><td>{row.unobserved_records} of {row.records}</td>
        </tr>)}</tbody></table>
      {!view.totals.length && <p>No retained resource records were reported.</p>}
      <details><summary>Attribution records ({view.records.length} of {view.records_total})</summary>
        {view.records_truncated && <p>The detail view is bounded to 512 retained records. Totals include all retained records.</p>}
        <p>Evidence digests identify the measured prompt, registered compute route or independently verified provider cost receipt according to each record’s basis.</p>
        <table><thead><tr><th>Node / job</th><th>Resource / basis</th><th>Reserved</th><th>Observed</th><th>State / attempt / fence</th><th>Device</th><th>Evidence digest</th></tr></thead>
          <tbody>{view.records.map((row) => <tr key={row.key}>
            <th scope="row">{row.node}<br />{row.job_id}</th><td>{label(row.resource)} · {label(row.basis)}</td>
            <td>{amount(row.reserved, row.unit)}</td><td>{amount(row.observed, row.unit)}</td>
            <td>{label(row.state)} · {row.attempt ?? 'Not reported'} · {row.fence ?? 'Not reported'}</td>
            <td>{row.device ?? 'Not reported'}</td><td style={{ overflowWrap: 'anywhere' }}>{row.receipt_digest ?? 'Not reported'}</td>
          </tr>)}</tbody></table>
      </details>
    </>}
  </details>;
}
