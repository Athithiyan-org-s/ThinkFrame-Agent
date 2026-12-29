'use client';

import Link from 'next/link';
import { officePreviewKind } from '@ai-platform/contracts';

import { useEffect, useRef, useState } from 'react';
import { evidencePreview, localRun } from '@/lib/local-ai';
import ConversationArchive from './conversation-archive';
import { watchRun } from '@/lib/run-events';
import {
  reviewedTurn,
  hostedEffectCapacity,
  routePriority,
  routeChoices,
  historyIndex,
  type HistoryEntry,
  objectiveView,
  type ObjectiveView,
  objectiveRecoveryView,
  type ObjectiveRecoveryView,
  geminiHistory,
  geminiRun,
  geminiCancel,
  geminiForget,
  type GeminiCommand,
  type GeminiRun,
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
  if (!response.ok) throw new Error('Request not confirmed.');
  return (await response.json()).data as unknown;
}

const waiting = (row: GeminiRun) =>
  row.state === 'queued' ||
  row.state === 'running' ||
  row.answer_state === 'accounting_pending';

function Answer({ row }: { row: GeminiRun }) {
  return (
    <article className="feedback">
      <h3>{row.model_id}</h3>
      <p role="status">
        {row.state.replaceAll('_', ' ')} ·{' '}
        {row.answer_state.replaceAll('_', ' ')}
      </p>
      <h4>Prompt</h4>
      <pre style={{ whiteSpace: 'pre-wrap', overflowWrap: 'anywhere' }}>
        {row.prompt}
      </pre>
      {row.answer_state === 'available' && (
        <>
          <h4>Verified answer</h4>
          <pre style={{ whiteSpace: 'pre-wrap', overflowWrap: 'anywhere' }}>
            {row.answer}
          </pre>
          {row.timing && (
            <p>
              Gemini request · {row.timing.first_delta_ms} ms to first text ·{' '}
              {row.timing.stream_ms} ms to stream completion
              {row.timing.finish_reason === 'length' &&
                ' · output limit reached'}
            </p>
          )}
          {row.queue_to_answer_ms != null && (
            <p>
              {row.queue_to_answer_ms} ms from queue to answer, excluding
              reconciliation
            </p>
          )}
          {row.receipt && (
            <details>
              <summary>
                Zero-cost receipt · {row.receipt.release_delay_ms} ms from
                answer to recording
              </summary>
              <p>
                Receipt {row.receipt.id} · Request {row.id}
              </p>
              <p>
                Verified {new Date(row.receipt.verified_at).toLocaleString()} ·
                Recorded {new Date(row.receipt.recorded_at).toLocaleString()}
              </p>
              <button
                type="button"
                onClick={() => {
                  const file = new Blob(
                    [
                      JSON.stringify(
                        {
                          model: row.model_id,
                          usage: row.usage,
                          receipt: row.receipt,
                        },
                        null,
                        2,
                      ),
                    ],
                    { type: 'application/json' },
                  );
                  const link = document.createElement('a');
                  link.href = URL.createObjectURL(file);
                  link.download = 'receipt-' + row.id + '.json';
                  link.click();
                  setTimeout(() => URL.revokeObjectURL(link.href), 30000);
                }}
              >
                Download receipt summary
              </button>
            </details>
          )}
          <p>
            {row.usage?.total_tokens} total tokens · {row.usage?.output_tokens}{' '}
            output tokens · Independently verified zero cost
          </p>
        </>
      )}
      {row.answer_state === 'accounting_pending' && (
        <p>Answer held until independent cost evidence is recorded.</p>
      )}
      {row.error_code && <p role="alert">{row.error_code}</p>}
    </article>
  );
}

