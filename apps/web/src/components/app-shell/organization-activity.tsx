'use client';

import { useEffect, useRef, useState, type FormEvent } from 'react';

type Event = { id: string; event_type: string; created_at: string };
type Cursor = { id: string; created_at: string };
type Activity = { events: Event[]; next_cursor: Cursor | null };

export function OrganizationActivity({
  organizationId,
  workspaceId,
  initialFrom,
  initialTo,
}: {
  organizationId: string;
  workspaceId: string;
  initialFrom: string;
  initialTo: string;
}) {
  const [from, setFrom] = useState(initialFrom);
  const [to, setTo] = useState(initialTo);
  const [category, setCategory] = useState('');
  const [data, setData] = useState<Activity | null>(null);
  const [error, setError] = useState('');
  const [loading, setLoading] = useState(false);
  const current = useRef<AbortController | null>(null);
  const lastQuery = useRef<URLSearchParams | null>(null);

  useEffect(() => () => current.current?.abort(), []);

  async function load(cursor?: Cursor) {
    const query = cursor
      ? new URLSearchParams(lastQuery.current ?? undefined)
      : new URLSearchParams({
          workspace_id: workspaceId,
          from_created_at: from + 'T00:00:00Z',
          to_created_at: to + 'T00:00:00Z',
          limit: '10',
        });
    if (!cursor) {
      if (category) query.set('category', category);
      lastQuery.current = new URLSearchParams(query);
    } else {
      query.set('before_created_at', cursor.created_at);
      query.set('before_id', cursor.id);
    }
    current.current?.abort();
    const controller = new AbortController();
    current.current = controller;
    setLoading(true);
    setError('');
    setData(null);
    try {
      const response = await fetch(
        '/api/organizations/' + organizationId + '/activity?' + query,
        { cache: 'no-store', signal: controller.signal },
      );
      if (controller.signal.aborted) return;
      if (response.status === 403) {
        setError(
          'Organization activity is restricted to owners and administrators.',
        );
        return;
      }
      if (!response.ok) {
        setError('Organization activity could not be loaded.');
        return;
      }
      const result = (await response.json()) as Activity;
      if (!controller.signal.aborted) setData(result);
    } catch {
      if (!controller.signal.aborted)
        setError('Organization activity could not be loaded.');
    } finally {
      if (!controller.signal.aborted) setLoading(false);
    }
  }

  function submit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    void load();
  }

  return (
    <article className="dashboard-card" aria-labelledby="org-activity-title">
      <h3 id="org-activity-title">Organization activity</h3>
      <p>Review authorized audit events. Choose a range of up to 31 days.</p>
      <form onSubmit={submit}>
        <label htmlFor="org-activity-from">Start date (UTC)</label>
        <input
          id="org-activity-from"
          type="date"
          value={from}
          disabled={loading}
          onChange={(event) => {
            setFrom(event.target.value);
            setData(null);
            setError('');
            lastQuery.current = null;
          }}
          required
        />
        <label htmlFor="org-activity-to">End date (exclusive, UTC)</label>
        <input
          id="org-activity-to"
          type="date"
          value={to}
          disabled={loading}
          onChange={(event) => {
            setTo(event.target.value);
            setData(null);
            setError('');
            lastQuery.current = null;
          }}
          required
        />
        <label htmlFor="org-activity-category">Event category</label>
        <select
          id="org-activity-category"
          value={category}
          disabled={loading}
          onChange={(event) => {
            setCategory(event.target.value);
            setData(null);
            setError('');
            lastQuery.current = null;
          }}
        >
          <option value="">All events</option>
          <option value="workspace">Workspace</option>
          <option value="organization">Organization</option>
          <option value="graph">Graph governance</option>
          <option value="execution">Execution policy</option>
          <option value="knowledge">Knowledge</option>
          <option value="integration">Integrations</option>
          <option value="marketplace">Marketplace</option>
          <option value="billing">Billing</option>
          <option value="project">Projects</option>
        </select>
        <button type="submit" className="button-secondary" disabled={loading}>
          Load organization activity
        </button>
      </form>
      {loading && <p role="status">Loading organization activity…</p>}
      {error && <p role="alert">{error}</p>}
      {data && (
        <div aria-live="polite">
          {data.events.length ? (
            <ul>
              {data.events.map((event) => (
                <li key={event.id}>
                  {event.event_type.replaceAll('.', ' ')}{' '}
                  <time dateTime={event.created_at}>
                    {new Date(event.created_at)
                      .toISOString()
                      .slice(0, 16)
                      .replace('T', ' ')}{' '}
                    UTC
                  </time>
                </li>
              ))}
            </ul>
          ) : (
            <p>No organization activity in this range.</p>
          )}
          <p role="status">Organization activity loaded.</p>
          {data.next_cursor && (
            <button
              type="button"
              className="button-secondary"
              onClick={() => void load(data.next_cursor ?? undefined)}
              disabled={loading}
            >
              Next activity page
            </button>
          )}
        </div>
      )}
    </article>
  );
}
