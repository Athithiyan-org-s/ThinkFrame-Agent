'use client';

import { useState } from 'react';
import {
  deliveryCommand,
  inboxSchema,
  deliveryPath,
  type ExternalAction,
  type DeliveryCommand,
  type Inbox,
  type Version,
} from '@/lib/library';

export default function ArtifactDelivery({
  workspaceId,
  saved,
}: {
  workspaceId: string;
  saved: Version | null;
}) {
  const scope = {
    operation: 'delivery',
    kind: 'artifact',
    workspace_id: workspaceId,
  } as const;
  const [view, setView] = useState<Inbox | null>(null);
  const [message, setMessage] = useState('');
  const [busy, setBusy] = useState(false);
  const [objective, setObjective] = useState('');
  const [agent, setAgent] = useState('answer');
  const [effect, setEffect] = useState<ExternalAction | ''>('');
  async function send(command: DeliveryCommand) {
    if (busy) return;
    setBusy(true);
    setView(null);
    setMessage('');
    try {
      const result = await fetch('/api/ai/library', {
        method: 'POST',
        cache: 'no-store',
        redirect: 'error',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify(deliveryCommand.parse(command)),
      });
      if (!result.ok) throw Error();
      const data = inboxSchema.parse((await result.json()).data);
      if (data.workspace_id !== workspaceId) throw Error();
      setView(data);
      if (!data.entries.length) setMessage('No requests in this inbox.');
    } catch {
      setMessage(
        'Delivery unavailable or outcome unconfirmed. Refresh before taking another action.',
      );
    } finally {
      setBusy(false);
    }
  }
  function request() {
    if (
      !saved ||
      !('text' in saved.content) ||
      !view?.destination ||
      saved.actor_id !== view.actor_id
    )
      return;
    if (
      effect &&
      (!view.enabled_actions?.includes(effect) || !objective.trim())
    ) {
      setMessage('Select an enabled action and its released objective.');
      return;
    }
    if (
      objective.trim() &&
      (!/^[0-9a-f-]{36}$/i.test(objective.trim()) ||
        !/^[a-z][a-z0-9_-]{0,23}$/.test(agent))
    ) {
      setMessage('Enter the saved local objective UUID and task ID.');
      return;
    }
    if (
      !window.confirm(
        'Request administrator review of the exact saved JSON for https://' +
          view.destination +
          deliveryPath(effect || undefined) +
          '? External execution requires separate author consent.',
      )
    )
      return;
    void send({
      ...scope,
      action: 'request',
      id: crypto.randomUUID(),
      host: view.destination,
      artifact: saved.id,
      revision: saved.revision,
      content: saved.content,
      consent: true,
      ...(effect ? { external_action: effect } : {}),
      ...(objective.trim()
        ? { objective_id: objective.trim().toLowerCase(), agent_id: agent }
        : {}),
    });
  }
  return (
    <details>
      <summary>External delivery and approvals</summary>
      <fieldset disabled={busy}>
        <legend>Saved artifact delivery</legend>
        <p>
          A different workspace administrator must approve the exact saved
          version. Only the author can queue it. Revocation is possible until
          the worker claims the delivery.
        </p>
        <button
          type="button"
          onClick={() => void send({ ...scope, action: 'list' })}
        >
          Refresh inbox
        </button>
        <p role="status">{message}</p>
        {view && !view.destination && <p>No destination enabled.</p>}
        {view?.destination &&
          (saved && saved.actor_id === view.actor_id ? (
            <section>
              <p>
                Saved version {saved.revision} of {saved.title} for https://
                {view.destination}
                {deliveryPath(effect || undefined)}
              </p>
              <pre style={{ whiteSpace: 'pre-wrap', overflowWrap: 'anywhere' }}>
                {JSON.stringify(saved.content, null, 2)}
              </pre>
              <label>
                External action{' '}
                <select
                  value={effect}
                  onChange={(e) =>
                    setEffect(e.target.value as ExternalAction | '')
                  }
                >
                  <option value="">Deliver artifact</option>
                  {view.enabled_actions?.map((action) => (
                    <option key={action} value={action}>
                      {action === 'create_work_item_v1'
                        ? 'Create work item'
                        : 'Publish review notice'}
                    </option>
                  ))}
                </select>
              </label>
              <label>
                Released local objective ID (required for additional actions)
                <input
                  value={objective}
                  onChange={(e) => setObjective(e.target.value)}
                  maxLength={36}
                />
              </label>
              {objective.trim() && (
                <label>
                  Task ID (answer for final output)
                  <input
                    value={agent}
                    onChange={(e) => setAgent(e.target.value)}
                    maxLength={24}
                  />
                </label>
              )}
              <p>
                For objective-bound delivery, the saved text must match the
                retained output exactly.
              </p>
              <button type="button" onClick={request}>
                Request administrator review
              </button>
            </section>
          ) : (
            <p>Save or load your artifact to request delivery.</p>
          ))}
        {view?.entries.map((row) => {
          const mine = row.author === view.actor_id;
          const active = ['pending', 'approved', 'queued'].includes(row.state);
          function decide(action: 'approve' | 'reject' | 'queue' | 'revoke') {
            const label =
              action === 'queue'
                ? 'Execute ' +
                  (row.external_action ?? 'artifact delivery') +
                  ' with the reviewed JSON at https://' +
                  row.host +
                  deliveryPath(row.external_action) +
                  '? This can be irreversible.'
                : action + ' this delivery request for ' + row.host + '?';
            if (window.confirm(label))
              void send({
                ...scope,
                id: row.id,
                host: row.host,
                digest: row.digest,
                binding_digest: row.binding_digest,
                external_action: row.external_action,
                action,
                consent: true,
              });
          }
          return (
            <article key={row.id}>
              <h4>
                {row.external_action ?? 'Artifact delivery'} · {row.state}
              </h4>
              <p>
                https://{row.host}
                {deliveryPath(row.external_action)}
              </p>
              <p>
                {row.artifact} · v{row.revision} · requested by {row.author}
              </p>
              {row.objective_id && (
                <p>
                  Objective {row.objective_id} · task {row.agent_id}
                </p>
              )}
              {row.binding_digest && (
                <p style={{ overflowWrap: 'anywhere' }}>
                  Action binding {row.binding_digest}
                </p>
              )}
              {row.reviewer && <p>Reviewed by {row.reviewer}</p>}
              {row.receipt_outcome && (
                <p>
                  Authenticated receiver receipt:{' '}
                  {row.receipt_outcome.replace('_', ' ')} ·{' '}
                  {row.receipt_observed_at}. No replay authorized.
                </p>
              )}
              {active && (
                <p>Expires {new Date(row.expires_at).toLocaleString()}</p>
              )}
              {row.state === 'unknown' && (
                <p>Receipt uncertain. Delivery will not be retried.</p>
              )}
              {row.state === 'accepted' && !row.receipt_outcome && (
                <p>
                  The endpoint returned HTTP success. Downstream processing is
                  unconfirmed.
                </p>
              )}
              {active && !view.body && (
                <button
                  type="button"
                  onClick={() =>
                    void send({ ...scope, action: 'review', id: row.id })
                  }
                >
                  Review payload
                </button>
              )}
              {active && view.body && (
                <>
                  <p>
                    Exact JSON for https://{row.host}
                    {deliveryPath(row.external_action)}
                  </p>
                  <pre
                    style={{ whiteSpace: 'pre-wrap', overflowWrap: 'anywhere' }}
                  >
                    {view.body}
                  </pre>
                  <p style={{ overflowWrap: 'anywhere' }}>
                    SHA-256 {row.digest}
                  </p>
                  {view.admin && !mine && row.state === 'pending' && (
                    <button type="button" onClick={() => decide('approve')}>
                      Approve this payload
                    </button>
                  )}
                  {mine && row.state === 'approved' && (
                    <button type="button" onClick={() => decide('queue')}>
                      Authorize external delivery
                    </button>
                  )}
                </>
              )}
              {view.admin && !mine && row.state === 'pending' && (
                <button type="button" onClick={() => decide('reject')}>
                  Reject
                </button>
              )}
              {active && (
                <button type="button" onClick={() => decide('revoke')}>
                  Revoke
                </button>
              )}
            </article>
          );
        })}
      </fieldset>
    </details>
  );
}