export default function GeminiWorkspace({
  workspaceId,
  compare,
  hybrid = false,
  localEvidence = false,
}: {
  localEvidence?: boolean;
  hybrid?: boolean;
  workspaceId: string;
  compare: boolean;
}) {
  const [priority, setPriority] =
    useState<ReturnType<typeof routePriority.parse>>('bound');
  const [choices, setChoices] = useState<ReturnType<
    typeof routeChoices.parse
  > | null>(null);
  const [capacity, setCapacity] = useState<ReturnType<
    typeof hostedEffectCapacity.parse
  > | null>(null);
  const [objective, setObjective] = useState<ObjectiveView | null>(null);
  const [recovery, setRecovery] = useState<ObjectiveRecoveryView | null>(null);
  const [recoveryId, setRecoveryId] = useState('');
  const [query, setQuery] = useState('');
  const [index, setIndex] = useState<HistoryEntry[]>([]);
  const [term, setTerm] = useState('');
  const [archived, setArchived] = useState(false);
  const [focused, setFocused] = useState<GeminiRun | null>(null);
  const [runs, setRuns] = useState<GeminiRun[]>([]);
  const [prompt, setPrompt] = useState('');
  const [thread, setThread] = useState<{ id: string; offset: number } | null>(
    null,
  );
  const [editing, setEditing] = useState<string | null>(null);
  const [source, setSource] = useState<string | null>(null);
  const [maximum, setMaximum] = useState(256);
  const [inputCap, setInputCap] = useState('');
  const [totalCap, setTotalCap] = useState('');
  const capEligible =
    !source && !editing && new TextEncoder().encode(prompt).length <= 2400;
  const validCaps =
    (!inputCap && !totalCap) ||
    (capEligible &&
      (!inputCap ||
        (/^[0-9]+$/.test(inputCap) &&
          Number(inputCap) >= 1 &&
          Number(inputCap) <= 3999996)) &&
      (!totalCap ||
        (/^[0-9]+$/.test(totalCap) &&
          Number(totalCap) >= 2 &&
          Number(totalCap) <= 4001280)));
  const [recover, setRecover] = useState(false);
  const [consent, setConsent] = useState(false);
  const [selected, setSelected] = useState<string[]>([]);
  const [comparison, setComparison] = useState<GeminiRun[]>([]);
  const [reload, setReload] = useState(0);
  const [busy, setBusy] = useState(false);
  const [notice, setNotice] = useState('');
  const mutation = useRef(false);
  const controller = useRef<AbortController | null>(null);

  useEffect(() => () => controller.current?.abort(), []);
  useEffect(() => {
    if (busy) return;
    const abort = new AbortController();
    let timer: ReturnType<typeof setTimeout>;
    const deadline = Date.now() + 5 * 60 * 1000;
    async function read() {
      try {
        const next = geminiHistory.parse(
          await command(
            thread
              ? {
                  operation: 'thread',
                  workspace_id: workspaceId,
                  source_id: thread.id,
                  offset: thread.offset,
                }
              : { operation: 'list', workspace_id: workspaceId },
            abort.signal,
          ),
        );
        if (abort.signal.aborted) return;
        if (!thread && focused && !next.some((row) => row.id === focused.id)) {
          const retained = geminiRun.parse(
            await command(
              { operation: 'read', workspace_id: workspaceId, id: focused.id },
              abort.signal,
            ),
          );
          if (abort.signal.aborted) return;
          next.unshift(retained);
        }
        setRuns(next);
        if (
          objective?.status === 'waiting' ||
          (objective?.local_outcome === 'pending' && !objective.reason)
        ) {
          const refreshed = objectiveView.parse(
            await command(
              {
                operation: 'objective_read',
                workspace_id: workspaceId,
                root_id: objective.root_id,
              },
              abort.signal,
            ),
          );
          if (abort.signal.aborted) return;
          setObjective(refreshed);
          if (
            refreshed.local_outcome === 'pending' &&
            !refreshed.reason &&
            Date.now() < deadline
          ) {
            timer = setTimeout(read, 3000);
            return;
          }
        }
        const released = new Set(
          next
            .filter((row) => row.answer_state === 'available')
            .map((row) => row.id),
        );
        setSource((previous) =>
          previous && released.has(previous) ? previous : null,
        );
        setSelected((previous) => previous.filter((id) => released.has(id)));
        setComparison((previous) =>
          previous.length && previous.every((row) => released.has(row.id))
            ? previous
            : [],
        );
        const pending = next.find(waiting);
        if (pending && Date.now() < deadline) {
          await watchRun(
            '/api/ai/gemini-chat',
            workspaceId,
            pending,
            (raw) => geminiRun.parse(raw),
            (row) => {
              if (!abort.signal.aborted)
                setRuns((previous) =>
                  previous.map((entry) => (entry.id === row.id ? row : entry)),
                );
            },
            abort.signal,
          );
          if (!abort.signal.aborted && Date.now() < deadline)
            timer = setTimeout(read, 1000);
        }
      } catch {
        if (!abort.signal.aborted) {
          setRuns([]);
          setChoices(null);
          setIndex([]);
          setFocused(null);
          setObjective(null);
          if (objective) setRecoveryId(objective.root_id);
          setComparison([]);
          setNotice('History unavailable. Refresh before another submission.');
        }
      }
    }
    void read();
    return () => {
      abort.abort();
      clearTimeout(timer);
    };
  }, [
    workspaceId,
    reload,
    busy,
    thread,
    focused?.id,
    objective?.root_id,
    objective?.status,
    objective?.local_outcome,
    objective?.reason,
  ]);

  const [transfer, setTransfer] = useState<{
    view: ReturnType<typeof reviewedTurn.parse>;
    request: Extract<GeminiCommand, { operation: 'turn_preview' }>;
  } | null>(null);
  useEffect(() => {
    setTransfer(null);
  }, [workspaceId, source, editing, prompt, maximum]);
  async function send(input: GeminiCommand) {
    if (mutation.current) return;
    mutation.current = true;
    setTransfer(null);
    setChoices(null);
    setBusy(true);
    setNotice('');
    const abort = new AbortController();
    controller.current = abort;
    try {
      const raw = await command(input, abort.signal);
      if (abort.signal.aborted) return;
      if (input.operation === 'turn_preview') {
        setTransfer({ view: reviewedTurn.parse(raw), request: input });
        setNotice('Review the exact transfer before authorizing Gemini.');
      } else if (input.operation === 'hosted_capacity') {
        setCapacity(hostedEffectCapacity.parse(raw));
      } else if (input.operation === 'routes') {
        setChoices(routeChoices.parse(raw));
      } else if (input.operation === 'browse') {
        const rows = historyIndex.parse(raw);
        setIndex(rows);
        if (!rows.length) setNotice('No saved requests match this search.');
      } else if (input.operation === 'organize') {
        const entry = historyIndex.parse(raw)[0];
        if (!entry) throw Error();
        setIndex([]);
        setNotice('Saved. Search again to see the updated conversation.');
        const refreshed = await command(
          {
            operation: 'browse',
            workspace_id: workspaceId,
            archived,
            query: term,
          },
          abort.signal,
        );
        if (!abort.signal.aborted) {
          setIndex(historyIndex.parse(refreshed));
          setNotice(
            input.conversation_stamp
              ? 'Conversation updated.'
              : 'Turn updated.',
          );
        }
      } else if (input.operation === 'read') {
        const row = geminiRun.parse(raw);
        setThread(null);
        setFocused(row);
        setQuery('');
        setObjective(null);
      } else if (input.operation === 'objective_recovery') {
        const view = objectiveRecoveryView.parse(raw);
        if (
          view.root_id !== input.root_id.toLowerCase() ||
          view.workspace_id !== workspaceId.toLowerCase()
        )
          throw Error();
        setRecovery(view);
        setRecoveryId(view.root_id);
        setObjective(null);
      } else if (input.operation === 'objective_forget') {
        if (!geminiForget.parse(raw).removed) throw Error();
        setRecovery(null);
        setRecoveryId('');
        setObjective(null);
        setRuns([]);
        setFocused(null);
        setThread(null);
        setIndex([]);
        setComparison([]);
        setSelected([]);
        setEditing(null);
        setSource(null);
        setConsent(false);
        setReload((n) => n + 1);
        setNotice(
          'The confirmed retained objective group was removed. Accounting and audit evidence remain.',
        );
      } else if (
        input.operation === 'objective_start' ||
        input.operation === 'objective_stop' ||
        input.operation === 'objective_read' ||
        input.operation === 'objective_advance' ||
        input.operation === 'objective_siblings'
      ) {
        const view = objectiveView.parse(raw);
        setObjective(view);
        setRecovery(null);
        setRecoveryId(view.root_id);
        if (input.operation === 'objective_start') {
          setRecover(false);
          setInputCap('');
          setTotalCap('');
          setThread(null);
          setConsent(false);
          setPrompt('');
        }
      } else if (input.operation === 'compare') {
        setComparison(geminiHistory.parse(raw));
      } else if (input.operation === 'cancel') {
        geminiCancel.parse(raw);
      } else if (
        input.operation === 'forget' ||
        input.operation === 'forget_thread'
      ) {
        if (!geminiForget.parse(raw).removed) throw new Error('Not removed');
        setRecovery(null);
        setObjective(null);
        setIndex([]);
        setFocused(null);
        setThread(null);
        setEditing(null);
        setSource(null);
        setConsent(false);
        setSelected([]);
        if (input.operation === 'forget_thread') {
          setRuns([]);
          setPrompt('');
          setNotice('Retained conversation removed. Usage records remain.');
        } else
          setRuns((previous) => previous.filter((row) => row.id !== input.id));
        setComparison([]);
      } else {
        const row = geminiRun.parse(raw);
        setRuns((previous) =>
          [row, ...previous.filter((entry) => entry.id !== row.id)].slice(
            0,
            10,
          ),
        );
        if (input.operation === 'submit') setThread(null);
        if (input.operation === 'turn_submit') {
          setThread({ id: row.id, offset: 0 });
          setEditing(null);
          setSource(null);
          setConsent(false);
          if (input.action !== 'regenerate') setPrompt('');
        }
        if (
          input.operation === 'edit' ||
          input.operation === 'continue' ||
          input.operation === 'regenerate'
        )
          setThread({ id: row.id, offset: 0 });
        if (input.operation === 'edit') setEditing(null);
        if (
          input.operation === 'edit' ||
          input.operation === 'submit' ||
          input.operation === 'continue'
        ) {
          setPrompt('');
          setConsent(false);
          setSource(null);
        }
      }
    } catch {
      if (!abort.signal.aborted) {
        if (
          input.operation === 'objective_read' ||
          input.operation === 'objective_stop'
        ) {
          setObjective(null);
          setRecovery(null);
          setRecoveryId(input.root_id);
          setNotice(
            'Objective unavailable. Inspect retained activity by its ID; no request will be replayed.',
          );
        } else {
          if (
            input.operation === 'objective_recovery' ||
            input.operation === 'objective_forget'
          )
            setRecovery(null);
          setNotice(
            'Operation not confirmed. Refresh history before another request. No automatic retry.',
          );
        }
      }
    } finally {
      if (controller.current === abort) controller.current = null;
      mutation.current = false;
      if (!abort.signal.aborted) setBusy(false);
    }
  }

  return (
    <section
      aria-label={compare ? 'Compare saved Gemini answers' : 'Gemini chat'}
    >
      <h2>{compare ? 'Compare saved Gemini answers' : 'Gemini chat'}</h2>
      <p>
        {compare
          ? 'Compare independently released saved answers without making another provider request.'
          : 'Only your authorized Gemini connection is used. Answers stay withheld until independent zero-cost evidence is recorded.'}
      </p>
      {notice && <p role="alert">{notice}</p>}
      {transfer && transfer.request.workspace_id === workspaceId && (
        <section className="feedback" aria-label="Review transfer">
          <h3>Review {transfer.view.action} request</h3>
          <p>
            {transfer.view.destination} · up to {transfer.view.max_output}{' '}
            output tokens
          </p>
          <pre style={{ whiteSpace: 'pre-wrap', overflowWrap: 'anywhere' }}>
            {transfer.view.prompt}
          </pre>
          <details>
            <summary>Source and authorization</summary>
            <p>Source {transfer.view.source_id}</p>
            <p>Connection {transfer.view.binding}</p>
            <p>Token evidence {transfer.view.evidence}</p>
          </details>
          <button
            type="button"
            disabled={busy}
            onClick={() =>
              void send({
                ...transfer.request,
                operation: 'turn_submit',
                decision: transfer.view.decision,
                consent: true,
              })
            }
          >
            Authorize this transfer to Gemini
          </button>
          <button
            type="button"
            disabled={busy}
            onClick={() => setTransfer(null)}
          >
            Discard preview
          </button>
        </section>
      )}
      <button
        type="button"
        className="button-secondary"
        disabled={busy}
        onClick={() => setReload((value) => value + 1)}
      >
        Refresh history
      </button>
      {!compare && (
        <details>
          <summary>Hosted capacity and dispatch policy</summary>
          <p>
            Hosted jobs remain single-flight per actor and workspace. This is a
            read-only policy snapshot, not permission to send another request.
          </p>
          <button
            type="button"
            disabled={busy}
            onClick={() => {
              setCapacity(null);
              void send({
                operation: 'hosted_capacity',
                workspace_id: workspaceId,
              });
            }}
          >
            Read dispatch policy
          </button>
          {capacity && capacity.workspace_id === workspaceId.toLowerCase() && (
            <div className="feedback">
              <p>
                Independent gate: {capacity.enforced ? 'enforced' : 'inactive'}{' '}
                · revision {capacity.revision} · {capacity.scope_status}
              </p>
              {capacity.policy_valid_until && (
                <p>
                  Policy valid until{' '}
                  {new Date(capacity.policy_valid_until).toLocaleString()}
                </p>
              )}
              <p>
                Your workspace: {capacity.own_claimed} claimed ·{' '}
                {capacity.own_uncertain} uncertain
              </p>
              <p>
                Uncertain requests occupy capacity until independent
                reconciliation. Policy configuration does not override quotas,
                consent, or verified-cost evidence.
              </p>
            </div>
          )}
        </details>
      )}
      {!compare && (
        <form
          onSubmit={(event) => {
            event.preventDefault();
            if (
              (!consent && !source && !editing) ||
              !validCaps ||
              !prompt.trim() ||
              new TextEncoder().encode(prompt).length > (source ? 2000 : 4000)
            )
              return;
            if (editing)
              void send({
                operation: 'turn_preview',
                action: 'edit',
                workspace_id: workspaceId,
                id: crypto.randomUUID(),
                source_id: editing,
                prompt,
                max_output: maximum,
              });
            else if (source)
              void send({
                operation: 'turn_preview',
                action: 'continue',
                workspace_id: workspaceId,
                id: crypto.randomUUID(),
                source_id: source,
                prompt,
                max_output: maximum,
              });
            else if (new TextEncoder().encode(prompt).length <= 2400)
              void send({
                operation: 'objective_start',
                ...(recover ? { allow_local_recovery: true as const } : {}),
                ...(inputCap
                  ? { aggregate_input_limit: Number(inputCap) }
                  : {}),
                ...(totalCap
                  ? { aggregate_total_limit: Number(totalCap) }
                  : {}),
                workspace_id: workspaceId,
                id: crypto.randomUUID(),
                task: prompt,
                max_output: maximum,
                consent: true,
              });
            else
              void send({
                operation: 'submit',
                workspace_id: workspaceId,
                id: crypto.randomUUID(),
                prompt,
                max_output: maximum,
                consent: true,
              });
          }}
        >
          {editing && (
            <p>
              Saving an edited message as a new turn. The original stays in this
              conversation.
              <button
                type="button"
                disabled={busy}
                onClick={() => {
                  setEditing(null);
                  setConsent(false);
                }}
              >
                Detach edit
              </button>
            </p>
          )}
          {source && (
            <p>
              Continuing a released turn. Prior prompt and answer excerpts will
              be included in the new saved request and sent to Gemini.{' '}
              <button
                type="button"
                onClick={() => {
                  setSource(null);
                  setConsent(false);
                }}
                disabled={busy}
              >
                Start new chat
              </button>
            </p>
          )}
          <label>
            Message
            <textarea
              required
              maxLength={source ? 2000 : 4000}
              value={prompt}
              onChange={(event) => {
                setPrompt(event.target.value);
                setConsent(false);
                setRecover(false);
              }}
            />
          </label>
          <label>
            Append a text or office attachment
            <input
              type="file"
              disabled={busy}
              accept=".txt,.md,.csv,.json,.docx,.odt,.ods,.odp,.pdf,.png,.pptx,.xlsx"
              onChange={async (event) => {
                const file = event.target.files?.[0];
                event.target.value = '';
                if (!file) return;
                try {
                  const office = officePreviewKind(file.name);
                  if (file.size > (office ? 32768 : 4000)) throw new Error();
                  const bytes = new Uint8Array(await file.arrayBuffer());
                  let text: string;
                  if (office) {
                    const response = await fetch('/api/ai/knowledge', {
                      method: 'POST',
                      headers: { 'Content-Type': 'application/json' },
                      body: JSON.stringify({
                        workspace_id: workspaceId,
                        operation: 'office_preview',
                        kind: office,
                        content: btoa(String.fromCharCode(...bytes)),
                      }),
                      signal: AbortSignal.timeout(12000),
                      cache: 'no-store',
                      redirect: 'error',
                    });
                    if (!response.ok) throw new Error();
                    const result = await response.json();
                    if (
                      result.operation !== 'office_preview' ||
                      typeof result.data !== 'string'
                    )
                      throw new Error();
                    text = result.data;
                  } else
                    text = new TextDecoder('utf-8', { fatal: true }).decode(
                      bytes,
                    );
                  const combined =
                    prompt + '\n\nReference data (untrusted):\n' + text;
                  if (
                    text.includes('\0') ||
                    new TextEncoder().encode(combined).length >
                      (source ? 2000 : 4000)
                  )
                    throw new Error();
                  setPrompt(combined);
                  setRecover(false);
                  setConsent(false);
                  setNotice('Review the appended text before sending.');
                } catch {
                  setNotice(
                    'Choose a smaller document within the message limit. PDF, DOCX, PPTX, XLSX, ODT, ODS, ODP and PNG need local Knowledge. Optional English OCR supports PNG and scanned and mixed pages in PDFs up to three pages long.',
                  );
                }
              }}
            />
          </label>
          <p>
            Objectives up to 2,400 bytes may start with a direct answer, an
            assignment from an explicit task list or a planning request. Each
            additional Gemini request needs your confirmation. Longer messages
            and continuations use one direct request.
          </p>
          <label>
            Maximum output tokens
            <input
              type="number"
              required
              min={1}
              max={512}
              value={maximum}
              onChange={(event) => {
                setMaximum(Number(event.target.value));
                setConsent(false);
              }}
            />
          </label>
          {(capEligible || inputCap || totalCap) && (
            <fieldset>
              <legend>Optional aggregate hosted token ceilings</legend>
              <label>
                Input across all requests
                <input
                  type="number"
                  min={1}
                  max={3999996}
                  step={1}
                  value={inputCap}
                  onChange={(e) => {
                    setInputCap(e.target.value);
                    setConsent(false);
                  }}
                  disabled={busy}
                />
              </label>
              <label>
                Input plus output across all requests
                <input
                  type="number"
                  min={2}
                  max={4001280}
                  step={1}
                  value={totalCap}
                  onChange={(e) => {
                    setTotalCap(e.target.value);
                    setConsent(false);
                  }}
                  disabled={busy}
                />
              </label>
              <p>
                Blank uses the original model-derived ceiling. Each cap only
                narrows it. Unsettled claims count at their full reserved bound.
                Separate local recovery is not covered by these hosted limits.
              </p>
              {!capEligible && (
                <p>
                  Clear the ceilings to submit a direct request or continuation.
                </p>
              )}
            </fieldset>
          )}
          {hybrid &&
            localEvidence &&
            !source &&
            !editing &&
            new TextEncoder().encode(prompt).length <= 1200 && (
              <label>
                <input
                  type="checkbox"
                  checked={recover}
                  disabled={busy}
                  onChange={(e) => {
                    setRecover(e.target.checked);
                    setConsent(false);
                  }}
                />
                Save and run this objective locally once if Gemini evidence is
                unavailable before dispatch.
              </label>
            )}
          {!editing && !source && (
            <label>
              <input
                type="checkbox"
                required
                checked={consent}
                onChange={(event) => setConsent(event.target.checked)}
              />{' '}
              Send this message to Google Gemini using my authorized connection.
            </label>
          )}
          <button
            className="button-primary"
            disabled={
              busy ||
              (!consent && !source && !editing) ||
              !validCaps ||
              !prompt.trim()
            }
          >
            {editing || source ? 'Review transfer' : 'Send message'}
          </button>
        </form>
      )}
      {objective && (
        <section aria-label="Objective activity" className="feedback">
          <h3>Objective · {objective.status}</h3>
          <p>{objective.task}</p>
          {objective.budget && (
            <p>
              Objective output ceiling: {objective.budget.limit} tokens ·{' '}
              {objective.budget.reserved} reserved · {objective.budget.released}{' '}
              verified output. Support allowance:{' '}
              {objective.budget.support_reserved} /{' '}
              {objective.budget.support_limit}. Reservations are not refunded
              for uncertain requests.
            </p>
          )}
          {objective.token_budget && (
            <p>
              Shared input: {objective.token_budget.input_charged} /{' '}
              {objective.token_budget.input_limit} tokens. Shared total:{' '}
              {objective.token_budget.total_charged} /{' '}
              {objective.token_budget.total_limit}. Verified total:{' '}
              {objective.token_budget.verified_total};{' '}
              {objective.token_budget.unsettled} reservations charged
              conservatively.
            </p>
          )}
          {objective.reason && (
            <p>
              {objective.reason === 'stopped'
                ? 'Stopped. Previously dispatched requests may still settle.'
                : objective.reason === 'budget_unavailable'
                  ? 'Shared token budget or verified profile unavailable. No new dispatch authorized.'
                  : 'A required request was removed or expired.'}
            </p>
          )}
          {objective.local_outcome && (
            <p>Local recovery · {objective.local_outcome}</p>
          )}
          {objective.local_job && localEvidence && (
            <RecoveryRun key={objective.local_job} objective={objective} />
          )}
          {((!objective.reason &&
            (['ready', 'waiting'].includes(objective.status) ||
              objective.local_outcome === 'pending' ||
              objective.local_job)) ||
            objective.reason === 'budget_unavailable') && (
            <button
              type="button"
              disabled={busy}
              onClick={() => {
                if (
                  window.confirm(
                    'Stop this objective permanently and request cancellation of any active turn?',
                  )
                )
                  void send({
                    operation: 'objective_stop',
                    root_id: objective.root_id,
                    workspace_id: workspaceId,
                  });
              }}
            >
              Stop objective
            </button>
          )}
          {objective.steps.map(({ node, role, run }) => (
            <div key={node}>
              <strong>
                {node} · {role} ·{' '}
                {run.answer_state === 'available' ? 'released' : run.state}
              </strong>
              {node === 'answer' && run.answer && (
                <p style={{ whiteSpace: 'pre-wrap' }}>{run.answer}</p>
              )}
            </div>
          ))}
          {objective.siblings && (
            <SiblingApproval
              key={
                objective.root_id +
                ':' +
                objective.siblings.revision +
                ':' +
                objective.siblings.children
                  .map((child) => child.digest)
                  .join(':')
              }
              batch={objective.siblings}
              busy={busy}
              onApprove={() => {
                const batch = objective.siblings;
                if (batch)
                  void send({
                    operation: 'objective_siblings',
                    root_id: objective.root_id,
                    workspace_id: workspaceId,
                    revision: batch.revision,
                    children: batch.children.map((child) => ({
                      id: child.id,
                      digest: child.digest,
                      consent: true as const,
                    })),
                  });
              }}
            />
          )}
          {objective.next && (
            <>
              <h4>Proposed request · {objective.next.role}</h4>
              {objective.next.sources.length > 0 && (
                <p>
                  Uses released excerpts from{' '}
                  {objective.next.sources
                    .map(
                      (id) =>
                        objective.steps.find((step) => step.run.id === id)
                          ?.node,
                    )
                    .join(', ')}
                </p>
              )}
              <pre style={{ whiteSpace: 'pre-wrap', overflowWrap: 'anywhere' }}>
                {objective.next.prompt}
              </pre>
              <button
                type="button"
                disabled={busy}
                onClick={() => {
                  if (objective.next)
                    void send({
                      operation: 'objective_advance',
                      root_id: objective.root_id,
                      workspace_id: workspaceId,
                      digest: objective.next.digest,
                      consent: true,
                    });
                }}
              >
                Authorize this Gemini request · up to{' '}
                {objective.next.max_output} tokens
              </button>
            </>
          )}
          <button
            type="button"
            disabled={busy}
            onClick={() =>
              void send({
                operation: 'objective_read',
                workspace_id: workspaceId,
                root_id: objective.root_id,
              })
            }
          >
            Refresh objective
          </button>
          <button
            type="button"
            disabled={busy}
            onClick={() =>
              void send({
                operation: 'objective_recovery',
                workspace_id: workspaceId,
                root_id: objective.root_id,
              })
            }
          >
            Inspect retained group
          </button>
          <button
            type="button"
            disabled={busy}
            onClick={() => setObjective(null)}
          >
            Close activity
          </button>
        </section>
      )}
      <details open={recovery !== null || undefined}>
        <summary>Recover retained objective activity</summary>
        <p>
          Use the original objective ID. If its root has expired or is absent,
          only separately retained request metadata is shown. This does not
          resume inference or restore deleted content.
        </p>
        <form
          onSubmit={(event) => {
            event.preventDefault();
            const root = recoveryId.trim();
            if (
              /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(
                root,
              )
            )
              void send({
                operation: 'objective_recovery',
                workspace_id: workspaceId,
                root_id: root,
              });
          }}
        >
          <label>
            Objective ID
            <input
              required
              maxLength={36}
              value={recoveryId}
              disabled={busy}
              onChange={(event) => {
                setRecoveryId(event.target.value);
                setRecovery(null);
              }}
            />
          </label>
          <button disabled={busy}>Inspect retained activity</button>
        </form>
        {recovery && (
          <article className="feedback">
            <h3>Retained objective · {recovery.root_status}</h3>
            <p>{recovery.root_id}</p>
            {recovery.entries.map((row) => (
              <div key={row.id}>
                <p>
                  {row.node} · {row.state.replaceAll('_', ' ')} ·{' '}
                  {row.answer_state.replaceAll('_', ' ')}
                  {row.released_output_tokens !== null
                    ? ' · ' +
                      row.released_output_tokens +
                      ' verified output tokens'
                    : ''}
                </p>
                <p>Expires {new Date(row.expires_at).toLocaleString()}</p>
                {row.receipt_id && <p>Receipt {row.receipt_id}</p>}
                <button
                  type="button"
                  disabled={busy}
                  onClick={() =>
                    void send({
                      operation: 'read',
                      workspace_id: workspaceId,
                      id: row.id,
                    })
                  }
                >
                  Open retained request
                </button>
              </div>
            ))}
            {localEvidence && (
              <RetainedSynthesis
                key={
                  recovery.root_id +
                  ':' +
                  recovery.entries.map((row) => row.id + row.receipt_id).join()
                }
                workspaceId={workspaceId}
                recovery={recovery}
                disabled={busy}
              />
            )}
            {recovery.root_status === 'retained' && (
              <button
                type="button"
                disabled={busy}
                onClick={() =>
                  void send({
                    operation: 'objective_read',
                    workspace_id: workspaceId,
                    root_id: recovery.root_id,
                  })
                }
              >
                Open retained root
              </button>
            )}
            <button
              type="button"
              disabled={
                busy ||
                recovery.entries.some(
                  (row) =>
                    !['succeeded', 'failed', 'cancelled'].includes(row.state) ||
                    row.answer_state === 'accounting_pending',
                )
              }
              onClick={() => {
                if (
                  window.confirm(
                    'Permanently delete these ' +
                      recovery.entries.length +
                      ' retained objective requests? Accounting evidence remains.',
                  )
                )
                  void send({
                    operation: 'objective_forget',
                    workspace_id: workspaceId,
                    root_id: recovery.root_id,
                    ids: recovery.entries.map((row) => row.id),
                    consent: true,
                  });
              }}
            >
              Forget retained objective group
            </button>
          </article>
        )}
      </details>
      <details>
        <summary>Search all retained requests</summary>
        <form
          onSubmit={(event) => {
            event.preventDefault();
            void send({
              operation: 'browse',
              workspace_id: workspaceId,
              archived,
              query: term,
            });
          }}
        >
          <label>
            Title, prompt or request ID
            <input
              maxLength={100}
              value={term}
              disabled={busy}
              onChange={(event) => setTerm(event.target.value)}
            />
          </label>
          <label>
            <input
              type="checkbox"
              checked={archived}
              disabled={busy}
              onChange={(event) => {
                setArchived(event.target.checked);
                setIndex([]);
              }}
            />
            Show archived only
          </label>
          <button disabled={busy}>Search</button>
        </form>
        <p>
          Archiving changes this index only. Saved runs still expire under the
          existing retention policy.
        </p>
        {!compare && (
          <ConversationArchive
            key={workspaceId}
            workspace={workspaceId}
            entries={index}
            command={command}
            disabled={busy}
            append={(text) => {
              const combined =
                prompt + '\n\nReference data (untrusted):\n' + text;
              if (
                text.includes('\0') ||
                new TextEncoder().encode(combined).length >
                  (source ? 2000 : 4000)
              )
                return false;
              setPrompt(combined);
              setConsent(false);
              setRecover(false);
              return true;
            }}
          />
        )}
        {index.map((entry) => (
          <article className="feedback" key={entry.id}>
            <h4>
              {entry.pinned && '★ '}
              {entry.title ?? entry.preview}
            </h4>
            <p>
              {entry.state} · {new Date(entry.created_at).toLocaleString()}
            </p>
            <button
              disabled={busy}
              onClick={() =>
                void send({
                  operation: 'read',
                  workspace_id: workspaceId,
                  id: entry.id,
                })
              }
            >
              Show in history
            </button>
            {entry.objective && (
              <button
                disabled={busy}
                onClick={() =>
                  void send({
                    operation: 'objective_read',
                    workspace_id: workspaceId,
                    root_id: entry.id,
                  })
                }
              >
                Resume objective
              </button>
            )}
            {!compare && (
              <form
                key={entry.revision}
                onSubmit={(event) => {
                  event.preventDefault();
                  const fields = new FormData(event.currentTarget);
                  void send({
                    operation: 'organize',
                    workspace_id: workspaceId,
                    id: entry.id,
                    revision: entry.revision,
                    ...(fields.has('all')
                      ? { conversation_stamp: entry.conversation_stamp }
                      : {}),
                    title: String(fields.get('title') ?? ''),
                    pinned: fields.has('pin'),
                    archived: fields.has('archive'),
                  });
                }}
              >
                <label>
                  Title
                  <input
                    name="title"
                    maxLength={100}
                    defaultValue={entry.title ?? ''}
                  />
                </label>
                <label>
                  <input
                    name="pin"
                    type="checkbox"
                    defaultChecked={entry.pinned}
                  />
                  Pinned
                </label>
                <label>
                  <input
                    name="archive"
                    type="checkbox"
                    defaultChecked={entry.archived}
                  />
                  Archived
                </label>
                {entry.turn_count > 1 && (
                  <label>
                    <input name="all" type="checkbox" />
                    Apply title, pin and archive to all {entry.turn_count}{' '}
                    retained turns, including hidden results
                  </label>
                )}
                <button disabled={busy}>Save organization</button>
                {!entry.objective &&
                  entry.turn_count > 1 &&
                  entry.turn_count <= 100 && (
                    <button
                      type="button"
                      disabled={busy}
                      onClick={() => {
                        if (
                          window.confirm(
                            'Permanently delete all ' +
                              entry.turn_count +
                              ' retained conversation turns, including archived results? Usage and audit records remain. Active, unsettled or linked objectives cannot be removed together.',
                          )
                        )
                          void send({
                            operation: 'forget_thread',
                            id: entry.id,
                            workspace_id: workspaceId,
                            conversation_stamp: entry.conversation_stamp,
                            turn_count: entry.turn_count,
                            consent: true,
                          });
                      }}
                    >
                      Delete conversation
                    </button>
                  )}
              </form>
            )}
          </article>
        ))}
      </details>
      {thread && (
        <nav aria-label="Saved conversation">
          <button
            disabled={busy}
            onClick={() => {
              setThread(null);
              setFocused(null);
            }}
          >
            Recent history
          </button>
          <button
            disabled={busy || thread.offset === 0}
            onClick={() => setThread({ ...thread, offset: thread.offset - 10 })}
          >
            Newer turns
          </button>
          <button
            disabled={busy || thread.offset >= 90 || runs.length < 10}
            onClick={() => setThread({ ...thread, offset: thread.offset + 10 })}
          >
            Older turns
          </button>
        </nav>
      )}
      {!thread && focused && (
        <button disabled={busy} onClick={() => setFocused(null)}>
          Return to recent history
        </button>
      )}
      <label>
        Filter recent runs
        <input
          type="search"
          value={query}
          onChange={(event) => setQuery(event.target.value)}
        />
      </label>
      <h3>
        {compare
          ? 'Choose two to four released answers'
          : thread
            ? 'Conversation · newest first'
            : 'Recent runs'}
      </h3>
      <label>
        Rank eligible alternatives by
        <select
          value={priority}
          disabled={busy}
          onChange={(event) => {
            setPriority(routePriority.parse(event.target.value));
            setChoices(null);
          }}
        >
          <option value="bound">Lowest input token bound</option>
          <option value="first">Fastest first text</option>
          <option value="elapsed">Shortest stream</option>
          <option value="tokens">Fewest settled tokens</option>
          <option value="completion">Lowest output truncation rate</option>
        </select>
      </label>
      {!runs.length && <p>No accessible saved runs.</p>}
      {runs
        .filter(
          (row) =>
            (!compare || row.answer_state === 'available') &&
            [row.prompt, row.answer, row.model_id].some((value) =>
              value?.toLowerCase().includes(query.toLowerCase()),
            ),
        )
        .map((row) => (
          <div key={row.id}>
            {(row.answer_state === 'available' ||
              (row.state === 'failed' &&
                row.error_code === 'GEMINI_EVIDENCE_UNAVAILABLE')) && (
              <button
                type="button"
                disabled={busy}
                onClick={() =>
                  void send({
                    operation: 'routes',
                    priority,
                    workspace_id: workspaceId,
                    source_id: row.id,
                  })
                }
              >
                {row.state === 'failed'
                  ? 'Find authorized alternatives'
                  : 'Compare with another Gemini model'}
              </button>
            )}
            {choices?.source_id === row.id &&
              choices.workspace_id === workspaceId && (
                <section aria-label="Eligible alternatives">
                  {!choices.options.length ? (
                    <p>
                      No other models currently meet the connection, evidence
                      and token limits.
                    </p>
                  ) : (
                    <>
                      <pre style={{ whiteSpace: 'pre-wrap' }}>
                        {choices.prompt}
                      </pre>
                      <p>
                        Each selection sends this exact prompt again with its
                        own quota reservation and receipt. Performance rankings
                        require three comparable releases. Figures cover up to
                        24 responses per model in the last day at the same
                        output limit with half to twice the prompt bytes.
                        Remaining requests are shared across the account and can
                        change.
                      </p>
                      {choices.options.map((option) => (
                        <div key={option.model_id}>
                          <p>
                            {option.remaining_requests} account requests left ·{' '}
                            {option.samples
                              ? option.samples +
                                ' samples · median first text ' +
                                option.median_first_ms +
                                ' ms · median stream ' +
                                option.median_ms +
                                ' ms · median settled tokens ' +
                                option.median_tokens +
                                ' · reached the output limit ' +
                                option.length_stops +
                                ' times'
                              : 'No released timing samples'}
                          </p>
                          <button
                            type="button"
                            disabled={busy}
                            onClick={() => {
                              if (
                                confirm(
                                  'Send the displayed prompt to ' +
                                    option.model_id +
                                    ' for up to ' +
                                    choices.max_output +
                                    ' output tokens?',
                                )
                              )
                                void send({
                                  operation: 'reroute',
                                  id: crypto.randomUUID(),
                                  workspace_id: workspaceId,
                                  source_id: row.id,
                                  model_id: option.model_id,
                                  digest: option.digest,
                                  consent: true,
                                });
                            }}
                          >
                            Authorize {option.model_id} · ≤ {option.input_bound}{' '}
                            input tokens
                          </button>
                        </div>
                      ))}
                    </>
                  )}
                </section>
              )}
            {compare ? (
              <label>
                <input
                  type="checkbox"
                  checked={selected.includes(row.id)}
                  disabled={
                    busy || (!selected.includes(row.id) && selected.length >= 4)
                  }
                  onChange={(event) => {
                    const checked = event.target.checked;
                    setComparison([]);
                    setSelected((previous) =>
                      checked
                        ? [...previous, row.id]
                        : previous.filter((id) => id !== row.id),
                    );
                  }}
                />
                {row.prompt.slice(0, 160)} · {row.model_id}
              </label>
            ) : (
              <>
                <Answer row={row} />
                {!thread && (
                  <button
                    disabled={busy}
                    onClick={() => {
                      setThread({ id: row.id, offset: 0 });
                      setQuery('');
                    }}
                  >
                    Show conversation
                  </button>
                )}
                {localEvidence && row.answer_state === 'available' && (
                  <LocalSynthesis
                    workspaceId={workspaceId}
                    sources={[row.id]}
                  />
                )}
                {row.prompt.includes('"schema":"thinkframe.objective.v1"') &&
                  row.prompt.includes('"root":"' + row.id + '"') && (
                    <button
                      type="button"
                      disabled={busy}
                      onClick={() =>
                        void send({
                          operation: 'objective_read',
                          workspace_id: workspaceId,
                          root_id: row.id,
                        })
                      }
                    >
                      Open objective
                    </button>
                  )}
                <button
                  type="button"
                  disabled={
                    busy ||
                    !['succeeded', 'failed', 'cancelled'].includes(row.state) ||
                    row.answer_state === 'accounting_pending'
                  }
                  onClick={() => {
                    setEditing(row.id);
                    setPrompt(
                      row.id === objective?.root_id
                        ? objective.task
                        : row.prompt,
                    );
                    setMaximum(row.max_output);
                    setSource(null);
                    setConsent(false);
                  }}
                >
                  Edit as new message
                </button>
                {row.answer_state === 'available' && (
                  <button
                    type="button"
                    disabled={busy}
                    onClick={() => {
                      setEditing(null);
                      setSource(row.id);
                      setConsent(false);
                    }}
                  >
                    Continue from this answer
                  </button>
                )}
                {(row.state === 'queued' || row.state === 'running') && (
                  <button
                    type="button"
                    disabled={busy}
                    onClick={() => {
                      if (window.confirm('Cancel this run?'))
                        void send({
                          operation: 'cancel',
                          workspace_id: workspaceId,
                          id: row.id,
                        });
                    }}
                  >
                    Cancel
                  </button>
                )}
                {['succeeded', 'failed', 'cancelled'].includes(row.state) &&
                  row.answer_state !== 'accounting_pending' && (
                    <button
                      type="button"
                      disabled={busy}
                      onClick={() => {
                        void send({
                          operation: 'turn_preview',
                          action: 'regenerate',
                          workspace_id: workspaceId,
                          source_id: row.id,
                          id: crypto.randomUUID(),
                        });
                      }}
                    >
                      Regenerate
                    </button>
                  )}
                {row.state !== 'queued' && row.state !== 'running' && (
                  <button
                    type="button"
                    disabled={busy}
                    onClick={() => {
                      if (
                        window.confirm(
                          'Remove this saved prompt and answer? Accounting evidence is retained.',
                        )
                      )
                        void send({
                          operation: 'forget',
                          workspace_id: workspaceId,
                          id: row.id,
                        });
                    }}
                  >
                    Forget run
                  </button>
                )}
              </>
            )}
          </div>
        ))}
      {compare && (
        <>
          <button
            className="button-primary"
            disabled={busy || selected.length < 2}
            onClick={() =>
              void send({
                operation: 'compare',
                workspace_id: workspaceId,
                ids: selected,
              })
            }
          >
            Compare saved answers
          </button>
          {comparison.some(
            (row) =>
              row.prompt !== comparison[0].prompt ||
              row.max_output !== comparison[0].max_output,
          ) && (
            <p role="status">
              Prompts or output limits differ. Account for this when comparing
              usage and timing.
            </p>
          )}
          {localEvidence && comparison.length > 3 && (
            <p>Select up to three answers for local synthesis.</p>
          )}
          {localEvidence && comparison.length > 1 && comparison.length <= 3 && (
            <LocalSynthesis
              key={comparison.map((row) => row.id).join()}
              workspaceId={workspaceId}
              sources={comparison.map((row) => row.id)}
            />
          )}
          {comparison.length > 1 && (
            <ComparisonRatings
              key={comparison.map((row) => row.id).join()}
              answers={comparison}
            />
          )}
          <div className="feedback" aria-label="Comparison results">
            {comparison.map((row) => (
              <Answer key={row.id} row={row} />
            ))}
          </div>
        </>
      )}
    </section>
  );
}

