'use client';

import { useEffect, useRef, useState } from 'react';
import {
  geminiAgent,
  geminiHistory,
  geminiCancel,
  type GeminiAgent,
  type GeminiRun,
  type GeminiCommand,
} from '@/lib/gemini-chat';

async function command(input: GeminiCommand, signal?: AbortSignal) {
  const response = await fetch('/api/ai/gemini-chat', {
    method: 'POST',
    credentials: 'same-origin',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify(input),
    cache: 'no-store',
    signal,
  });
  if (!response.ok) throw new Error('Agent operation not confirmed');
  return (await response.json()).data as unknown;
}

export default function GeminiAgentWorkspace({
  workspaceId,
}: {
  workspaceId: string;
}) {
  const [roots, setRoots] = useState<GeminiRun[]>([]);
  const [selected, setSelected] = useState<string | null>(null);
  const [view, setView] = useState<GeminiAgent | null>(null);
  const [task, setTask] = useState('');
  const [maximum, setMaximum] = useState(256);
  const [consent, setConsent] = useState(false);
  const [busy, setBusy] = useState(false);
  const [notice, setNotice] = useState('');
  const [reload, setReload] = useState(0);
  const operation = useRef(false);
  const controller = useRef<AbortController | null>(null);

  useEffect(() => () => controller.current?.abort(), []);
  useEffect(() => {
    if (busy) return;
    const abort = new AbortController();
    let timer: ReturnType<typeof setTimeout>;
    const deadline = Date.now() + 5 * 60 * 1000;
    async function read() {
      try {
        const rows = geminiHistory.parse(
          await command(
            { operation: 'agent_list', workspace_id: workspaceId },
            abort.signal,
          ),
        );
        if (abort.signal.aborted) return;
        setRoots(rows);
        if (selected) {
          const current = geminiAgent.parse(
            await command(
              {
                operation: 'agent_read',
                workspace_id: workspaceId,
                root_id: selected,
              },
              abort.signal,
            ),
          );
          if (abort.signal.aborted) return;
          setView(current);
          if (
            Date.now() < deadline &&
            current.stages.some(
              (stage) =>
                stage.run &&
                (['queued', 'running'].includes(stage.run.state) ||
                  stage.run.answer_state === 'accounting_pending'),
            )
          )
            timer = setTimeout(read, 3000);
        }
      } catch {
        if (!abort.signal.aborted) {
          setView(null);
          setNotice('Agent history unavailable. Refresh before proceeding.');
        }
      }
    }
    void read();
    return () => {
      abort.abort();
      clearTimeout(timer);
    };
  }, [workspaceId, selected, reload, busy]);

  async function send(input: GeminiCommand) {
    if (operation.current) return;
    operation.current = true;
    setBusy(true);
    setNotice('');
    const abort = new AbortController();
    controller.current = abort;
    try {
      const raw = await command(input, abort.signal);
      if (abort.signal.aborted) return;
      if (input.operation === 'cancel') {
        geminiCancel.parse(raw);
        setReload((value) => value + 1);
      } else {
        const next = geminiAgent.parse(raw);
        setSelected(next.root_id);
        setView(next);
        if (input.operation === 'agent_start') {
          setTask('');
          setConsent(false);
        }
      }
    } catch {
      if (!abort.signal.aborted)
        setNotice(
          'Operation not confirmed. Refresh the saved plan before proceeding. No automatic retry.',
        );
    } finally {
      if (controller.current === abort) controller.current = null;
      operation.current = false;
      if (!abort.signal.aborted) setBusy(false);
    }
  }

  const nextStage = view?.next_stage;
  return (
    <section aria-label="Governed Gemini Agent Studio">
      <h2>Gemini Agent Studio</h2>
      <p>
        Draft, review and finalize with your authorized Gemini model. Each stage
        is a separate durable request. You authorize every stage, and the next
        stage waits for independently verified zero-cost results. No automatic
        model fallback or tool execution.
      </p>
      {notice && <p role="alert">{notice}</p>}
      <form
        onSubmit={(event) => {
          event.preventDefault();
          if (
            !consent ||
            !task.trim() ||
            new TextEncoder().encode(task).length > 1200 ||
            !Number.isInteger(maximum) ||
            maximum < 1 ||
            maximum > 512
          )
            return;
          void send({
            operation: 'agent_start',
            workspace_id: workspaceId,
            id: crypto.randomUUID(),
            task,
            max_output: maximum,
            consent: true,
          });
        }}
      >
        <label>
          Agent task
          <textarea
            required
            maxLength={1200}
            value={task}
            onChange={(event) => setTask(event.target.value)}
            disabled={busy}
          />
        </label>
        <label>
          Final output token limit
          <input
            type="number"
            min={1}
            max={512}
            step={1}
            value={maximum}
            required
            onChange={(event) => setMaximum(Number(event.target.value))}
            disabled={busy}
          />
        </label>
        <label>
          <input
            type="checkbox"
            required
            checked={consent}
            onChange={(event) => setConsent(event.target.checked)}
            disabled={busy}
          />{' '}
          Send this task to Gemini for the draft stage.
        </label>
        <button
          className="button-primary"
          disabled={busy || !consent || !task.trim()}
        >
          Queue draft
        </button>
      </form>
      <h3>Recent saved plans</h3>
      <button
        type="button"
        disabled={busy}
        onClick={() => setReload((value) => value + 1)}
      >
        Refresh history
      </button>
      {roots.map((row) => (
        <p key={row.id}>
          <button
            type="button"
            disabled={busy}
            onClick={() => {
              setView(null);
              setSelected(row.id);
            }}
          >
            {row.id.slice(0, 8)} · {row.state.replaceAll('_', ' ')}
          </button>
        </p>
      ))}
      {view && view.root_id === selected && (
        <section className="feedback">
          <h3>Saved plan</h3>
          <p>{view.task}</p>
          {view.stages.map((stage) => (
            <article key={stage.id}>
              <h4>{stage.role}</h4>
              {stage.run ? (
                <>
                  <p role="status">
                    {stage.run.state.replaceAll('_', ' ')} ·{' '}
                    {stage.run.answer_state.replaceAll('_', ' ')}
                  </p>
                  {stage.run.answer_state === 'available' && (
                    <>
                      <pre
                        style={{
                          whiteSpace: 'pre-wrap',
                          overflowWrap: 'anywhere',
                        }}
                      >
                        {stage.run.answer}
                      </pre>
                      <p>
                        {stage.run.usage?.output_tokens} output tokens ·
                        independently verified zero cost
                      </p>
                    </>
                  )}
                  {stage.run.error_code && (
                    <p role="alert">{stage.run.error_code}</p>
                  )}
                  {['queued', 'running'].includes(stage.run.state) && (
                    <button
                      type="button"
                      disabled={busy}
                      onClick={() => {
                        if (window.confirm('Cancel this stage?'))
                          void send({
                            operation: 'cancel',
                            workspace_id: workspaceId,
                            id: stage.id,
                          });
                      }}
                    >
                      Cancel stage
                    </button>
                  )}
                </>
              ) : (
                <p>No accessible stage result.</p>
              )}
            </article>
          ))}
          {nextStage && (
            <button
              type="button"
              className="button-primary"
              disabled={busy}
              onClick={() => {
                if (
                  window.confirm(
                    'Send the task and bounded verified-answer excerpts to Gemini for the ' +
                      nextStage +
                      ' stage? Excerpts are saved with the new request.',
                  )
                )
                  void send({
                    operation: 'agent_advance',
                    workspace_id: workspaceId,
                    root_id: view.root_id,
                    stage: nextStage,
                    consent: true,
                  });
              }}
            >
              Queue or recover {nextStage}
            </button>
          )}
        </section>
      )}
    </section>
  );
}
