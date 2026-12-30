'use client';

import { useCallback, useEffect, useState } from 'react';
import {
  offlineRunSchema,
  offlineThreadSchema,
  type OfflineCommand,
  type OfflineRun,
  type OfflineThread,
  type FixtureModel,
} from '@ai-platform/contracts';
import { z } from 'zod';

const fixtureModels: FixtureModel[] = [
  'fixture/alpha',
  'fixture/beta',
  'fixture/slow',
];
const active = (r: OfflineRun) => r.state === 'queued' || r.state === 'running';
async function command<T>(
  input: OfflineCommand,
  schema: z.ZodType<T>,
  signal?: AbortSignal,
) {
  const response = await fetch('/api/ai/offline', {
    method: 'POST',
    credentials: 'same-origin',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify(input),
    cache: 'no-store',
    signal,
  });
  if (!response.ok)
    throw new Error(
      response.status === 409
        ? 'Request conflict. Reload history before retrying.'
        : 'Offline request failed.',
    );
  const parsed = schema.safeParse((await response.json()).data);
  if (!parsed.success) throw new Error('Invalid offline response.');
  return parsed.data;
}

export default function OfflineWorkspace({
  workspaceId,
  compare,
}: {
  workspaceId: string;
  compare: boolean;
}) {
  const [threads, setThreads] = useState<OfflineThread[]>([]);
  const [threadId, setThreadId] = useState<string | null>(null);
  const [runs, setRuns] = useState<OfflineRun[]>([]);
  const [prompt, setPrompt] = useState('');
  const [title, setTitle] = useState('');
  const [models, setModels] = useState<FixtureModel[]>(
    compare ? ['fixture/alpha', 'fixture/beta'] : ['fixture/alpha'],
  );
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  const [retry, setRetry] = useState<OfflineCommand | null>(null);
  const [streamNotice, setStreamNotice] = useState('');
  const [reload, setReload] = useState(0);
  const selected = [...runs].reverse().find(active);
  const selectedId = selected?.id;
  const replaceRun = useCallback(
    (run: OfflineRun) =>
      setRuns((previous) => {
        const current = previous.find((r) => r.id === run.id);
        if (
          current &&
          (!active(current) ||
            run.attempt < current.attempt ||
            (run.attempt === current.attempt &&
              active(run) &&
              (current.deltas.length > run.deltas.length ||
                (current.cancel_requested && !run.cancel_requested))))
        )
          return previous;
        const next = previous.filter((r) => r.id !== run.id);
        return [...next, run].sort(
          (a, b) =>
            a.created_at.localeCompare(b.created_at) ||
            a.id.localeCompare(b.id),
        );
      }),
    [],
  );
  useEffect(() => {
    if (compare) return;
    const abort = new AbortController();
    command(
      { operation: 'threads', workspace_id: workspaceId },
      z.array(offlineThreadSchema),
      abort.signal,
    )
      .then((data) => {
        setThreads(data);
        setThreadId((id) =>
          data.some((t) => t.id === id) ? id : (data[0]?.id ?? null),
        );
      })
      .catch(() => {
        if (!abort.signal.aborted)
          setError('Conversation history unavailable.');
      });
    return () => abort.abort();
  }, [workspaceId, compare, reload]);
  useEffect(() => {
    if (!compare && !threadId) return;
    const abort = new AbortController();
    command(
      {
        operation: 'runs',
        workspace_id: workspaceId,
        thread_id: compare ? null : threadId,
      },
      z.array(offlineRunSchema),
      abort.signal,
    )
      .then((history) => {
        if (!abort.signal.aborted) setRuns(history);
      })
      .catch(() => {
        if (!abort.signal.aborted) setError('Run history unavailable.');
      });
    return () => abort.abort();
  }, [workspaceId, compare, threadId, reload]);
  useEffect(() => {
    setStreamNotice('');
    if (!selectedId) return;
    let timer: ReturnType<typeof setTimeout> | undefined;
    let failures = 0;
    class InvalidStream extends Error {}
    const abort = new AbortController();
    async function follow() {
      const q = new URLSearchParams({
        workspace_id: workspaceId,
        id: selectedId!,
      });
      const response = await fetch('/api/ai/offline?' + q, {
        credentials: 'same-origin',
        cache: 'no-store',
        signal: abort.signal,
      });
      if (!response.ok || !response.body) {
        if (![408, 429, 502, 503, 504].includes(response.status))
          throw new InvalidStream();
        throw new Error('Stream unavailable');
      }
      const reader = response.body.getReader();
      const decoder = new TextDecoder('utf-8', { fatal: true });
      let buffer = '';
      let bytes = 0;
      try {
        while (true) {
          const next = await reader.read();
          if (next.done) break;
          bytes += next.value.byteLength;
          if (bytes > 4 * 1024 * 1024) throw new InvalidStream();
          buffer += decoder.decode(next.value, { stream: true });
          let end = buffer.indexOf('\n\n');
          while (end >= 0) {
            const frame = buffer.slice(0, end);
            buffer = buffer.slice(end + 2);
            if (frame.startsWith('data: ')) {
              const run = offlineRunSchema.parse(JSON.parse(frame.slice(6)));
              if (
                run.workspace_id !== workspaceId ||
                run.id !== selectedId ||
                run.thread_id !== (compare ? null : threadId)
              )
                throw new InvalidStream();
              if (abort.signal.aborted) return;
              setStreamNotice('');
              replaceRun(run);
              if (!active(run)) return;
            }
            end = buffer.indexOf('\n\n');
          }
        }
        if (!abort.signal.aborted)
          throw new Error('Stream ended before completion');
      } finally {
        await reader.cancel().catch(() => undefined);
        reader.releaseLock();
      }
    }
    function connect() {
      if (abort.signal.aborted) return;
      void follow().catch((cause) => {
        if (abort.signal.aborted) return;
        if (cause instanceof InvalidStream || failures >= 3) {
          setStreamNotice(
            'Stream interrupted. Reload durable history to reconnect.',
          );
          return;
        }
        const delay = 1000 * 2 ** failures++;
        setStreamNotice(`Reconnecting to the saved run (${failures}/3)…`);
        timer = setTimeout(connect, delay);
      });
    }
    connect();
    return () => {
      clearTimeout(timer);
      abort.abort();
    };
  }, [selectedId, workspaceId, compare, threadId, replaceRun, reload]);

  async function send(input: OfflineCommand) {
    setBusy(true);
    setError('');
    setRetry(null);
    try {
      if (input.operation === 'create_thread') {
        const thread = await command(input, offlineThreadSchema);
        setThreads((list) => [
          thread,
          ...list.filter((t) => t.id !== thread.id),
        ]);
        setRuns([]);
        setThreadId(thread.id);
        setTitle('');
      } else if (input.operation === 'submit') {
        const run = await command(input, offlineRunSchema);
        replaceRun(run);
        setPrompt('');
      }
    } catch (cause) {
      setRetry(input);
      setError(cause instanceof Error ? cause.message : 'Request failed.');
    } finally {
      setBusy(false);
    }
  }
  async function cancel(run: OfflineRun, model: FixtureModel | null) {
    setError('');
    try {
      await command(
        { operation: 'cancel', workspace_id: workspaceId, id: run.id, model },
        z.object({ status: z.string() }),
      );
      replaceRun(
        await command(
          { operation: 'read', workspace_id: workspaceId, id: run.id },
          offlineRunSchema,
        ),
      );
    } catch {
      setError('Cancellation outcome unknown. Reload history.');
    }
  }
  function submit(regenerate: OfflineRun | null = null) {
    const text = regenerate?.prompt ?? prompt;
    if (!text.trim() || !models.length || (!compare && !threadId)) return;
    void send({
      operation: 'submit',
      workspace_id: workspaceId,
      id: crypto.randomUUID(),
      thread_id: compare ? null : threadId,
      prompt: text,
      models,
      regenerate_id: regenerate?.id ?? null,
    });
  }
  return (
    <section className="dashboard-content">
      <h2>{compare ? 'Offline model comparison' : 'Offline chat'}</h2>
      <p className="feedback">
        Disposable synthetic fixture execution only. No real provider,
        credential, inference charge or paid fallback.
      </p>
      {streamNotice && <p role="status">{streamNotice}</p>}
      {error && (
        <p role="alert" className="feedback feedback-error">
          {error}
        </p>
      )}
      <button
        type="button"
        className="button-secondary"
        onClick={() => {
          setError('');
          setReload((n) => n + 1);
        }}
      >
        Reload durable history
      </button>
      {retry && (
        <button
          type="button"
          className="button-secondary"
          disabled={busy}
          onClick={() => void send(retry)}
        >
          Retry same request
        </button>
      )}
      {!compare && (
        <aside className="dashboard-card" aria-label="Conversations">
          <h3>Conversations</h3>
          <form
            onSubmit={(event) => {
              event.preventDefault();
              void send({
                operation: 'create_thread',
                workspace_id: workspaceId,
                id: crypto.randomUUID(),
                title,
              });
            }}
          >
            <label htmlFor="offline-title">Conversation title</label>
            <input
              id="offline-title"
              maxLength={120}
              value={title}
              onChange={(event) => setTitle(event.target.value)}
              required
            />
            <button
              type="submit"
              className="button-primary"
              disabled={busy || !title.trim()}
            >
              Create conversation
            </button>
          </form>
          {threads.map((thread) => (
            <button
              className="button-secondary"
              key={thread.id}
              type="button"
              aria-pressed={threadId === thread.id}
              disabled={busy}
              onClick={() => {
                setRuns([]);
                setThreadId(thread.id);
              }}
            >
              {thread.title}
            </button>
          ))}
        </aside>
      )}
      <form
        className="dashboard-card"
        onSubmit={(event) => {
          event.preventDefault();
          submit();
        }}
      >
        <fieldset>
          <legend>
            {compare ? 'Select fixture models' : 'Select fixture model'}
          </legend>
          {fixtureModels.map((model) => (
            <label key={model}>
              <input
                type={compare ? 'checkbox' : 'radio'}
                name="fixture-model"
                checked={models.includes(model)}
                onChange={(event) =>
                  setModels(
                    compare
                      ? event.target.checked
                        ? [...models, model]
                        : models.filter((m) => m !== model)
                      : [model],
                  )
                }
              />
              {model}
            </label>
          ))}
        </fieldset>
        <label htmlFor="offline-prompt">Message</label>
        <textarea
          id="offline-prompt"
          maxLength={4000}
          rows={5}
          value={prompt}
          onChange={(event) => setPrompt(event.target.value)}
          required
        />
        <button
          className="button-primary"
          type="submit"
          disabled={
            busy ||
            !!selectedId ||
            !prompt.trim() ||
            (compare ? models.length < 2 : !threadId)
          }
        >
          {compare ? 'Compare models' : 'Send message'}
        </button>
      </form>
      <section aria-label="Durable run history" aria-live="polite">
        <h3>{compare ? 'Comparison results' : 'Conversation timeline'}</h3>
        {runs.length === 0 && <p>No saved runs.</p>}
        {runs.map((run, index) => (
          <article key={run.id} className="dashboard-card">
            <strong>
              {run.regenerate_id ? 'Regenerated response' : 'User message'}
            </strong>
            <p>{run.prompt}</p>
            <p>
              Status:{' '}
              {run.cancel_requested && active(run)
                ? 'cancellation requested'
                : run.state}
            </p>
            {active(run) && (
              <button
                type="button"
                className="button-secondary"
                onClick={() => void cancel(run, null)}
              >
                Cancel run
              </button>
            )}
            {!compare && !run.result && run.deltas.length > 0 && (
              <p>{run.deltas.map((d) => d.text).join('')}</p>
            )}
            {run.error_code && <p>{run.error_code}</p>}
            {run.models.map((model) => {
              const lane = run.result?.lanes.find((r) => r.model_id === model);
              const cancelled = run.cancelled_models.includes(model);
              return (
                <div key={model}>
                  <h4>{model}</h4>
                  {cancelled ? (
                    <p>Lane cancelled.</p>
                  ) : lane ? (
                    <>
                      <p>{lane.text ?? lane.error_code}</p>
                      {lane.usage && (
                        <p>
                          Synthetic units: {lane.usage.total_units}; no real
                          billing.
                        </p>
                      )}
                    </>
                  ) : null}
                  {compare && active(run) && !cancelled && (
                    <button
                      type="button"
                      className="button-secondary"
                      onClick={() => void cancel(run, model)}
                    >
                      Cancel {model}
                    </button>
                  )}
                </div>
              );
            })}
            {!compare &&
              !selectedId &&
              index === runs.length - 1 &&
              ['succeeded', 'failed', 'cancelled'].includes(run.state) && (
                <button
                  type="button"
                  className="button-secondary"
                  disabled={busy}
                  onClick={() => submit(run)}
                >
                  Regenerate latest response
                </button>
              )}
          </article>
        ))}
      </section>
    </section>
  );
}