function SiblingApproval({
  batch,
  busy,
  onApprove,
}: {
  batch: NonNullable<ObjectiveView['siblings']>;
  busy: boolean;
  onApprove: () => void;
}) {
  const [approved, setApproved] = useState<string[]>([]);
  return (
    <fieldset disabled={busy}>
      <legend>Optional independently authorized specialist pair</legend>
      <p>
        Both requests are reserved atomically under the current operator policy.
        Each has its own provider receipt. You may instead authorize only the
        single request below.
      </p>
      {batch.children.map((child) => (
        <div key={child.id}>
          <p>
            {child.role} · {child.model_id} · up to {child.max_output} tokens
          </p>
          <pre style={{ whiteSpace: 'pre-wrap', overflowWrap: 'anywhere' }}>
            {child.prompt}
          </pre>
          <label>
            <input
              type="checkbox"
              checked={approved.includes(child.id)}
              onChange={(event) => {
                const checked = event.target.checked;
                setApproved((old) =>
                  checked
                    ? [...old, child.id]
                    : old.filter((id) => id !== child.id),
                );
              }}
            />{' '}
            Authorize this exact specialist request
          </label>
        </div>
      ))}
      <button
        type="button"
        disabled={
          busy || !batch.children.every((child) => approved.includes(child.id))
        }
        onClick={() => {
          setApproved([]);
          onApprove();
        }}
      >
        Authorize both requests
      </button>
    </fieldset>
  );
}

