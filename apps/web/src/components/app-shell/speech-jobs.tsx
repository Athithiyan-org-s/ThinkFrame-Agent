'use client';

import { useCallback, useEffect, useRef, useState } from 'react';
import { speechHistory } from '@/lib/workflows';

type Jobs = ReturnType<typeof speechHistory.parse>;
type Source = { path: string; title: string };

export default function SpeechJobs({
  items,
  workspaceId,
}: {
  items: Source[];
  workspaceId: string;
}) {
  const [rows, setRows] = useState<Jobs>([]);
  const [path, setPath] = useState('');
  const [status, setStatus] = useState('');
  const [busy, setBusy] = useState(false);
  const pending = useRef(false);
  const send = useCallback(
    async (
      action: 'list' | 'submit' | 'cancel' | 'erase',
      id?: string,
      file?: string,
    ) => {
      if (pending.current) return;
      const consent = action === 'submit' || action === 'erase';
      if (
        consent &&
        !confirm(
          action === 'submit'
            ? 'Allow the configured local speech worker to decode this private audio or video and save the transcript for up to 24 hours?'
            : 'Permanently erase this transcript? The source file remains.',
        )
      )
        return;
      pending.current = true;
      setBusy(true);
      setStatus('');
      try {
        const response = await fetch('/api/ai/workflows', {
          method: 'POST',
          cache: 'no-store',
          redirect: 'error',
          headers: { 'Content-Type': 'application/json' },
          signal: AbortSignal.timeout(17000),
          body: JSON.stringify({
            operation: 'speech',
            workspace_id: workspaceId,
            action,
            id,
            path: file,
            ...(consent ? { consent: true } : {}),
          }),
        });
        if (!response.ok) throw Error();
        const values = speechHistory.parse((await response.json()).data);
        setRows(values);
        setStatus(values.length + ' private speech jobs.');
      } catch {
        setRows([]);
        setStatus(
          'Speech unavailable or action unconfirmed. Refresh jobs before resubmitting.',
        );
      } finally {
        pending.current = false;
        setBusy(false);
      }
    },
    [workspaceId],
  );
  const active = rows.some(
    (row) => row.state === 'queued' || row.state === 'running',
  );
  useEffect(() => {
    if (!active || busy) return;
    const timer = setTimeout(() => void send('list'), 5000);
    return () => clearTimeout(timer);
  }, [active, busy, send]);
  const sources = items.filter((item) =>
    /\.(wav|aiff|mp3|flac|ogg|m4a|mp4|mov|webm|mkv)$/.test(item.path),
  );
  return (
    <fieldset disabled={busy}>
      <legend>Local speech recognition</legend>
      <p>
        Refresh private files to select supported WAV, AIFF, MP3, FLAC, OGG, M4A
        or video. The offline worker decodes up to 20 seconds of mono 16 kHz
        audio from a source up to 4 MiB. Review exported text for recognition
        errors.
      </p>
      <label>
        Recording
        <select value={path} onChange={(event) => setPath(event.target.value)}>
          <option value="">Select private audio or video</option>
          {sources.map((item) => (
            <option key={item.path} value={item.path}>
              {item.title}
            </option>
          ))}
        </select>
      </label>
      <button
        type="button"
        disabled={active || !sources.some((item) => item.path === path)}
        onClick={() => void send('submit', crypto.randomUUID(), path)}
      >
        Transcribe locally
      </button>
      <button type="button" onClick={() => void send('list')}>
        Refresh speech jobs
      </button>
      <p role="status">{status}</p>
      {rows.map((job) => (
        <article key={job.id}>
          <p>
            {sources.find((item) => item.path === job.path)?.title ??
              job.path.split('/').at(-1)}{' '}
            · {job.state}
          </p>
          <small>
            Expires {new Date(job.expires_at).toLocaleString()} · Model{' '}
            {job.model.slice(0, 12)}
          </small>
          {job.text && (
            <>
              <pre style={{ whiteSpace: 'pre-wrap' }}>{job.text}</pre>
              <button
                type="button"
                onClick={() => {
                  const url = URL.createObjectURL(
                    new Blob([job.text ?? ''], { type: 'text/plain' }),
                  );
                  const a = document.createElement('a');
                  a.href = url;
                  a.download = 'transcript.txt';
                  a.click();
                  setTimeout(() => URL.revokeObjectURL(url), 30000);
                }}
              >
                Download transcript
              </button>
            </>
          )}
          {job.state === 'succeeded' && !job.text && (
            <p>Source unavailable. Transcript hidden.</p>
          )}
          {job.state === 'queued' || job.state === 'running' ? (
            <button type="button" onClick={() => void send('cancel', job.id)}>
              Cancel transcription
            </button>
          ) : (
            <button type="button" onClick={() => void send('erase', job.id)}>
              Erase transcript
            </button>
          )}
        </article>
      ))}
    </fieldset>
  );
}
