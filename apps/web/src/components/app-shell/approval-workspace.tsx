'use client';
import { useCallback, useEffect, useRef, useState } from 'react';
import {
  approval,
  approvalHistory,
  type Approval,
  type ApprovalCommand,
} from '@/lib/approvals';
type Decision = 'approve' | 'reject' | 'revoke' | 'execute';
const label: Record<Decision, string> = {
  approve: 'Approve exact content',
  reject: 'Reject',
  revoke: 'Revoke request',
  execute: 'Publish document',
};
async function send(command: ApprovalCommand, signal: AbortSignal) {
  const response = await fetch('/api/ai/approvals', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify(command),
    cache: 'no-store',
    signal: AbortSignal.any([signal, AbortSignal.timeout(17000)]),
  });
  if (!response.ok) throw Error('Approval not confirmed');
  return (await response.json()).data as unknown;
}
export default function ApprovalWorkspace({
  workspaceId,
  actorId,
  role,
}: {
  workspaceId: string;
  actorId: string;
  role: string;
}) {
  const [rows, setRows] = useState<Approval[]>([]);
  const [document, setDocument] = useState('');
  const [consent, setConsent] = useState(false);
  const [busy, setBusy] = useState(false);
  const [loaded, setLoaded] = useState(false);
  const [message, setMessage] = useState('');
  const [decision, setDecision] = useState<{
    row: Approval;
    operation: Decision;
  } | null>(null);
  const [uncertain, setUncertain] = useState(false);
  const pending = useRef<ApprovalCommand | null>(null);
  const request = useRef<AbortController | null>(null);
  const load = useCallback(async () => {
    if (request.current) return;
    const controller = new AbortController();
    request.current = controller;
    setBusy(true);
    try {
      const values = approvalHistory.parse(
        await send(
          { operation: 'list', workspace_id: workspaceId },
          controller.signal,
        ),
      );
      if (controller.signal.aborted) return;
      setRows(values);
      setLoaded(true);
      const previous = pending.current;
      if (previous && previous.operation !== 'list') {
        const row = values.find((a) => a.id === previous.id);
        const expected =
          previous.operation === 'approve'
            ? 'approved'
            : previous.operation === 'reject'
              ? 'rejected'
              : previous.operation === 'revoke'
                ? 'revoked'
                : previous.operation === 'execute'
                  ? 'executed'
                  : null;
        if (
          row &&
          (previous.operation === 'request'
            ? row.document_id === previous.document_id.toLowerCase() &&
              row.requester_id === actorId
            : row.state === expected &&
              row.content_digest === previous.content_digest)
        ) {
          pending.current = null;
          setUncertain(false);
          setDocument('');
          setConsent(false);
          setMessage('Previous action confirmed in approval history.');
        }
      }
    } catch {
      if (!controller.signal.aborted) {
        setRows([]);
        setLoaded(false);
        setMessage('Approval history unavailable or workspace access denied.');
      }
    } finally {
      if (request.current === controller) {
        request.current = null;
        setBusy(false);
      }
    }
  }, [workspaceId, actorId]);
  useEffect(() => {
    void load();
    return () => {
      request.current?.abort();
      request.current = null;
    };
  }, [load]);
  async function mutate(command: ApprovalCommand) {
    if (request.current || command.operation === 'list') return;
    const controller = new AbortController();
    request.current = controller;
    pending.current = command;
    setBusy(true);
    setMessage('');
    setDecision(null);
    try {
      approval.parse(await send(command, controller.signal));
      if (controller.signal.aborted) return;
      pending.current = null;
      setUncertain(false);
      setConsent(false);
      setDocument('');
      setMessage('Action confirmed.');
    } catch {
      if (!controller.signal.aborted) {
        setUncertain(true);
        setMessage(
          'Outcome unknown. Refresh history or explicitly retry the same request.',
        );
      }
    } finally {
      if (request.current === controller) {
        request.current = null;
        setBusy(false);
      }
    }
    if (!controller.signal.aborted && pending.current === null) void load();
  }
  const blocked = busy || uncertain || !loaded || role === 'viewer';
  const actions = (row: Approval): Decision[] => {
    if (role === 'viewer') return [];
    if (row.requester_id === actorId)
      return row.state === 'approved'
        ? ['revoke', 'execute']
        : row.state === 'pending'
          ? ['revoke']
          : [];
    return (role === 'owner' || role === 'admin') && row.state === 'pending'
      ? ['approve', 'reject']
      : [];
  };
  return (
    <section aria-label="Document sharing approvals">
      <h2>Document sharing approvals</h2>
      <p>
        Organization workspaces only. Another active owner or administrator must
        approve the exact document digest. Only the requester can publish after
        approval.
      </p>
      <button type="button" disabled={busy} onClick={() => void load()}>
        Refresh history
      </button>
      <p role="status">{message}</p>
      {uncertain && (
        <div>
          <button
            disabled={busy}
            onClick={() => {
              if (pending.current) void mutate(pending.current);
            }}
          >
            Retry same request
          </button>
          <button
            disabled={busy}
            onClick={() => {
              pending.current = null;
              setUncertain(false);
              setLoaded(false);
              void load();
            }}
          >
            Dismiss uncertain action and reload
          </button>
        </div>
      )}
      {role !== 'viewer' && (
        <form
          onSubmit={(event) => {
            event.preventDefault();
            if (
              blocked ||
              !consent ||
              !/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(
                document,
              )
            )
              return;
            void mutate({
              operation: 'request',
              workspace_id: workspaceId,
              id: crypto.randomUUID(),
              document_id: document.toLowerCase(),
            });
          }}
        >
          <label>
            Private document ID
            <input
              required
              value={document}
              maxLength={36}
              disabled={blocked}
              onChange={(e) => {
                setDocument(e.target.value);
                setConsent(false);
              }}
            />
          </label>
          <label>
            <input
              type="checkbox"
              checked={consent}
              disabled={blocked}
              onChange={(e) => setConsent(e.target.checked)}
            />{' '}
            I consent to sharing this exact document after independent approval.
          </label>
          <button className="button-primary" disabled={blocked || !consent}>
            Request approval
          </button>
        </form>
      )}
      <h3>Approval history</h3>
      {loaded && !rows.length && <p>No visible requests.</p>}
      {rows.map((row) => (
        <article className="feedback" key={row.id}>
          <h4>{row.title}</h4>
          <p>{row.state}</p>
          <dl>
            <dt>Document ID</dt>
            <dd>{row.document_id}</dd>
            <dt>Revision</dt>
            <dd>
              <code>{row.revision}</code>
            </dd>
            <dt>Exact content digest</dt>
            <dd>
              <code>{row.content_digest}</code>
            </dd>
            <dt>Expiry</dt>
            <dd>
              <time dateTime={row.expires_at}>{row.expires_at}</time>
            </dd>
          </dl>
          {actions(row).map((operation) => (
            <button
              key={operation}
              disabled={blocked}
              onClick={() => setDecision({ row, operation })}
            >
              {label[operation]}
            </button>
          ))}
          {decision?.row.id === row.id && (
            <div role="group" aria-label="Confirm exact-content action">
              <p>
                Confirm {label[decision.operation]} for {decision.row.title},
                digest {decision.row.content_digest}. The server rechecks
                permission, revision and expiry.
              </p>
              <button
                disabled={blocked}
                onClick={() =>
                  void mutate({
                    workspace_id: workspaceId,
                    id: decision.row.id,
                    operation: decision.operation,
                    content_digest: decision.row.content_digest,
                  })
                }
              >
                Confirm
              </button>
              <button onClick={() => setDecision(null)}>Cancel</button>
            </div>
          )}
        </article>
      ))}
    </section>
  );
}