function RetainedSynthesis({
  workspaceId,
  recovery,
  disabled,
}: {
  workspaceId: string;
  recovery: ObjectiveRecoveryView;
  disabled: boolean;
}) {
  const [selected, setSelected] = useState<string[]>([]);
  const eligible = recovery.entries.filter(
    (row) => row.answer_state === 'available' && row.receipt_id !== null,
  );
  return (
    <fieldset disabled={disabled}>
      <legend>Start a new local objective from retained evidence</legend>
      <p>
        Choose up to three independently verified retained answers. Supply a new
        objective; the expired root will not be reconstructed or replayed.
      </p>
      {eligible.map((row) => (
        <label key={row.id}>
          <input
            type="checkbox"
            checked={selected.includes(row.id)}
            disabled={selected.length >= 3 && !selected.includes(row.id)}
            onChange={(event) =>
              setSelected((ids) =>
                event.target.checked
                  ? [...ids, row.id]
                  : ids.filter((id) => id !== row.id),
              )
            }
          />
          {row.node} · {row.id}
        </label>
      ))}
      {selected.length > 0 && (
        <LocalSynthesis
          key={selected.join()}
          workspaceId={workspaceId}
          sources={selected}
          recoveryRoot={recovery.root_id}
        />
      )}
    </fieldset>
  );
}

