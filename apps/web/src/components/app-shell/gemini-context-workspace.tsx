'use client';

import { useRef, useState } from 'react';
import Link from 'next/link';
import {
  geminiContextPreview,
  geminiRun,
  type GeminiContextPreview,
  type GeminiCommand,
} from '@/lib/gemini-chat';

type PreviewCommand = Extract<GeminiCommand, { operation: 'context_preview' }>;

async function command(input: GeminiCommand) {
  const response = await fetch('/api/ai/gemini-chat', {
    method: 'POST',
    credentials: 'same-origin',
    cache: 'no-store',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify(input),
  });
  if (!response.ok) throw new Error('Context operation not confirmed');
  return (await response.json()).data as unknown;
}

export default function GeminiContextWorkspace({
  workspaceId,
}: {
  workspaceId: string;
}) {
  const [mode, setMode] = useState<PreviewCommand['mode']>('objective');
  const [prompt, setPrompt] = useState('');
  const [collection, setCollection] = useState('');
  const [method, setMethod] = useState<'text' | 'vector' | 'hybrid'>('text');
  const [query, setQuery] = useState('');
  const [memories, setMemories] = useState(false);
  const [maximum, setMaximum] = useState(256);
  const [preview, setPreview] = useState<GeminiContextPreview | null>(null);
  const [selection, setSelection] = useState<PreviewCommand | null>(null);
  const [consent, setConsent] = useState(false);
  const [queued, setQueued] = useState<string | null>(null);
  const [uncertain, setUncertain] = useState(false);
  const [busy, setBusy] = useState(false);
  const [notice, setNotice] = useState('');
  const running = useRef(false);

  async function prepare() {
    if (
      running.current ||
      !prompt.trim() ||
      (!query.trim() && !memories) ||
      new TextEncoder().encode(prompt).length >
        (mode !== 'chat' ? 400 : 2000) ||
      !Number.isInteger(maximum) ||
      maximum < 1 ||
      maximum > 512
    )
      return;
    running.current = true;
    setBusy(true);
    setNotice('');
    setConsent(false);
    setQueued(null);
    const input: PreviewCommand = {
      operation: 'context_preview',
      workspace_id: workspaceId,
      id: crypto.randomUUID(),
      mode,
      prompt,
      max_output: maximum,
      ...(query.trim() && collection.trim()
        ? { collection: collection.trim() }
        : {}),
      method: query.trim() ? method : 'text',
      document_query: query.trim() || null,
      use_memories: memories,
    };
    try {
      const value = geminiContextPreview.parse(await command(input));
      if (
        value.workspace_id !== workspaceId.toLowerCase() ||
        value.id !== input.id ||
        value.mode !== mode
      )
        throw new Error('Invalid preview binding');
      setSelection(input);
      setPreview(value);
    } catch {
      setNotice(
        'No preview was confirmed. Check private knowledge and the configured workspace.',
      );
    } finally {
      running.current = false;
      setBusy(false);
    }
  }

  async function submit() {
    if (
      running.current ||
      uncertain ||
      !selection ||
      !preview ||
      !consent ||
      queued
    )
      return;
    running.current = true;
    setBusy(true);
    setNotice('');
    try {
      const value = geminiRun.parse(
        await command({
          ...selection,
          operation: 'context_submit',
          digest: preview.digest,
          consent: true,
        }),
      );
      if (
        value.id !== preview.id ||
        value.workspace_id !== preview.workspace_id ||
        value.model_id !== preview.model_id ||
        value.prompt !== preview.prompt ||
        value.max_output !== preview.max_output
      )
        throw new Error('Invalid queued prompt');
      setQueued(value.id);
    } catch {
      setUncertain(true);
      setNotice(
        'Submission was not confirmed. Check the saved history for the request ID before making another request. Nothing is retried automatically.',
      );
    } finally {
      running.current = false;
      setBusy(false);
      setConsent(false);
    }
  }

  return (
    <section aria-label="Gemini private context">
      <h2>Preview private context</h2>
      <p>
        Only your private document excerpts and private memories are eligible.
        Shared workspace content is excluded. Preview makes no Gemini request.
        Confirming saves a copy of the shown prompt and authorizes sending it to
        Gemini; deleting original sources does not erase the copy. Private
        sources must still be available when dispatch begins.
      </p>
      {notice && <p role="alert">{notice}</p>}
      {!preview && (
        <form
          onSubmit={(event) => {
            event.preventDefault();
            void prepare();
          }}
        >
          <label>
            Execution
            <select
              disabled={busy}
              value={mode}
              onChange={(event) =>
                setMode(event.target.value as PreviewCommand['mode'])
              }
            >
              <option value="objective">Adaptive objective</option>
              <option value="chat">Chat</option>
              <option value="agent">Agent draft</option>
            </select>
          </label>
          {mode === 'objective' && (
            <p>
              Up to 256 output tokens per request. Simple objectives run
              directly. For a team, open this request in Chat and review each
              additional prompt before sending.
            </p>
          )}
          <label>
            Message or task
            <textarea
              required
              disabled={busy}
              value={prompt}
              maxLength={mode !== 'chat' ? 400 : 2000}
              onChange={(event) => setPrompt(event.target.value)}
            />
          </label>
          <p>Maximum {mode !== 'chat' ? '400' : '2,000'} UTF-8 bytes.</p>
          <label>
            Private document search (optional)
            <input
              disabled={busy}
              value={query}
              maxLength={256}
              onChange={(event) => setQuery(event.target.value)}
            />
          </label>
          {query.trim() && (
            <>
              <label>
                Collection name (optional)
                <input
                  maxLength={80}
                  value={collection}
                  disabled={busy}
                  onChange={(event) => setCollection(event.target.value)}
                />
              </label>
              <label>
                Document retrieval method
                <select
                  disabled={busy}
                  value={method}
                  onChange={(event) =>
                    setMethod(
                      event.target.value as 'text' | 'vector' | 'hybrid',
                    )
                  }
                >
                  <option value="text">Full text</option>
                  <option value="vector">Local vector</option>
                  <option value="hybrid">Full text and local vector</option>
                </select>
              </label>
              <p>
                A collection, vector or hybrid search requires at least one
                matching private excerpt. The filter stays local.
              </p>
            </>
          )}
          <label>
            <input
              type="checkbox"
              checked={memories}
              disabled={busy}
              onChange={(event) => setMemories(event.target.checked)}
            />{' '}
            Include recent private memories
          </label>
          <label>
            Maximum output tokens
            <input
              required
              type="number"
              min={1}
              max={512}
              step={1}
              value={maximum}
              disabled={busy}
              onChange={(event) => setMaximum(Number(event.target.value))}
            />
          </label>
          <button
            className="button-primary"
            disabled={busy || !prompt.trim() || (!query.trim() && !memories)}
          >
            Preview exact prompt
          </button>
        </form>
      )}
      {preview && (
        <section className="feedback">
          <h3>Exact outgoing prompt</h3>
          <p>
            {preview.model_id} · {preview.max_output} maximum output tokens ·{' '}
            {selection?.method ?? 'text'} retrieval · {preview.documents.length}{' '}
            document excerpts · {preview.memory_ids.length} memories
          </p>
          {(preview.documents.length > 0 || preview.memory_ids.length > 0) && (
            <details>
              <summary>Attributed private sources</summary>
              <ul>
                {preview.documents.map((doc) => (
                  <li key={`${doc.document_id}:${doc.revision}:${doc.ordinal}`}>
                    Document {doc.document_id} · rev {doc.revision.slice(0, 12)}
                    … · chunk {doc.ordinal}
                  </li>
                ))}
                {preview.memory_ids.map((memoryId) => (
                  <li key={memoryId}>Memory {memoryId}</li>
                ))}
              </ul>
            </details>
          )}
          <pre style={{ whiteSpace: 'pre-wrap', overflowWrap: 'anywhere' }}>
            {preview.prompt}
          </pre>
          <p>Request ID: {preview.id}</p>
          {queued ? (
            <p role="status">
              Queued. The answer will remain private until independent zero-cost
              verification.
            </p>
          ) : (
            <>
              <label>
                <input
                  type="checkbox"
                  checked={consent}
                  disabled={busy || uncertain}
                  onChange={(event) => setConsent(event.target.checked)}
                />{' '}
                I authorize sending and saving this exact private-context prompt
                with Gemini.
              </label>
              <button
                className="button-primary"
                disabled={busy || uncertain || !consent}
                onClick={() => void submit()}
              >
                Confirm and queue
              </button>
              {!uncertain && (
                <button
                  type="button"
                  className="button-secondary"
                  disabled={busy}
                  onClick={() => {
                    setPreview(null);
                    setSelection(null);
                    setConsent(false);
                  }}
                >
                  Discard preview
                </button>
              )}
            </>
          )}
          <p>
            <Link href={mode === 'agent' ? '/app/gemini-agents' : '/app/chat'}>
              Open saved {mode === 'agent' ? 'agent plans' : 'chat history'}
            </Link>
          </p>
        </section>
      )}
    </section>
  );
}
