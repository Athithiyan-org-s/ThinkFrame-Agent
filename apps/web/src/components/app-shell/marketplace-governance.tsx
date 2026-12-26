'use client';
import { useEffect, useRef, useState } from 'react';
import { versions, type Version } from '@/lib/library';
import { confirmedMarketplace, marketplaceChange, marketplaceCommand, type MarketplaceChange, type MarketplaceCommand,
  type MarketplaceEntry, type MarketplaceView } from '@/lib/marketplace';
import TemplateContents from './template-contents';

export default function MarketplaceGovernance({ workspace, kind }: { workspace: string; kind: 'agent' | 'workflow' }) {
  const [view, setView] = useState<MarketplaceView>();
  const [query, setQuery] = useState('');
  const [page, setPage] = useState<MarketplaceCommand>();
  const [draft, setDraft] = useState<MarketplaceEntry>();
  const [action, setAction] = useState<MarketplaceChange['action']>('share_users');
  const [reason, setReason] = useState('');
  const [recipients, setRecipients] = useState<string[]>([]);
  const [groupID, setGroupID] = useState('');
  const [expires, setExpires] = useState('');
  const [pending, setPending] = useState<{ command: MarketplaceCommand; entry: MarketplaceEntry; version?: Version; actor: string }>();
  const [confirmed, setConfirmed] = useState(false);
  const [busy, setBusy] = useState(false);
  const [notice, setNotice] = useState('');
  const identity = workspace + ':' + kind;
  const current = useRef(identity); current.current = identity;
  const active = useRef(false), request = useRef<AbortController | undefined>(undefined);
  useEffect(() => {
    active.current = true; setView(undefined); setPage(undefined); setDraft(undefined); setPending(undefined); setConfirmed(false); setBusy(false); setNotice('');
    return () => { active.current = false; request.current?.abort(); request.current = undefined; };
  }, [identity]);
  function invalidate() { setPending(undefined); setConfirmed(false); }
  async function post(command: unknown, controller: AbortController) {
    const response = await fetch('/api/ai/library', { method: 'POST', cache: 'no-store', headers: { 'Content-Type': 'application/json' },
      signal: controller.signal, body: JSON.stringify(command) });
    if (!response.ok) throw Error();
    return (await response.json()).data;
  }
  async function load(command: MarketplaceCommand, expectedActor = view?.actor_id) {
    if (!active.current || request.current || (command.change && (!confirmed || pending?.command !== command))) return;
    const controller = new AbortController(); request.current = controller; setBusy(true); setConfirmed(false);
    try {
      const raw = await post(command, controller);
      const next = confirmedMarketplace(raw, command, expectedActor ?? raw?.actor_id);
      if (!active.current || current.current !== identity || request.current !== controller) return;
      setView(next); setPage({ ...command, change: undefined }); setDraft(undefined); setPending(undefined);
      setNotice(command.change ? 'Exact command receipt confirmed. The refreshed listing is authoritative. Existing installed copies retain their own private versions.' : 'Current author and administrator scope loaded.');
    } catch {
      if (active.current && current.current === identity) { setView(undefined); setDraft(undefined); setPending(undefined); setNotice('Decision or listing unconfirmed. Read current governance history before another decision; no mutation retry was sent.'); }
    } finally {
      if (request.current === controller) request.current = undefined;
      if (active.current && current.current === identity) setBusy(false);
    }
  }
  function browse(start = 0) { return marketplaceCommand.parse({ operation: 'marketplace_governance', workspace_id: workspace, kind, action: 'list', query, offset: start }); }
  function select(entry: MarketplaceEntry, nextAction: MarketplaceChange['action']) {
    setDraft(entry); setAction(nextAction); setReason(''); setRecipients([]); setGroupID(''); setExpires(''); invalidate();
  }
  async function review() {
    if (!view || !draft || busy || request.current) return;
    const actor = view.actor_id, target = ['restrict', 'restore'].includes(action) ? draft.listing : draft;
    const group = view.groups.find((item) => item.id === groupID);
    let command: MarketplaceCommand;
    try {
      const change = marketplaceChange.parse({ id: crypto.randomUUID(), action, publisher: draft.publisher, source_id: draft.source_id,
        source_revision: target.source_revision, fingerprint: target.fingerprint, listing_revision: draft.listing.revision, consent: true, reason,
        ...(['publish', 'share_users', 'share_group'].includes(action) ? {
          recipients: action === 'share_users' ? recipients : [], group_id: action === 'share_group' ? group?.id : null,
          group_revision: action === 'share_group' ? group?.revision : null, members_digest: action === 'share_group' ? group?.members_digest : null,
          expires_at: action === 'publish' ? null : new Date(expires).toISOString(),
        } : {}) });
      command = marketplaceCommand.parse({ ...browse(), change });
    } catch { setNotice('Choose the displayed audience, an explicit expiry for private sharing and a reason of 1–200 characters.'); return; }
    invalidate();
    if (!draft.own || ['restrict', 'restore'].includes(action)) { setPending({ command, entry: draft, actor }); return; }
    const controller = new AbortController(); request.current = controller; setBusy(true);
    try {
      const history = versions.parse(await post({ operation: 'history', workspace_id: workspace, kind, id: draft.source_id, offset: 0 }, controller));
      const version = history[0];
      if (!version || version.actor_id !== actor || version.workspace_id !== workspace || version.kind !== kind || version.id !== draft.source_id ||
        version.revision !== draft.source_revision || history.some((row) => row.id !== draft.source_id || row.actor_id !== actor || row.workspace_id !== workspace || row.kind !== kind)) throw Error();
      if (!active.current || current.current !== identity || request.current !== controller) return;
      setPending({ command, entry: draft, version, actor }); setNotice('Exact current owned definition loaded. Review its complete content and audience before confirming.');
    } catch {
      if (active.current && current.current === identity) { setPending(undefined); setNotice('The owned source version changed or is unavailable. Refresh governance before another decision.'); }
    } finally {
      if (request.current === controller) request.current = undefined;
      if (active.current && current.current === identity) setBusy(false);
    }
  }
  return <details>
    <summary>Publication, private sharing and marketplace governance</summary>
    <p>Only the current author can publish or privately share an owned template. Administrators can restrict a listing. Restoring a restriction leaves the listing withdrawn until its author publishes or shares it again. Definitions are untrusted data; no credentials, private context access or execution grants transfer.</p>
    <fieldset disabled={busy}>
      <legend>Author and administrator records</legend>
      <label>Title or project<input maxLength={80} value={query} onChange={(event) => { setQuery(event.target.value); setView(undefined); setDraft(undefined); invalidate(); }} /></label>
      <button type="button" onClick={() => void load(browse())}>Read publication and sharing records</button>
      <p role="status">{notice}</p>
      {view && <>
        <p>Actor {view.actor_id} · Workspace {workspace}. Administrator controls: {view.can_admin ? 'available in this scope' : 'unavailable'}.</p>
        {!view.entries.length && <p>No matching retained definitions.</p>}
        {view.entries.map((entry) => <details key={entry.publisher + entry.source_id}>
          <summary>{entry.project} / {entry.title} · source v{entry.source_revision} · {entry.listing.status}</summary>
          <p>Author {entry.publisher} · listing revision {entry.listing.revision} · visibility {entry.listing.visibility} · expiry {entry.listing.expires_at ?? 'none'}.</p>
          <pre style={{ whiteSpace: 'pre-wrap', overflowWrap: 'anywhere' }}>{JSON.stringify({ manifest: entry.manifest, listing: entry.listing }, null, 2)}</pre>
          {entry.can_manage && <>
            {view.can_admin && <button type="button" disabled={!entry.manifest.supported || entry.listing.blocked} onClick={() => select(entry, 'publish')}>Review workspace publication</button>}
            <button type="button" disabled={!entry.manifest.supported || entry.listing.blocked} onClick={() => select(entry, 'share_users')}>Review selected recipients</button>
            <button type="button" disabled={!entry.manifest.supported || entry.listing.blocked || !view.groups.length} onClick={() => select(entry, 'share_group')}>Review private project group</button>
            <button type="button" onClick={() => select(entry, 'withdraw')}>Review withdrawal</button>
          </>}
          {entry.can_moderate && <button type="button" onClick={() => select(entry, entry.listing.blocked ? 'restore' : 'restrict')}>Review {entry.listing.blocked ? 'restoration' : 'restriction'}</button>}
          <button type="button" onClick={() => void load(marketplaceCommand.parse({ ...browse(), action: 'history', query: '', publisher: entry.publisher, source_id: entry.source_id, offset: 0 }))}>Read immutable governance history</button>
        </details>)}
        {page && <>
          {page.offset > 0 && <button type="button" onClick={() => void load({ ...page, offset: Math.max(0, page.offset - (page.action === 'history' ? 50 : 30)) })}>Previous records</button>}
          {(page.action === 'history' ? !view.history_complete : view.entries.length === 30 || !view.recipients_complete) && page.offset + (page.action === 'history' ? 50 : 30) <= 30000 &&
            <button type="button" onClick={() => void load({ ...page, offset: page.offset + (page.action === 'history' ? 50 : 30) })}>Next records and authorized contacts</button>}
        </>}
        <details><summary>Governance history · {view.history_complete ? 'complete for this selected page range' : 'more retained records available'}</summary><pre style={{ whiteSpace: 'pre-wrap', overflowWrap: 'anywhere' }}>{JSON.stringify(view.history, null, 2)}</pre></details>
      </>}
      {draft && view && <section aria-label="Prepare marketplace decision">
        <h4>{action} · {draft.title}</h4>
        <label>Reason<input maxLength={200} value={reason} onChange={(event) => { setReason(event.target.value); invalidate(); }} /></label>
        {action === 'share_users' && <>
          <p>Select 1–25 authorized contacts. IDs and shared project names are shown without exposing private profiles. {view.recipients_complete ? '' : 'This is a bounded contact page; load further records to see more.'}</p>
          {view.recipients.map((person) => <label key={person.id}><input type="checkbox" checked={recipients.includes(person.id)} disabled={recipients.length >= 25 && !recipients.includes(person.id)}
            onChange={(event) => { setRecipients(event.target.checked ? [...recipients, person.id] : recipients.filter((id) => id !== person.id)); invalidate(); }} />
            {person.id} · {person.groups.map((id) => view.groups.find((group) => group.id === id)?.name ?? id).join(', ') || 'workspace contact'}</label>)}
        </>}
        {action === 'share_group' && <label>Existing private project group<select value={groupID} onChange={(event) => { setGroupID(event.target.value); invalidate(); }}>
          <option value="">Choose a reviewed group</option>{view.groups.map((group) => <option key={group.id} value={group.id}>{group.name} · revision {group.revision} · {group.members.length} members</option>)}
        </select></label>}
        {action === 'share_group' && groupID && <pre>{JSON.stringify(view.groups.find((group) => group.id === groupID), null, 2)}</pre>}
        {['share_users', 'share_group'].includes(action) && <label>Private sharing expiry in your local time, within 30 days<input type="datetime-local" value={expires} onChange={(event) => { setExpires(event.target.value); invalidate(); }} /></label>}
        <button type="button" disabled={!reason.trim()} onClick={() => void review()}>Prepare exact decision</button>
      </section>}
      {pending && <section aria-label="Confirm marketplace decision">
        <h4>Confirm exact {pending.command.change!.action}</h4>
        <p>Actor {pending.actor} · Workspace {workspace}. Private group membership changes require renewed sharing. Existing installed copies are retained after withdrawal. Administrative restoration grants no publication or execution permission.</p>
        {pending.version && <><TemplateContents version={pending.version} /><pre style={{ whiteSpace: 'pre-wrap', overflowWrap: 'anywhere' }}>{JSON.stringify(pending.version, null, 2)}</pre></>}
        <pre style={{ whiteSpace: 'pre-wrap', overflowWrap: 'anywhere' }}>{JSON.stringify({ command: pending.command, manifest: pending.entry.manifest, current_listing: pending.entry.listing }, null, 2)}</pre>
        <label><input type="checkbox" checked={confirmed} onChange={(event) => setConfirmed(event.target.checked)} />I confirm this exact version, fingerprint, listing revision, audience, expiry and reason.</label>
        <button type="button" disabled={!confirmed} onClick={() => void load(pending.command, pending.actor)}>Submit confirmed decision</button>
      </section>}
    </fieldset>
  </details>;
}