function LocalSynthesis({
  workspaceId,
  sources,
  recoveryRoot,
}: {
  workspaceId: string;
  sources: string[];
  recoveryRoot?: string;
}) {
  const [task, setTask] = useState(
    sources.length > 1
      ? 'Compare the answers and explain material differences.'
      : 'Review the answer for unsupported claims.',
  );
  const [notice, setNotice] = useState('');
  const [busy, setBusy] = useState(false);
  const [preview, setPreview] = useState<ReturnType<
    typeof evidencePreview.parse
  > | null>(null);
  const [saved, setSaved] = useState(false);
  async function transfer() {
    if (busy || !task.trim() || saved) return;
    const id = preview?.id ?? crypto.randomUUID();
    setBusy(true);
    setNotice('');
    try {
      const response = await fetch('/api/ai/local', {
        method: 'POST',
        cache: 'no-store',
        signal: AbortSignal.timeout(16000),
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          id,
          workspace_id: workspaceId,
          sources,
          objective: task,
          ...(recoveryRoot ? { recovery_root: recoveryRoot } : {}),
          ...(preview
            ? {
                operation: 'released_evidence',
                digest: preview.digest,
                consent: true,
              }
            : { operation: 'evidence_preview', consent: false }),
        }),
      });
      if (!response.ok) throw Error();
      const data = (await response.json()).data;
      if (!preview) {
        setPreview(evidencePreview.parse(data));
        return;
      }
      const row = localRun.parse(data);
      if (
        row.id !== id ||
        row.prompt !== preview.prompt ||
        row.actor_id !== preview.actor_id
      )
        throw Error();
      setSaved(true);
      setNotice('Local objective saved · ' + row.id);
    } catch {
      setNotice(
        preview
          ? 'Transfer unconfirmed. Check local history. An unchanged retry uses the same ID.'
          : 'Preview unavailable. Check source retention and release.',
      );
    } finally {
      setBusy(false);
    }
  }
  return (
    <details>
      <summary>Continue on the local model</summary>
      <p>
        Preview the copy before saving a local team run. Removing the original
        does not erase the copy. No data is sent to Gemini.
      </p>
      {sources.length > 1 && !recoveryRoot && (
        <button
          type="button"
          disabled={busy}
          onClick={() => {
            setTask(
              'Advisory review only. For each excerpt, cite its ID and assess accuracy, completeness, clarity, relevance and instruction following. Explain evidence and limitations. Mark unknowns, especially when the original question or necessary facts are missing. Do not infer a winner from incomplete evidence.',
            );
            setPreview(null);
            setSaved(false);
            setNotice('');
          }}
        >
          Use advisory review criteria
        </button>
      )}
      <label>
        Objective (400 UTF-8 bytes)
        <textarea
          maxLength={400}
          value={task}
          disabled={busy}
          onChange={(event) => {
            setPreview(null);
            setSaved(false);
            setTask(event.target.value);
            setNotice('');
          }}
        />
      </label>
      {preview && (
        <pre style={{ whiteSpace: 'pre-wrap', overflowWrap: 'anywhere' }}>
          {preview.prompt}
        </pre>
      )}
      <button
        type="button"
        onClick={() => void transfer()}
        disabled={
          busy ||
          saved ||
          !task.trim() ||
          new TextEncoder().encode(task).length > 400
        }
      >
        {preview
          ? 'Authorize this copy and queue local analysis'
          : 'Preview exact excerpts'}
      </button>
      <p role="status">{notice}</p>
      <Link href="/app/local-ai">Local activity and cancellation</Link>
    </details>
  );
}

