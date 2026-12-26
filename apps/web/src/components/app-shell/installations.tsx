'use client';
import { useEffect, useRef, useState } from 'react';
import { confirmedInstallationCatalog, confirmedTemplateReview, templateReviewCommand, installationChange, type TemplateReview, type InstallationCatalog, type InstallationChange,
  type InstallationEntry, type InstallationOffer } from '@/lib/library';
import TemplateContents from './template-contents';

export default function Installations({
  workspace,
  kind,
}: {
  workspace: string;
  kind: string;
}) {
  const [query, setQuery] = useState('');
  const [page, setPage] = useState<InstallationCatalog & { action: 'catalog' | 'installed'; offset: number }>();
  const [review, setReview] = useState<{ entry: InstallationEntry; change: InstallationChange; compatibility?: TemplateReview; actor: string; action: 'catalog' | 'installed'; offset: number; query: string }>();
  const [confirmed, setConfirmed] = useState(false);
  const [busy, setBusy] = useState(false);
  const [message, setMessage] = useState('');
  const identity = workspace + ':' + kind;
  const current = useRef(identity); current.current = identity;
  const active = useRef(false);
  const request = useRef<AbortController | undefined>(undefined);
  useEffect(() => {
    active.current = true; setPage(undefined); setReview(undefined); setConfirmed(false); setBusy(false); setMessage('');
    return () => { active.current = false; request.current?.abort(); request.current = undefined; };
  }, [identity]);
  async function prepare(entry: InstallationEntry, offer: InstallationOffer) {
    if (!page || busy || request.current || !active.current) return;
    const previous = page;
    const base = { ...offer, id: crypto.randomUUID(), copy_id: offer.copy_id ?? crypto.randomUUID(), consent: true as const };
    setReview(undefined); setConfirmed(false);
    if (offer.operation === 'uninstall' || offer.operation === 'detach') {
      setReview({ entry, change: installationChange.parse(base), actor: previous.actor_id, action: previous.action, offset: previous.offset, query }); return;
    }
    const controller = new AbortController(); request.current = controller; setBusy(true);
    try {
      const command = templateReviewCommand.parse({ operation: 'template_review', workspace_id: workspace, kind,
        action: base.operation, copy_id: base.copy_id, copy_revision: base.copy_revision, publisher: base.publisher,
        source_id: base.source_id, source_revision: base.source_revision, fingerprint: base.fingerprint });
      const response = await fetch('/api/ai/library', { method: 'POST', cache: 'no-store', signal: controller.signal,
        headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(command) });
      if (!response.ok) throw Error();
      const { data } = await response.json();
      const compatibility = confirmedTemplateReview(data, command, previous.actor_id);
      if (!active.current || current.current !== identity || request.current !== controller) return;
      const change = installationChange.parse({ ...base, review_digest: compatibility.review_digest });
      setReview({ entry, change, compatibility, actor: previous.actor_id, action: previous.action, offset: previous.offset, query });
      setMessage('Exact version and compatibility review received. Read its requirements before confirming the private copy.');
    } catch {
      if (active.current && current.current === identity) { setReview(undefined); setMessage('Exact template review unavailable. Refresh the catalog before another decision.'); }
    } finally {
      if (request.current === controller) request.current = undefined;
      if (active.current && current.current === identity) setBusy(false);
    }
  }
  async function load(action: 'catalog' | 'installed', offset = 0, change?: InstallationChange) {
    if (!active.current || request.current || (change && (!confirmed || review?.change !== change))) return;
    const pending = review, previous = page;
    const controller = new AbortController(); request.current = controller;
    setBusy(true);
    setConfirmed(false);
    try {
      const response = await fetch('/api/ai/library', {
        method: 'POST',
        cache: 'no-store',
        signal: controller.signal,
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          workspace_id: workspace,
          kind,
          operation: 'installations',
          action,
          query: change ? pending!.query : query,
          offset,
          change,
        }),
      });
      if (!response.ok) throw Error();
      const { data } = await response.json();
      const result = confirmedInstallationCatalog(data, workspace, change ? pending!.actor : previous?.actor_id ?? data?.actor_id, kind, change);
      if (!active.current || current.current !== identity || request.current !== controller) return;
      setPage({ ...result, action, offset }); setReview(undefined);
      setMessage(
        change ? 'Exact installation command confirmed in durable history. The refreshed catalog is authoritative; private copies remain inert.' : '',
      );
    } catch {
      if (!active.current || current.current !== identity || request.current !== controller) return;
      setPage(undefined); setReview(undefined);
      setMessage(
        'Listing or decision unconfirmed. Refresh installations and inspect history before another decision; no mutation retry was sent.',
      );
    } finally {
      if (request.current === controller) request.current = undefined;
      if (active.current && current.current === identity) setBusy(false);
    }
  }
  return (
    <details>
      <summary>Find templates and manage installations</summary>
      <p>
        Review all instructions and tool inputs. Copies are private and inert.
        No credentials, permissions or execution grants transfer.
      </p>
      <fieldset disabled={busy}>
        <legend>Workspace templates</legend>
        <label>
          Title, project or copy ID
          <input
            maxLength={80}
            value={query}
            onChange={(e) => {
              setQuery(e.target.value);
              setPage(undefined); setReview(undefined); setConfirmed(false);
            }}
          />
        </label>
        <button type="button" onClick={() => void load('catalog')}>
          Search published templates
        </button>
        <button type="button" onClick={() => void load('installed')}>
          My installations
        </button>
        <p role="status">{message}</p>
        {page && (
          <>
            {!page.entries.length && <p>No matches.</p>}
            {page.entries.map((row, i) => (
              <details key={i}>
                <summary>
                  {row.publication?.title ?? row.installation?.copy_id} ·{' '}
                  {row.compatibility}
                </summary>
                {row.installation && (
                  <p>
                    Installed v{row.installation.source_revision} ·{' '}
                    {row.installation.copy_id}
                  </p>
                )}
                {row.changed && (
                  <p>
                    Private edits or publication detected. Detach keeps all
                    revisions.
                  </p>
                )}
                <p>Required capabilities · {row.permissions.join(', ')}</p>
                <p>Listing state {row.compatibility}. A dedicated review checks schema, dependencies and permissions. Current worker readiness and execution authority remain separate.</p>
                {row.publication && <TemplateContents version={row.publication} />}
                {row.publication && (
                  <pre
                    style={{ whiteSpace: 'pre-wrap', overflowWrap: 'anywhere' }}
                  >
                    {JSON.stringify(row.publication, null, 2)}
                  </pre>
                )}
                {row.actions.map((c) => (
                  <button
                    type="button"
                    key={c.operation}
                    onClick={() => void prepare(row, c)}
                  >
                    {c.operation} v{c.source_revision}
                  </button>
                ))}
              </details>
            ))}
            {page.offset > 0 && (
              <button
                type="button"
                onClick={() => void load(page.action, page.offset - 10)}
              >
                Previous
              </button>
            )}
            {page.entries.length === 10 && page.offset < 30000 && (
              <button
                type="button"
                onClick={() => void load(page.action, page.offset + 10)}
              >
                Next
              </button>
            )}
            <details>
              <summary>Most recent 50 installation decisions</summary>
              <pre>{JSON.stringify(page.history, null, 2)}</pre>
            </details>
            {review && <section aria-label="Exact installation decision">
              <h4>Review {review.change.operation} of source revision {review.change.source_revision}</h4>
              <p>Workspace {workspace} · Actor {review.actor}. Uninstall removes only an unchanged private copy. Detach keeps all local revisions. Publisher withdrawal does not erase copies already installed.</p>
              <pre style={{ whiteSpace: 'pre-wrap', overflowWrap: 'anywhere' }}>{JSON.stringify(review.change, null, 2)}</pre>
              {review.entry.publication && <TemplateContents version={review.entry.publication} />}
              {review.compatibility && <>
                <p>Workspace policy: {review.compatibility.policy.state}. Missing execution features: {review.compatibility.policy.missing_features.join(', ') || 'none reported'}. Installation copies data only; actual prompt tokens, worker availability and invocation permissions are checked separately when execution is reviewed.</p>
                {review.compatibility.manifest.declared_support_ceiling === null && <p>No specialist support ceiling is declared in this definition. It requires a separate resource review when execution is prepared.</p>}
                <pre style={{ whiteSpace: 'pre-wrap', overflowWrap: 'anywhere' }}>{JSON.stringify(review.compatibility, null, 2)}</pre>
              </>}
              <label><input type="checkbox" checked={confirmed} onChange={(event) => setConfirmed(event.target.checked)} />
                Approve this exact source fingerprint, publisher, copy identity and revision. No credentials, private source access or execution grants transfer.</label>
              <button type="button" disabled={!confirmed || review.compatibility?.manifest.supported === false} onClick={() => void load(review.action, review.offset, review.change)}>Confirm {review.change.operation}</button>
            </section>}
          </>
        )}
      </fieldset>
    </details>
  );
}
