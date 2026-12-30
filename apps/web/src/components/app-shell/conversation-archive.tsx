'use client';

import { useEffect, useRef, useState } from 'react';
import { z } from 'zod';
import {
  geminiHistory,
  historyIndex,
  type HistoryEntry,
  type GeminiCommand,
} from '@/lib/gemini-chat';

import { openConversation, sealConversation } from '@ai-platform/shared/conversation-file';

export const transcript = z
  .object({
    workspace: z.string().uuid(),
    actor: z.string().uuid(),
    title: z.string().max(100).nullable(),
    turns: z
      .array(
        z
          .object({
            id: z.string().uuid(),
            model: z.string().max(200),
            prompt: z.string().max(4000),
            answer: z.string().max(12000).nullable(),
          })
          .strict(),
      )
      .min(1)
      .max(100),
  })
  .strict();
type Transcript = z.infer<typeof transcript>;

// The archive contains text only. It cannot supply receipts, model consent,
// job status, credentials or authority for a conversation continuation.
export function encrypt(data: Transcript, secret: string) {
  return sealConversation(data,secret);
}

export async function decrypt(file: File, secret: string) {
  return transcript.parse(await openConversation(file,secret));
}

export default function ConversationArchive({
  workspace,
  entries,
  command,
  append,
  disabled,
}: {
  workspace: string;
  entries: HistoryEntry[];
  disabled: boolean;
  command: (input: GeminiCommand, signal?: AbortSignal) => Promise<unknown>;
  append: (text: string) => boolean;
}) {
  const [selected, setSelected] = useState('');
  const [secret, setSecret] = useState('');
  const [repeat, setRepeat] = useState('');
  const [file, setFile] = useState<File | null>(null);
  const [data, setData] = useState<Transcript | null>(null);
  const [excerpt, setExcerpt] = useState('');
  const [message, setMessage] = useState('');
  const [busy, setBusy] = useState(false);
  const active = useRef<AbortController | null>(null);
  useEffect(() => () => active.current?.abort(), []);
  const entry = entries.find((item) => item.id === selected);
  const strong = secret.trim().length >= 16;
  async function run(action: 'export' | 'open' | 'copy') {
    if (active.current || disabled) return;
    const job = new AbortController();
    active.current = job;
    setBusy(true);
    setMessage('');
    const timer = setTimeout(() => job.abort(), 45000);
    try {
      const identity = await fetch('/api/auth/session', { cache: 'no-store', signal: job.signal });
      if (!identity.ok) throw Error();
      const user = await identity.json();
      if (typeof user?.id !== 'string') throw Error();
      job.signal.throwIfAborted();
      if (action === 'copy') {
        if (
          !data ||
          data.actor !== user.id ||
          data.workspace !== workspace ||
          !append(excerpt)
        )
          throw Error();
        setExcerpt('');
        setMessage(
          'Appended as untrusted text. Review the new prompt before sending.',
        );
      } else if (action === 'open') {
        if (!file || !strong) throw Error();
        setData(null);
        setExcerpt('');
        const decoded = await decrypt(file, secret);
        if (decoded.actor !== user.id || decoded.workspace !== workspace)
          throw Error();
        job.signal.throwIfAborted();
        setData(decoded);
      } else {
        if (
          !entry ||
          entry.actor_id !== user.id ||
          entry.workspace_id !== workspace ||
          !strong ||
          secret !== repeat ||
          entry.turn_count > 100 ||
          !confirm(
            'Download the retained prompts and released answers in this group? This private copy survives deletion and expiry.',
          )
        )
          return;
        const turns: Transcript['turns'] = [];
        for (let offset = 0; offset < entry.turn_count; offset += 10) {
          const page = geminiHistory.parse(
            await command(
              {
                operation: 'thread',
                workspace_id: workspace,
                source_id: entry.id,
                offset,
              },
              job.signal,
            ),
          );
          for (const row of page) {
            if (
              row.workspace_id !== workspace ||
              row.actor_id !== user.id ||
              row.state === 'queued' ||
              row.state === 'running' ||
              row.answer_state === 'accounting_pending'
            )
              throw Error();
            turns.push({
              id: row.id,
              model: row.model_id,
              prompt: row.prompt,
              answer: row.answer,
            });
          }
        }
        if (
          new Set(turns.map((t) => t.id)).size !== entry.turn_count ||
          turns.length !== entry.turn_count ||
          !turns.some((t) => t.id === entry.id)
        )
          throw Error();
        const latest = historyIndex.parse(
          await command(
            {
              operation: 'browse',
              workspace_id: workspace,
              archived: entry.archived,
              query: entry.id,
            },
            job.signal,
          ),
        );
        if (
          !latest.some(
            (r) =>
              r.id === entry.id &&
              r.actor_id === user.id &&
              r.workspace_id === workspace &&
              r.conversation_stamp === entry.conversation_stamp &&
              r.revision === entry.revision,
          )
        )
          throw Error();
        const blob = await encrypt(
          transcript.parse({
            workspace,
            actor: user.id,
            title: entry.title,
            turns: turns.reverse(),
          }),
          secret,
        );
        job.signal.throwIfAborted();
        const link = document.createElement('a');
        link.href = URL.createObjectURL(blob);
        link.download = 'thinkframe-conversation.tfc';
        link.click();
        setTimeout(() => URL.revokeObjectURL(link.href), 30000);
        setMessage(
          'Download requested. Keep the passphrase separate from the file.',
        );
      }
    } catch {
      setMessage(
        action === 'export'
          ? 'Export unavailable. Refresh the index and wait for all turns to settle.'
          : action === 'open'
            ? 'Check your passphrase, file, workspace and signed-in account.'
            : 'Check the current session and message byte limit.',
      );
    } finally {
      clearTimeout(timer);
      active.current = null;
      setBusy(false);
      setSecret('');
      setRepeat('');
    }
  }
  return (
    <details>
      <summary>Encrypted conversation files</summary>
      <p>
        Search above to select a group. Files include up to 100 retained turns.
        Use a unique passphrase of at least 16 characters. ThinkFrame cannot
        recover it. Only this account and workspace can open the file in this
        editor.
      </p>
      <fieldset disabled={disabled || busy}>
        <label>
          Passphrase
          <input
            type="password"
            autoComplete="new-password"
            maxLength={256}
            value={secret}
            onChange={(e) => setSecret(e.target.value)}
          />
        </label>
        <label>
          Retained group
          <select
            value={selected}
            onChange={(e) => setSelected(e.target.value)}
          >
            <option value="">Choose a search result</option>
            {entries.map((item) => (
              <option key={item.id} value={item.id}>
                {item.title ?? item.preview} · {item.turn_count} turns
              </option>
            ))}
          </select>
        </label>
        <label>
          Repeat passphrase for export
          <input
            type="password"
            autoComplete="new-password"
            maxLength={256}
            value={repeat}
            onChange={(e) => setRepeat(e.target.value)}
          />
        </label>
        <button
          type="button"
          disabled={!strong || secret !== repeat || !entry}
          onClick={() => void run('export')}
        >
          Download encrypted file
        </button>
        <label>
          Open on device
          <input
            type="file"
            accept=".tfc"
            onChange={(e) => {
              setFile(e.target.files?.[0] ?? null);
              setData(null);
              setExcerpt('');
            }}
          />
        </label>
        <button
          type="button"
          disabled={!strong || !file}
          onClick={() => void run('open')}
        >
          Decrypt on device
        </button>
        {data && (
          <>
            <h4>{data.title ?? 'Imported conversation'}</h4>
            <p>
              Imported text has no verified status. Pick an excerpt to use as
              reference material.
            </p>
            {data.turns.map((turn, i) => (
              <details key={i}>
                <summary>
                  {i + 1} · {turn.model}
                </summary>
                <pre style={{ whiteSpace: 'pre-wrap' }}>{turn.prompt}</pre>
                <button type="button" onClick={() => setExcerpt(turn.prompt)}>
                  Select prompt
                </button>
                {turn.answer && (
                  <>
                    <pre style={{ whiteSpace: 'pre-wrap' }}>{turn.answer}</pre>
                    <button
                      type="button"
                      onClick={() => setExcerpt(turn.answer ?? '')}
                    >
                      Select answer
                    </button>
                  </>
                )}
              </details>
            ))}
            <label>
              Excerpt
              <textarea
                rows={6}
                value={excerpt}
                onChange={(e) => setExcerpt(e.target.value)}
              />
            </label>
            <button
              type="button"
              disabled={!excerpt.trim()}
              onClick={() => void run('copy')}
            >
              Append to message
            </button>
            <button
              type="button"
              onClick={() => {
                setData(null);
                setExcerpt('');
              }}
            >
              Close decrypted text
            </button>
          </>
        )}
      </fieldset>
      {busy && (
        <button type="button" onClick={() => active.current?.abort()}>
          Cancel
        </button>
      )}
      <p role="status">{message}</p>
    </details>
  );
}
