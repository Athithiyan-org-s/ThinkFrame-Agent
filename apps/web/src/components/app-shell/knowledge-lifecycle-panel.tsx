'use client';

import { forwardRef, useEffect, useImperativeHandle, useRef, useState } from 'react';
import { confirmedKnowledgeLifecycle, knowledgeLifecycleCommand, type KnowledgeLifecycleCommand, type KnowledgeLifecycleReport, type KnowledgeSource } from '@/lib/knowledge-lifecycle';

type Target = { source_kind: 'document' | 'memory'; source_id: string };
type Cursor = NonNullable<KnowledgeLifecycleReport['next_cursor']>;
export type KnowledgeLifecycleHandle = { readTarget: (target: Target & { ordinal?: number }) => void };
const KnowledgeLifecyclePanel = forwardRef<KnowledgeLifecycleHandle, { workspace: string; actor: string; onChanged?: () => Promise<void>; onBusy?: (busy: boolean) => void; onReindex?: (id: string) => void }>(function KnowledgeLifecyclePanel({ workspace, actor, onChanged, onBusy, onReindex }, handle) {
  const section = useRef<HTMLElement>(null);
  const [view, setView] = useState<KnowledgeLifecycleReport>();
  const [before, setBefore] = useState<Cursor>();
  const [pages, setPages] = useState<(Cursor | undefined)[]>([]);
  const [sourceKind, setSourceKind] = useState<'document' | 'memory'>('document');
  const [sourceId, setSourceId] = useState('');
  const [expiry, setExpiry] = useState('');
  const [ordinal, setOrdinal] = useState(0);
  const [review, setReview] = useState<{ command: KnowledgeLifecycleCommand; source: KnowledgeSource }>();
  const [consent, setConsent] = useState(false);
  const [recovery, setRecovery] = useState<Target & { command_id: string }>();
  const [busy, setBusy] = useState(false);
  const [notice, setNotice] = useState('Read retained source metadata to review retention or deletion.');
  const binding = workspace + ':' + actor, owner = useRef(binding); owner.current = binding;
  const active = useRef<string | undefined>(binding);
  const request = useRef<{ binding: string; controller: AbortController } | undefined>(undefined);
  const current = () => owner.current === binding && active.current === binding;
  useEffect(() => { onBusy?.(busy); }, [busy, onBusy]);
  useEffect(() => () => { onBusy?.(false); }, [onBusy]);
  useImperativeHandle(handle, () => ({ readTarget(target) {
    if (!current() || request.current) return;
    section.current?.scrollIntoView({ block: 'start' });
    void send({ workspace_id: workspace, action: target.ordinal === undefined ? 'read' : 'citation',
      source_kind: target.source_kind, source_id: target.source_id, ...(target.ordinal === undefined ? {} : { ordinal: target.ordinal }), consent: false });
  } }));
  useEffect(() => {
    const previous = request.current;
    if (previous && previous.binding !== binding) { request.current = undefined; previous.controller.abort(); }
    active.current = binding; setView(undefined); setBefore(undefined); setPages([]); setReview(undefined); setConsent(false); setRecovery(undefined);
    setSourceKind('document'); setSourceId(''); setExpiry(''); setOrdinal(0); setBusy(false); setNotice('Read retained source metadata to review retention or deletion.');
    return () => {
      if (active.current === binding) active.current = undefined;
      const cancelled = request.current;
      if (cancelled?.binding === binding) { request.current = undefined; cancelled.controller.abort(); }
    };
  }, [binding]);

  async function send(command: KnowledgeLifecycleCommand, page?: { before?: Cursor; pages: (Cursor | undefined)[] }) {
    if (!current() || request.current) return;
    const parsed = knowledgeLifecycleCommand.safeParse(command);
    if (!parsed.success) { setNotice('Use an exact source identity and a valid expiry with its time zone.'); return; }
    const body = parsed.data, mutation = body.action === 'retention' || body.action === 'forget';
    if (mutation && (!review || !consent || recovery || review.command.command_id !== body.command_id)) return;
    const controller = new AbortController(); request.current = { binding, controller }; setBusy(true); setConsent(false);
    setNotice('Reading the authoritative source lifecycle…');
    if (mutation) setRecovery({ source_kind: body.source_kind!, source_id: body.source_id!, command_id: body.command_id! });
    try {
      const response = await fetch('/api/ai/knowledge-lifecycle', { method: 'POST', cache: 'no-store', signal: controller.signal,
        headers: { 'Content-Type': 'application/json', 'X-ThinkFrame-Actor': actor }, body: JSON.stringify(body) });
      if (!response.ok) { if (current() && [401, 403].includes(response.status)) setView(undefined); throw Error(); }
      const result = await confirmedKnowledgeLifecycle((await response.json()).data, workspace, actor, body);
      if (!current()) return;
      setView(result); setReview(undefined);
      if (page) { setBefore(page.before); setPages(page.pages); }
      if (result.source) { setExpiry(result.source.expires_at); setSourceKind(result.source.source_kind); setSourceId(result.source.source_id); }
      if (body.action !== 'citation') setOrdinal(0);
      if (mutation || body.action === 'read' && recovery && recovery.source_id === body.source_id && recovery.source_kind === body.source_kind ||
        body.action === 'list' && recovery && result.history.some((item) => item.command_id === recovery.command_id && item.source_id === recovery.source_id && item.source_kind === recovery.source_kind)) setRecovery(undefined);
      if (mutation && onChanged) void onChanged().catch(() => { /* The independently confirmed receipt remains visible. */ });
      setNotice(mutation ? 'Exact lifecycle receipt confirmed. The source below is the current server state; a replayed historical receipt may precede later changes or deletion.' :
        body.action === 'citation' ? 'Exact retained citation content, source revision, offsets and UTF-8 digest verified. It remains untrusted source material.' :
        'Current authorized lifecycle metadata and recent caller history loaded. No execution or private-context transfer was authorized.');
    } catch {
      if (current()) { setView(undefined); setReview(undefined); setConsent(false); setNotice(mutation ?
        'Lifecycle mutation outcome unconfirmed. Read current source metadata or recent history before preparing another exact change. No mutation was retried.' :
        'Source metadata or citation is unavailable, expired, deleted or no longer authorized. Read the source list and recent history to continue.'); }
    } finally {
      if (request.current?.controller === controller) request.current = undefined;
      if (current()) setBusy(false);
    }
  }
  function list(cursor?: Cursor, stack: (Cursor | undefined)[] = []) { return send({ workspace_id: workspace, action: 'list', consent: false, ...(cursor ? { before: cursor } : {}) }, { before: cursor, pages: stack }); }
  function read(target: Target) { return send({ workspace_id: workspace, action: 'read', source_kind: target.source_kind, source_id: target.source_id, consent: false }); }
  function prepare(action: 'retention' | 'forget', source: KnowledgeSource) {
    if (busy || recovery || !source.editable || action === 'retention' && source.state !== 'live') return;
    const parsed = knowledgeLifecycleCommand.safeParse({ workspace_id: workspace, action, command_id: crypto.randomUUID(),
      source_kind: source.source_kind, source_id: source.source_id, source_digest: source.source_digest, expected_revision: source.lifecycle_revision,
      ...(action === 'retention' ? { expires_at: expiry.trim() } : {}), consent: true });
    if (!parsed.success || action === 'retention' && (Date.parse(expiry) <= Date.now() || Date.parse(expiry) > Date.parse(source.retention_ceiling) || Date.parse(expiry) === Date.parse(source.expires_at))) {
      setNotice('Use a different future expiry within the displayed source retention ceiling, including its time zone. Expired content cannot be revived.'); return;
    }
    setReview({ command: parsed.data, source }); setConsent(false);
  }
  const source = view?.source;
  return <section ref={section}>
    <h3>Source lifecycle and exact citations</h3>
    <p>Inspect retained document and memory metadata, review exact expiry changes, or forget an authorized source. Separately approved historical model or provider copies keep their own retention policies. Reading or changing retention does not send a source to a model.</p>
    <button type="button" disabled={busy} onClick={() => void list()}>Read newest retained sources</button>
    <form onSubmit={(event) => { event.preventDefault(); void read({ source_kind: sourceKind, source_id: sourceId }); }}>
      <label>Source kind<select value={sourceKind} disabled={busy} onChange={(event) => setSourceKind(event.target.value as 'document' | 'memory')}><option value="document">Document</option><option value="memory">Memory</option></select></label>
      <label>Known source UUID<input value={sourceId} disabled={busy} required pattern="[a-f0-9]{8}-([a-f0-9]{4}-){3}[a-f0-9]{12}" onChange={(event) => setSourceId(event.target.value)} /></label>
      <button disabled={busy}>Read exact source metadata</button>
    </form>
    <p role="status">{notice}</p>
    {recovery && <aside><p>Unconfirmed command {recovery.command_id} · Source: {recovery.source_kind} {recovery.source_id}.</p>
      <button type="button" disabled={busy} onClick={() => void read(recovery)}>Read current source</button>
      <button type="button" disabled={busy} onClick={() => void list()}>Read recent lifecycle history</button></aside>}
    {view?.action === 'list' && <>
      <p>This page contains up to 50 authorized sources in server order. Expired original content is metadata-only until maintenance removes it.</p>
      {!view.sources.length && <p>No source metadata is available on this page.</p>}
      {view.sources.map((item) => <article key={item.source_kind + item.source_id}>
        <Source source={item} /><button type="button" disabled={busy} onClick={() => void read(item)}>Inspect this source lifecycle</button>
      </article>)}
      {!!pages.length && <button type="button" disabled={busy} onClick={() => void list(pages[pages.length - 1], pages.slice(0, -1))}>Newer source page</button>}
      {view.next_cursor && <button type="button" disabled={busy} onClick={() => void list(view.next_cursor!, [...pages, before])}>Older source page</button>}
    </>}
    {source && <article>
      <Source source={source} />
      {source.state === 'expired' && <p>This original is expired. Its content cannot be read, used as new evidence or restored through a retention extension.</p>}
      {source.source_kind === 'document' && source.state === 'live' && source.chunk_count > 0 && <form onSubmit={(event) => { event.preventDefault(); void send({ workspace_id: workspace, action: 'citation', source_kind: 'document', source_id: source.source_id, ordinal, consent: false }); }}>
        <label>Retained excerpt ordinal<input type="number" min={0} max={source.chunk_count - 1} step={1} value={ordinal} disabled={busy} onChange={(event) => setOrdinal(Number(event.target.value))} /></label>
        <button disabled={busy}>Inspect exact retained citation</button>
      </form>}
      {onReindex && source.editable && source.author_id === actor && source.state === 'live' &&
        source.source_kind === 'document' && source.chunk_count > 0 && (
          <div>
            <p>Rebuilding processes this document with the configured local embedding model.</p>
            <button type="button" disabled={busy || !!recovery} onClick={() => onReindex(source.source_id)}>
              Rebuild local search index
            </button>
          </div>
        )}
      {source.editable && <fieldset disabled={busy || !!recovery || source.lifecycle_revision >= 2147483647}>
        <legend>Reviewed source changes</legend>
        {source.state === 'live' && <>
          <label>New expiry, including time zone<input value={expiry} maxLength={40} onChange={(event) => { setExpiry(event.target.value); setReview(undefined); setConsent(false); }} /></label>
          <p>Use an ISO date and time with Z or an explicit timezone offset. Source ceiling: {source.retention_ceiling}. The server rechecks current source availability and the exact revision.</p>
          <button type="button" onClick={() => prepare('retention', source)}>Review exact retention change</button>
        </>}
        <button type="button" onClick={() => prepare('forget', source)}>Review source deletion</button>
      </fieldset>}
    </article>}
    {view?.citation && <article><h4>Verified retained citation</h4><blockquote>{view.citation.content}</blockquote>
      <p>Document {view.citation.document_id} · Revision {view.citation.revision} · Ordinal {view.citation.ordinal}</p>
      <p>Unicode codepoint range [{view.citation.start_character}, {view.citation.end_character}) · Content SHA-256 {view.citation.content_digest}</p>
      <p>Expires {view.citation.expires_at}. Reading this citation does not authorize model execution or hosted context transfer.</p></article>}
    {view?.receipt && <details open><summary>Immutable lifecycle receipt</summary><pre>{JSON.stringify(view.receipt, null, 2)}</pre>
      <p>This receipt records the accepted command. Current source metadata may have advanced or disappeared after that command.</p></details>}
    {view && view.action !== 'list' && !source && <p>No current original source remains in this response. Retained receipts describe historical changes without recreating erased payloads.</p>}
    {review && <fieldset disabled={busy || !!recovery}>
      <legend>Confirm {review.command.action === 'forget' ? 'source deletion' : 'exact retention change'}</legend>
      <p>Actor {actor} · Workspace {workspace} · {review.source.label}</p>
      <p>Previous expiry {review.source.expires_at} · Source digest {review.source.source_digest} · Reviewed revision {review.source.lifecycle_revision}</p>
      <pre>{JSON.stringify(review.command, null, 2)}</pre>
      <p>{review.command.action === 'forget' ? 'Delete this original source, retained chunks and its retrieval index. Separately authorized historical copies keep their existing retention.' : 'Apply only the displayed exact expiry to this original source. Expired or deleted sources cannot be revived.'}</p>
      <label><input type="checkbox" checked={consent} onChange={(event) => setConsent(event.target.checked)} /> Confirm this exact source, digest, lifecycle revision and requested change.</label>
      <button type="button" disabled={!consent} onClick={() => void send(review.command)}>Confirm exact lifecycle change</button>
      <button type="button" onClick={() => { setReview(undefined); setConsent(false); }}>Discard review</button>
    </fieldset>}
    {view && <details><summary>Recent caller lifecycle history · latest 50 at most</summary>
      {!view.history.length && <p>No retained lifecycle receipts were returned.</p>}
      {view.history.map((receipt) => <details key={receipt.command_id}><summary>{receipt.action} · {receipt.source_kind} {receipt.source_id} · revision {receipt.revision}</summary><pre>{JSON.stringify(receipt, null, 2)}</pre></details>)}
      <p>History contains command metadata. It does not reconstruct deleted source text or erase independently retained historical model outputs.</p>
    </details>}
  </section>;
});
export default KnowledgeLifecyclePanel;

function Source({ source }: { source: KnowledgeSource }) {
  return <><h4>{source.label}</h4><p>{source.source_kind} · {source.source_id} · {source.visibility} · {source.state}</p>
    <p>Author {source.author_id} · Digest {source.source_digest} · Lifecycle revision {source.lifecycle_revision}</p>
    <p>Created {source.created_at} · Expires {source.expires_at} · Retention ceiling {source.retention_ceiling}</p>
    <p>{source.chunk_count} retained excerpts · {source.media_type ?? 'Memory metadata'} · Changes {source.editable ? 'permitted by current backend policy' : 'unavailable for this caller'}</p></>;
}