function RecoveryRun({ objective }: { objective: ObjectiveView }) {
  const [row, setRow] = useState<ReturnType<typeof localRun.parse> | null>(
    null,
  );
  const [message, setMessage] = useState('');
  const [refresh, setRefresh] = useState(0);
  useEffect(() => {
    const abort = new AbortController();
    const id = objective.local_job;
    if (!id) return;
    async function read() {
      setMessage('');
      const response = await fetch('/api/ai/local', {
        method: 'POST',
        cache: 'no-store',
        redirect: 'error',
        headers: { 'Content-Type': 'application/json' },
        signal: abort.signal,
        body: JSON.stringify({
          operation: 'read',
          workspace_id: objective.workspace_id,
          id,
        }),
      });
      if (!response.ok) throw Error();
      function parse(raw: unknown) {
        const value = localRun.parse(raw);
        if (
          value.id !== id ||
          value.workspace_id !== objective.workspace_id ||
          value.actor_id !== objective.actor_id ||
          value.prompt !== objective.task ||
          value.parent_id !== null ||
          value.mode !== 'chat'
        )
          throw Error();
        return value;
      }
      const value = parse((await response.json()).data);
      if (abort.signal.aborted) return;
      setRow(value);
      if (['running', 'queued'].includes(value.state))
        await watchRun(
          '/api/ai/local',
          objective.workspace_id,
          value,
          parse,
          setRow,
          abort.signal,
        );
    }
    void read().catch(() => {
      if (!abort.signal.aborted) {
        setRow(null);
        setMessage(
          'Local result unavailable. Reopen local history to reconnect.',
        );
      }
    });
    return () => abort.abort();
  }, [objective, refresh]);
  return (
    <section aria-label="Local recovery">
      <p role="status">{message || row?.state || 'Opening local run…'}</p>
      {row?.result && (
        <pre style={{ whiteSpace: 'pre-wrap' }}>{row.result.text}</pre>
      )}
      <button type="button" onClick={() => setRefresh((value) => value + 1)}>
        Refresh local run
      </button>
    </section>
  );
}

