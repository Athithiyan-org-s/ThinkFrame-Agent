'use client';
import ExecutionBudget from './execution-budget';

import {
  usageSummarySchema,
  type UsageCursor,
  type UsageSummary,
} from '@ai-platform/contracts';
import { useEffect, useRef, useState, type FormEvent } from 'react';

const labels = {
  legacy_reserved: 'Legacy reservation',
  reserved: 'Reserved',
  claimed: 'Claimed',
  settled: 'Settled',
  cancelled: 'Cancelled',
  expired: 'Expired',
  ambiguous: 'Ambiguous',
};

export function WorkspaceUsage({
  workspaceId,
  organizationId,
  initialFrom,
  initialTo,
}: {
  workspaceId: string;
  organizationId?: string;
  initialFrom: string;
  initialTo: string;
}) {
  const [from, setFrom] = useState(initialFrom);
  const [to, setTo] = useState(initialTo);
  const [report, setReport] = useState<UsageSummary | null>(null);
  const [retrieved, setRetrieved] = useState('');
  const [loading, setLoading] = useState(false);
  const [error, setError] = useState('');
  const current = useRef<AbortController | null>(null);
  const lastQuery = useRef<URLSearchParams | null>(null);

  useEffect(() => () => current.current?.abort(), []);

  function clear() {
    setReport(null);
    setError('');
    setRetrieved('');
    lastQuery.current = null;
  }

  async function load(cursor?: UsageCursor) {
    if (cursor && !lastQuery.current) return;
    const query = cursor
      ? new URLSearchParams(lastQuery.current ?? undefined)
      : new URLSearchParams({
          workspaceId,
          from: from + 'T00:00:00Z',
          to: to + 'T00:00:00Z',
          limit: '10',
        });
    if (organizationId) query.set('organizationId', organizationId);
    if (cursor) {
      query.set('beforeReservedAt', cursor.reserved_at);
      query.set('beforeId', cursor.id);
    } else {
      lastQuery.current = new URLSearchParams(query);
    }
    current.current?.abort();
    const controller = new AbortController();
    current.current = controller;
    setLoading(true);
    setReport(null);
    setRetrieved('');
    setError('');
    try {
      const response = await fetch('/api/ai/usage?' + query, {
        cache: 'no-store',
        signal: controller.signal,
      });
      if (controller.signal.aborted) return;
      if (response.status === 403) {
        setError('Usage is restricted to workspace owners and administrators.');
        return;
      }
      if (response.status === 401) {
        setError('Sign in again to view usage.');
        return;
      }
      if (response.status === 400) {
        setError('Choose a valid range of up to 31 days or narrow the range.');
        return;
      }
      if (!response.ok) throw new Error('Usage unavailable');
      const body = await response.json();
      const parsed = usageSummarySchema.safeParse(body.data);
      if (
        !parsed.success ||
        parsed.data.workspace_id !== workspaceId ||
        parsed.data.organization_id !== (organizationId ?? null)
      )
        throw new Error('Usage unavailable');
      if (!controller.signal.aborted) {
        setReport(parsed.data);
        setRetrieved(new Date().toISOString());
      }
    } catch {
      if (!controller.signal.aborted) setError('Usage is unavailable.');
    } finally {
      if (!controller.signal.aborted) setLoading(false);
    }
  }

  function downloadPage(page: UsageSummary) {
    const headings = [
      'request_id',
      'reserved_at',
      'lifecycle_updated_at',
      'execution_state',
      'input_tokens',
      'output_tokens',
      'total_tokens',
      'cost_status',
    ];
    const rows = page.history.map((record) => [
      record.request_id,
      record.reserved_at,
      record.lifecycle_updated_at,
      record.execution_state,
      record.input_tokens,
      record.output_tokens,
      record.total_tokens,
      record.cost_status,
    ]);
    const csv = [headings, ...rows]
      .map((row) =>
        row
          .map((value) => '"' + String(value ?? '').replaceAll('"', '""') + '"')
          .join(','),
      )
      .join('\r\n');
    const url = URL.createObjectURL(
      new Blob([csv], { type: 'text/csv;charset=utf-8' }),
    );
    const link = document.createElement('a');
    link.href = url;
    link.download = 'thinkframe-workspace-usage.csv';
    link.click();
    window.setTimeout(() => URL.revokeObjectURL(url), 1000);
  }

  function submit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    void load();
  }

  return (
    <article className="dashboard-card" aria-labelledby="workspace-usage-title">
      <ExecutionBudget key={workspaceId} workspaceId={workspaceId} />
      <h3 id="workspace-usage-title">Workspace usage</h3>
      <p>
        Reservation cohort by creation date; only settled executions contribute
        token statistics. Unknown cost is not zero cost.
      </p>
      <form onSubmit={submit}>
        <label htmlFor="usage-from">Usage start date (UTC)</label>
        <input
          id="usage-from"
          type="date"
          value={from}
          disabled={loading}
          required
          onChange={(event) => {
            setFrom(event.target.value);
            clear();
          }}
        />
        <label htmlFor="usage-to">Usage end date (exclusive, UTC)</label>
        <input
          id="usage-to"
          type="date"
          value={to}
          disabled={loading}
          required
          onChange={(event) => {
            setTo(event.target.value);
            clear();
          }}
        />
        <button type="submit" className="button-secondary" disabled={loading}>
          Load workspace usage
        </button>
      </form>
      {loading && <p role="status">Loading workspace usage…</p>}
      {error && <p role="alert">{error}</p>}
      {report && (
        <div aria-live="polite">
          <p role="status">Workspace usage loaded.</p>
          <p>
            Retrieved <time dateTime={retrieved}>{retrieved}</time>. Lifecycle
            counts may change as reservations are reconciled.
          </p>
          <div className="dashboard-grid">
            <div>
              <h4>Reservations in range</h4>
              <strong>{report.counts.total}</strong>
            </div>
            <div>
              <h4>Settled executions</h4>
              <strong>{report.counts.settled}</strong>
            </div>
            <div>
              <h4>Settled tokens</h4>
              {report.settled_usage ? (
                <dl>
                  <dt>Input tokens</dt>
                  <dd>{report.settled_usage.input_tokens}</dd>
                  <dt>Output tokens</dt>
                  <dd>{report.settled_usage.output_tokens}</dd>
                  <dt>Total tokens</dt>
                  <dd>{report.settled_usage.total_tokens}</dd>
                </dl>
              ) : (
                <p>No confirmed settlement in this range.</p>
              )}
            </div>
          </div>
          <dl>
            {Object.entries(labels).map(([state, label]) => (
              <div key={state}>
                <dt>{label}</dt>
                <dd>{report.counts[state as keyof typeof labels]}</dd>
              </div>
            ))}
          </dl>
          <p>Workspace quota limit: unavailable.</p>
          <h4>Reservation history</h4>
          {report.history.length > 0 && (
            <button
              type="button"
              className="button-secondary"
              onClick={() => downloadPage(report)}
            >
              Download this page as CSV
            </button>
          )}
          {report.history.length === 0 ? (
            <p>No reservations in this range.</p>
          ) : (
            <ul>
              {report.history.map((row) => (
                <li key={row.request_id}>
                  <strong>{labels[row.execution_state]}</strong>{' '}
                  <time dateTime={row.reserved_at}>{row.reserved_at}</time>
                  {' · '}
                  <span>
                    {row.total_tokens === null
                      ? 'Tokens not settled'
                      : row.total_tokens + ' settled tokens'}
                  </span>
                  {' · '}
                  <span>
                    {row.cost_status === 'zero_reported'
                      ? 'Zero reported cost'
                      : row.cost_status === 'zero_verified'
                        ? 'Independently verified zero cost'
                        : 'Unknown cost'}
                  </span>
                </li>
              ))}
            </ul>
          )}
          {report.next_cursor && (
            <button
              type="button"
              className="button-secondary"
              onClick={() => void load(report.next_cursor ?? undefined)}
              disabled={loading}
            >
              Next usage page
            </button>
          )}
        </div>
      )}
    </article>
  );
}
