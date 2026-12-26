'use client';

import { useEffect, useRef, useState } from 'react';
import { confirmedEntitlementView, entitlementChange, entitlementFeatures, entitlementLimitFields,
  type EntitlementChange, type EntitlementView } from '@/lib/entitlements';

const label = (value: string) => value.replaceAll('_', ' ');
const actions = ['define_plan', 'subscribe', 'withdraw_plan', 'configure_renewal', 'renew', 'restore', 'suspend', 'cancel', 'expire'] as const;
type Action = typeof actions[number];

export default function EntitlementsPanel({ workspace }: { workspace: string }) {
  const [view, setView] = useState<EntitlementView>();
  const [busy, setBusy] = useState(false);
  const [uncertain, setUncertain] = useState(false);
  const [notice, setNotice] = useState('');
  const [action, setAction] = useState<Action>('define_plan');
  const [plan, setPlan] = useState('');
  const [renewal, setRenewal] = useState('manual');
  const [review, setReview] = useState<EntitlementChange>();
  const [confirmed, setConfirmed] = useState(false);
  const current = useRef(workspace); current.current = workspace;
  const active = useRef(false);
  const request = useRef<AbortController | undefined>(undefined);
  useEffect(() => {
    active.current = true; setView(undefined); setPlan(''); setReview(undefined); setConfirmed(false);
    setUncertain(false); setBusy(false); setNotice('');
    return () => { active.current = false; request.current?.abort(); request.current = undefined; };
  }, [workspace]);
  const chosen = view?.plans.find((item) => item.plan_id === plan);
  const definition = chosen?.record.definition;
  const editable = !!view?.can_edit && !uncertain;
  const clearReview = () => { setReview(undefined); setConfirmed(false); };

  async function send(change?: EntitlementChange) {
    if (!active.current || request.current) return;
    const prior = view;
    if (change && (!editable || !confirmed || change !== review || !prior || change.revision !== prior.revision)) return;
    const controller = new AbortController(); request.current = controller; setBusy(true); setConfirmed(false);
    try {
      const response = await fetch('/api/ai/entitlements', { method: 'POST', cache: 'no-store', signal: controller.signal,
        headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ workspace_id: workspace, change: change ?? null }) });
      if (!response.ok) throw Error();
      const raw = (await response.json()).data;
      const result = confirmedEntitlementView(raw, workspace, prior?.actor_id ?? raw?.actor_id, change);
      if (!active.current || current.current !== workspace || request.current !== controller) return;
      setView(result); setUncertain(false); setReview(undefined);
      setNotice(change ? 'The exact entitlement command is confirmed. Current policy and shared billing revision are refreshed.' : 'Current workspace restrictions and retained usage loaded.');
    } catch {
      if (active.current && current.current === workspace && request.current === controller) {
        setReview(undefined);
        if (change) setUncertain(true); else setView(undefined);
        setNotice(change ? 'This change is unconfirmed. Refresh the current ledger before another decision; no retry was sent.' : 'Entitlements are unavailable for this session or workspace.');
      }
    } finally {
      if (request.current === controller) request.current = undefined;
      if (active.current && current.current === workspace) setBusy(false);
    }
  }

  function prepare(fields: FormData) {
    if (!editable || !view) return;
    try {
      const common = { action, id: crypto.randomUUID(), revision: view.revision, consent: true };
      let proposed: Record<string, unknown> = common;
      if (action === 'define_plan') {
        proposed = { ...common, definition: { plan_id: chosen?.plan_id ?? crypto.randomUUID(), name: fields.get('name'),
          seat_limit: Number(fields.get('seat_limit')), member_limit: Number(fields.get('member_limit')),
          max_period_days: Number(fields.get('max_period_days')),
          features: Object.fromEntries(entitlementFeatures.map((key) => [key, fields.has(key)])),
          limits: Object.fromEntries(entitlementLimitFields.map((field) => [field.key, Number(fields.get(field.key))])) } };
      } else {
        if (action === 'subscribe' || action === 'withdraw_plan') {
          if (!chosen) throw Error();
          proposed = { ...proposed, plan_id: chosen.plan_id, plan_revision: chosen.revision };
        }
        if (['subscribe', 'restore', 'renew', 'configure_renewal'].includes(action)) proposed = { ...proposed,
          period_days: Number(fields.get('period_days')), renewal_mode: renewal,
          renewal_until: renewal === 'automatic' ? fields.get('renewal_until') : null };
      }
      const parsed = entitlementChange.parse(proposed);
      setReview(parsed); setConfirmed(false); setNotice('Review the frozen command below. Saving requires a separate confirmation.');
    } catch { setReview(undefined); setConfirmed(false); setNotice('Complete all fields using whole resource units and a valid UTC renewal expiry.'); }
  }

  return <details>
    <summary>Workspace feature entitlements and subscription lifecycle</summary>
    <p>These owner-configured restrictions are additional backend admission limits. An active subscription does not authorize an operation, provider request or transfer of private context. Real payments remain disabled.</p>
    <button type="button" disabled={busy} onClick={() => void send()}>Refresh entitlements</button>
    <p role="status">{notice}</p>
    {view && <>
      <p>State: {label(view.state)} · Shared billing revision: {view.revision} · Workspace: {view.workspace_id}</p>
      {view.state === 'unmanaged' && <p>No entitlement subscription is configured. Existing workspace and execution policies still apply.</p>}
      <p>Members {view.members.members}, pending invitations {view.members.pending_members}; occupied seats {view.members.seats}, pending seats {view.members.pending_seats}.</p>
      {view.subscription && <>
        <h4>{view.subscription.definition.name}</h4>
        <p>Plan {view.subscription.plan_id} · Definition revision {view.subscription.definition_revision} · Subscription revision {view.subscription.revision}</p>
        <p>Member limit {view.subscription.definition.member_limit} · Seat limit {view.subscription.definition.seat_limit} · Expires {view.subscription.expires_at}</p>
        <p>Renewal: {view.subscription.renewal_mode} · Period {view.subscription.period_days} days · Authorized renewal end {view.subscription.renewal_until ?? 'No automatic renewal'}.</p>
        <p>Subscription definitions are immutable snapshots. Updating a plan definition does not replace this subscription.</p>
        <h4>Configured feature restrictions</h4>
        <ul>{entitlementFeatures.map((key) => <li key={key}>{label(key)}: {view.features?.[key] ? 'Enabled in the definition' : 'Restricted by the definition'}</li>)}</ul>
        <p>The lifecycle state above and current backend policy determine whether admission is available.</p>
        <h4>Usage ceilings</h4>
        <table><thead><tr><th>Resource</th><th>Ceiling</th></tr></thead><tbody>{entitlementLimitFields.map((field) =>
          <tr key={field.key}><th scope="row">{field.label}</th><td>{view.subscription!.definition.limits[field.key]}</td></tr>)}</tbody></table>
      </>}
      <h4>Current usage</h4>
      <p>UTC day {view.usage.utc_day} · UTC month {view.usage.utc_month} · Daily admissions {view.usage.daily_jobs} · Monthly admissions {view.usage.monthly_jobs} · Peak member daily admissions {view.usage.peak_member_daily_jobs}.</p>
      <p>Queued jobs {view.usage.queued_jobs} · Running jobs {view.usage.running_jobs}.</p>
      <p>Occupied operation slots {view.usage.occupied_operation_slots}. Internal graph coordinators are excluded from this operation-slot count.</p>
      <p>Resource figures below are conservative reserved capacity. Refunds, measured hardware utilization and independently reported provider usage are not inferred.</p>
      <p>History: {view.usage.resource_history}. Deleted reservations are not reconstructed. Compute scope: {view.usage.compute_scope}.</p>
      <dl>{Object.entries(view.usage.resources).map(([key, value]) => <div key={key}><dt>{label(key)}</dt><dd>{value}{key.endsWith('_ms') ? ' milliseconds' : key.includes('tokens') ? ' tokens' : ' jobs'}</dd></div>)}</dl>
      {view.remaining && <details><summary>Backend-reported remaining capacity</summary><p>Remaining capacity does not establish authorization or provider readiness.</p>
        <p>Members {view.remaining.members} · Seats {view.remaining.seats} · Daily jobs {view.remaining.daily_jobs} · Monthly jobs {view.remaining.monthly_jobs} · Operation slots {view.remaining.concurrent_jobs}</p>
        <dl>{Object.entries(view.remaining.resources).map(([key, value]) => <div key={key}><dt>{label(key)}</dt><dd>{value}{key.endsWith('_ms') ? ' milliseconds' : key.includes('tokens') ? ' tokens' : ' jobs'}</dd></div>)}</dl>
      </details>}
      <details><summary>Plan definitions and immutable administrative history</summary>
        <p>{view.history_complete ? 'Complete retained entitlement history.' : 'Most recent 100 entitlement records. Earlier immutable records remain in the ledger.'} Up to {view.definition_limit} distinct definitions can be retained.</p>
        <pre style={{ whiteSpace: 'pre-wrap', overflowWrap: 'anywhere' }}>{JSON.stringify({ plans: view.plans, history: view.history }, null, 2)}</pre>
      </details>
      {!view.can_edit && <p>Read-only access. Owner authority and the configured entitlement write switch are required for changes.</p>}
      {view.can_edit && <>
        <form key={workspace + ':' + action + ':' + plan + ':' + view.revision} onChange={clearReview}
          onSubmit={(event) => { event.preventDefault(); prepare(new FormData(event.currentTarget)); }}>
          <fieldset disabled={busy || !editable}>
            <legend>Prepare an owner decision</legend>
            <label>Action<select value={action} onChange={(event) => { setAction(event.target.value as Action); setRenewal('manual'); clearReview(); }}>
              {actions.map((item) => <option key={item} value={item}>{label(item)}</option>)}
            </select></label>
            {['define_plan', 'subscribe', 'withdraw_plan'].includes(action) && <label>Plan definition<select value={plan} onChange={(event) => { setPlan(event.target.value); clearReview(); }}>
              <option value="">{action === 'define_plan' ? 'Create a new definition' : 'Select an exact definition'}</option>
              {view.plans.map((item) => <option key={item.plan_id} value={item.plan_id}>{item.record.definition.name} · revision {item.revision} · {item.record.state}</option>)}
            </select></label>}
            {action === 'define_plan' && <>
              <label>Name<input name="name" required maxLength={80} defaultValue={definition?.name ?? ''} /></label>
              <label>Seat limit<input name="seat_limit" type="number" required min={1} max={100000} step={1} defaultValue={definition?.seat_limit ?? 1} /></label>
              <label>Member limit<input name="member_limit" type="number" required min={1} max={100000} step={1} defaultValue={definition?.member_limit ?? 1} /></label>
              <label>Maximum subscription period (days)<input name="max_period_days" type="number" required min={1} max={366} step={1} defaultValue={definition?.max_period_days ?? 30} /></label>
              <p>A new draft starts with restricted features and zero resource ceilings. Choose each permitted feature and ceiling explicitly.</p>
              {entitlementFeatures.map((key) => <label key={key} style={{ display: 'block' }}><input type="checkbox" name={key} defaultChecked={definition?.features[key] ?? false} />{label(key)}</label>)}
              {entitlementLimitFields.map((field) => <label key={field.key} style={{ display: 'block' }}>{field.label}<input name={field.key} type="number" required min={0} max={field.max} step={1} defaultValue={definition?.limits[field.key] ?? 0} /></label>)}
            </>}
            {['subscribe', 'restore', 'renew', 'configure_renewal'].includes(action) && <>
              <label>Period (days)<input name="period_days" type="number" required min={1} max={366} step={1} defaultValue={view.subscription?.period_days ?? 30} /></label>
              <label>Renewal mode<select value={renewal} onChange={(event) => { setRenewal(event.target.value); clearReview(); }}><option value="manual">Manual</option><option value="automatic">Automatic with an explicit end date</option></select></label>
              {renewal === 'automatic' && <label>Exact automatic renewal end (UTC ISO timestamp)<input name="renewal_until" required placeholder="YYYY-MM-DDTHH:mm:ssZ" maxLength={35} /></label>}
              <p>The backend enforces the selected definition’s maximum period and a bounded renewal end. Renewal never introduces new operation grants.</p>
            </>}
            <button type="submit">Review exact decision</button>
          </fieldset>
        </form>
        {review && <section aria-label="Exact entitlement decision">
          <h4>Confirm {label(review.action)}</h4>
          <p>Actor {view.actor_id} · Workspace {view.workspace_id} · Shared billing revision {review.revision}. Current reservations and existing billing history remain authoritative.</p>
          <pre style={{ whiteSpace: 'pre-wrap', overflowWrap: 'anywhere' }}>{JSON.stringify(review, null, 2)}</pre>
          <label><input type="checkbox" checked={confirmed} disabled={busy} onChange={(event) => setConfirmed(event.target.checked)} />I approve this exact policy and lifecycle change, including any displayed automatic renewal end.</label>
          <button type="button" disabled={busy || !editable || !confirmed} onClick={() => void send(review)}>Record confirmed entitlement decision</button>
        </section>}
      </>}
    </>}
  </details>;
}