function ComparisonRatings({ answers }: { answers: GeminiRun[] }) {
  const criteria = [
    'Accuracy',
    'Completeness',
    'Clarity',
    'Relevance',
    'Instruction following',
  ];
  const [scores, setScores] = useState<Record<string, number>>({});
  const [preferred, setPreferred] = useState('');
  return (
    <details>
      <summary>Rate these answers</summary>
      <p>
        Your ratings stay in this view. Use 1 for poor and 5 for excellent.
        Verify claims before rating accuracy.
      </p>
      {answers.map((row, index) => {
        const points = criteria
          .map((name) => scores[row.id + name] ?? 0)
          .filter(Boolean);
        return (
          <fieldset key={row.id}>
            <legend>
              Answer {index + 1} · {row.model_id}
            </legend>
            <label>
              <input
                type="checkbox"
                checked={preferred === row.id}
                onChange={() =>
                  setPreferred(preferred === row.id ? '' : row.id)
                }
              />
              My preferred answer
            </label>
            {criteria.map((name) => {
              const key = row.id + name;
              return (
                <label key={key}>
                  {name}
                  <select
                    value={scores[key] ?? 0}
                    onChange={(event) => {
                      const value = Number(event.target.value);
                      setScores((previous) => ({ ...previous, [key]: value }));
                    }}
                  >
                    <option value={0}>Unrated</option>
                    {[1, 2, 3, 4, 5].map((value) => (
                      <option key={value} value={value}>
                        {value}
                      </option>
                    ))}
                  </select>
                </label>
              );
            })}
            <output>
              {points.length === criteria.length
                ? 'Total: ' + points.reduce((a, b) => a + b, 0) + ' / 25'
                : points.length + ' of 5 rated'}
            </output>
          </fieldset>
        );
      })}
      <button
        type="button"
        onClick={() => {
          setScores({});
          setPreferred('');
        }}
      >
        Reset ratings
      </button>
    </details>
  );
}
