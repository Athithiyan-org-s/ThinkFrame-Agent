'use client';

import ObjectiveIntakePanel from './objective-intake-panel';

import { useEffect, useState } from 'react';
import {
  agentResponseSchema,
  type AgentCommand,
  type AgentDefinition,
  type AgentRun,
} from '@ai-platform/contracts';

async function command(input: AgentCommand, signal?: AbortSignal) {
  const response = await fetch('/api/ai/agents', {
    method: 'POST',
    credentials: 'same-origin',
    cache: 'no-store',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify(input),
    signal: signal ?? AbortSignal.timeout(15000),
  });
  if (!response.ok)
    throw new Error('Agent request failed. Reload before retrying.');
  const parsed = agentResponseSchema.parse(await response.json());
  if (parsed.operation !== input.operation)
    throw new Error('Invalid agent response');
  return parsed;
}

const initial = {
  title: '',
  instructions: '',
  model: 'fixture/alpha' as AgentDefinition['model'],
  step_limit: 3,
  unit_limit: 16000,
  timeout_seconds: 60,
};

export default function AgentWorkspace({
  workspaceId,
}: {
  workspaceId: string;
}) {
  const [agents, setAgents] = useState<AgentDefinition[]>([]);
  const [selected, setSelected] = useState<AgentDefinition | null>(null);
  const [form, setForm] = useState(initial);
  const [runs, setRuns] = useState<AgentRun[]>([]);
  const [prompt, setPrompt] = useState('');
  const [error, setError] = useState('');
  const [busy, setBusy] = useState(false);
  const [retry, setRetry] = useState<AgentCommand | null>(null);
  const [reload, setReload] = useState(0);
  const agentId = selected?.id;

  useEffect(() => {
    const abort = new AbortController();
    command({ operation: 'agents', workspace_id: workspaceId }, abort.signal)
      .then((r) => {
        if (!abort.signal.aborted && r.operation === 'agents')
          setAgents(r.data);
      })
      .catch(() => {
        if (!abort.signal.aborted) setError('Agent history unavailable.');
      });
    return () => abort.abort();
  }, [workspaceId, reload]);
  useEffect(() => {
    if (!agentId) return;
    const abort = new AbortController();
    let timer: ReturnType<typeof setTimeout>;
    async function poll() {
      try {
        const r = await command(
          { operation: 'runs', workspace_id: workspaceId, agent_id: agentId! },
          abort.signal,
        );
        if (abort.signal.aborted || r.operation !== 'runs') return;
        setRuns(r.data);
        if (r.data.some((x) => x.state === 'queued' || x.state === 'running'))
          timer = setTimeout(poll, 500);
      } catch {
        if (!abort.signal.aborted)
          setError('Run history unavailable. Refresh to reconnect.');
      }
    }
    void poll();
    return () => {
      abort.abort();
      clearTimeout(timer);
    };
  }, [agentId, workspaceId, reload]);
  async function send(input: AgentCommand) {
    setBusy(true);
    setError('');
    setRetry(null);
    try {
      const r = await command(input);
      if (r.operation === 'save') {
        setAgents((old) => [r.data, ...old.filter((x) => x.id !== r.data.id)]);
        setSelected(r.data);
      }
      if (r.operation === 'submit') {
        setRuns((old) => [r.data, ...old.filter((x) => x.id !== r.data.id)]);
        setPrompt('');
      }
      setReload((x) => x + 1);
    } catch (e) {
      setError(e instanceof Error ? e.message : 'Request failed.');
      setRetry(input);
    } finally {
      setBusy(false);
    }
  }

  function selectAgent(a: AgentDefinition) {
    setSelected(a);
    setRuns([]);
    setForm({
      title: a.title,
      instructions: a.instructions,
      model: a.model,
      step_limit: a.step_limit,
      unit_limit: a.unit_limit,
      timeout_seconds: a.timeout_seconds,
    });
  }

  return (
    <section className="dashboard-welcome" aria-label="Offline Agent Studio">
      <p className="page-eyebrow">Disposable synthetic execution only</p>
      <h2>Agent Studio</h2>
      <ObjectiveIntakePanel key={workspaceId + ('agent_studio')} workspace={workspaceId}
        origin={'agent_studio'} draft={prompt} />
      <p>
        Versioned definitions and fenced task runs. No external tools, provider
        credentials or live inference.
      </p>
      {error && <p role="alert">{error}</p>}
      <button
        className="button-secondary"
        type="button"
        disabled={busy}
        onClick={() => setReload((x) => x + 1)}
      >
        Refresh agents and runs
      </button>
      {retry && (
        <button
          className="button-secondary"
          type="button"
          disabled={busy}
          onClick={() => void send(retry)}
        >
          Retry same request
        </button>
      )}
      <div aria-label="Agent definitions">
        <button
          className="button-secondary"
          type="button"
          disabled={busy || !!retry}
          onClick={() => {
            setSelected(null);
            setForm(initial);
            setRuns([]);
          }}
        >
          New agent
        </button>
        {agents.map((a) => (
          <button
            className="button-secondary"
            type="button"
            disabled={busy || !!retry}
            key={a.id}
            onClick={() => selectAgent(a)}
          >
            {a.title} · v{a.version}
          </button>
        ))}
      </div>
      <form
        onSubmit={(e) => {
          e.preventDefault();
          void send({
            operation: 'save',
            workspace_id: workspaceId,
            id: selected?.id ?? crypto.randomUUID(),
            expected_version: selected?.version ?? 0,
            ...form,
          });
        }}
      >
        <label>
          Agent title{' '}
          <input
            required
            maxLength={120}
            value={form.title}
            onChange={(e) => setForm({ ...form, title: e.target.value })}
          />
        </label>
        <label>
          Instructions{' '}
          <textarea
            required
            maxLength={2000}
            value={form.instructions}
            onChange={(e) => setForm({ ...form, instructions: e.target.value })}
          />
        </label>
        <label>
          Fixture model{' '}
          <select
            value={form.model}
            onChange={(e) =>
              setForm({
                ...form,
                model: e.target.value as AgentDefinition['model'],
              })
            }
          >
            {['fixture/alpha', 'fixture/beta', 'fixture/slow'].map((x) => (
              <option key={x}>{x}</option>
            ))}
          </select>
        </label>
        <label>
          Step limit{' '}
          <input
            type="number"
            min={1}
            max={25}
            required
            value={form.step_limit}
            onChange={(e) =>
              setForm({ ...form, step_limit: e.target.valueAsNumber })
            }
          />
        </label>
        <label>
          Synthetic byte-unit budget{' '}
          <input
            type="number"
            min={1024}
            max={65536}
            required
            value={form.unit_limit}
            onChange={(e) =>
              setForm({ ...form, unit_limit: e.target.valueAsNumber })
            }
          />
        </label>
        <label>
          Deadline seconds{' '}
          <input
            type="number"
            min={10}
            max={120}
            required
            value={form.timeout_seconds}
            onChange={(e) =>
              setForm({ ...form, timeout_seconds: e.target.valueAsNumber })
            }
          />
        </label>
        <button
          className="button-primary"
          disabled={busy || !!retry || selected?.version === 20}
          type="submit"
        >
          {selected ? 'Save new version' : 'Create agent'}
        </button>
      </form>
      {selected && (
        <section aria-label="Agent execution">
          <h3>
            {selected.title} · Version {selected.version}
          </h3>
          <form
            onSubmit={(e) => {
              e.preventDefault();
              void send({
                operation: 'submit',
                workspace_id: workspaceId,
                id: crypto.randomUUID(),
                agent_id: selected.id,
                agent_version: selected.version,
                prompt,
              });
            }}
          >
            <label>
              Run objective{' '}
              <textarea
                required
                maxLength={4000}
                value={prompt}
                onChange={(e) => setPrompt(e.target.value)}
              />
            </label>
            <button
              className="button-primary"
              type="submit"
              disabled={busy || !!retry}
            >
              Start synthetic agent run
            </button>
          </form>
          <h3>Run history</h3>
          {runs.map((r) => (
            <article key={r.id} aria-label={'Agent run ' + r.id}>
              <p>
                {r.prompt} · v{r.agent_version}
              </p>
              <p role="status">{r.state}</p>
              {r.error_code && <p role="alert">{r.error_code}</p>}
              <ol>
                {r.steps.map((s) => (
                  <li key={s.sequence}>
                    <strong>{s.action}</strong>
                    <p>{s.text}</p>
                    <p>{s.input_units + s.output_units} synthetic units</p>
                  </li>
                ))}
              </ol>
              {r.result && (
                <p>
                  Completed {r.result.completed_steps} steps ·{' '}
                  {r.result.total_units} synthetic units
                </p>
              )}
              {(r.state === 'queued' || r.state === 'running') && (
                <button
                  className="button-secondary"
                  type="button"
                  disabled={busy || r.cancel_requested}
                  onClick={() =>
                    void send({
                      operation: 'cancel',
                      workspace_id: workspaceId,
                      id: r.id,
                    })
                  }
                >
                  Cancel agent run
                </button>
              )}
            </article>
          ))}
        </section>
      )}
    </section>
  );
}
