'use client';

import { useEffect, useRef, useState } from 'react';
import { neuralView, type NeuralView } from '@/lib/workflows';
import NeuralExecutionStatus from './neural-execution-status';
import CaptionPanel from './caption-panel';
import LongformMediaPanel from './longform-media-panel';
import VideoIntervalPanel from './video-interval-panel';

export default function NeuralPanel({ workspace }: { workspace: string }) {
  const [view, setView] = useState<NeuralView>();
  const [query, setQuery] = useState('');
  const [busy, setBusy] = useState(false);
  const [notice, setNotice] = useState('');
  const [preview, setPreview] = useState<{
    url: string;
    mime: string;
    name: string;
    text?: string;
  }>();
  const [pending, setPending] = useState<string>();
  const activeWorkspace = useRef(workspace); activeWorkspace.current = workspace;
  const active = useRef(false), request = useRef<AbortController | undefined>(undefined);
  useEffect(() => {
    active.current = true; setView(undefined); setPreview(undefined); setPending(undefined); setBusy(false); setNotice('');
    const hidden = () => { if (document.visibilityState !== 'visible') {
      request.current?.abort(); setView(undefined); setPreview(undefined); setBusy(false);
    } };
    document.addEventListener('visibilitychange', hidden);
    return () => { document.removeEventListener('visibilitychange', hidden); active.current = false; request.current?.abort(); request.current = undefined; };
  }, [workspace]);
  useEffect(
    () => () => {
      if (preview) URL.revokeObjectURL(preview.url);
    },
    [preview],
  );
  async function run(action: string, id?: string, settings?: object) {
    if (busy || request.current || !active.current || document.visibilityState !== 'visible') return;
    const reviewedActor = view?.actor_id;
    if (action !== 'list' && !reviewedActor) return;
    const controller = new AbortController(); request.current = controller;
    const current = () => active.current && activeWorkspace.current === workspace &&
      request.current === controller && !controller.signal.aborted && document.visibilityState === 'visible';
    setPreview(undefined);
    setBusy(true);
    setNotice('Contacting private media worker…');
    if (action === 'submit') setPending(id);
    try {
      const response = await fetch('/api/ai/workflows', {
        method: 'POST',
        cache: 'no-store', signal: controller.signal,
        headers: { 'Content-Type': 'application/json', ...(reviewedActor ? { 'X-ThinkFrame-Actor': reviewedActor } : {}) },
        body: JSON.stringify({
          workspace_id: workspace,
          operation: 'neural_media',
          action,
          id,
          consent: ['submit', 'erase'].includes(action),
          ...settings,
        }),
      });
      if (!response.ok) throw Error();
      const data = neuralView.parse((await response.json()).data);
      if (data.workspace_id !== workspace || (reviewedActor && data.actor_id !== reviewedActor)) throw Error();
      if (!current()) return;
      if (action === 'read') {
        const job = data.jobs[0];
        if (!job?.data || !job.receipt || job.id !== id) throw Error();
        const { mime } = job.receipt;
        const bytes = Uint8Array.from(atob(job.data), (c) => c.charCodeAt(0));
        const digest = Array.from(new Uint8Array(await crypto.subtle.digest('SHA-256', bytes)), (value) => value.toString(16).padStart(2, '0')).join('');
        if (bytes.length !== job.receipt.bytes || digest !== job.receipt.sha256) throw Error();
        if (!current()) return;
        const text = ['text/plain', 'application/x-subrip', 'text/vtt'].includes(mime)
          ? new TextDecoder('utf-8', { fatal: true }).decode(bytes) : undefined;
        const url = URL.createObjectURL(new Blob([bytes], { type: mime }));
        setPreview({
          url,
          mime,
          name:
            id +
            '.' +
            (mime === 'text/plain'
              ? 'txt'
              : mime === 'application/x-subrip'
                ? 'srt'
                : mime.split('/')[1]),
          text,
        });
        setNotice('Digest checked against the private receipt.');
      } else {
        if (action === 'submit' || action === 'list') setPending(undefined);
        setView(
          action === 'submit' && view
            ? {
                ...data,
                jobs: [...data.jobs, ...view.jobs.filter((j) => j.id !== id)],
              }
            : data,
        );
        setNotice(
          action === 'submit'
            ? 'Queued. Refresh to see the result.'
            : 'Current private jobs',
        );
      }
    } catch {
      if (current()) setNotice('Action unconfirmed. Refresh before submitting another request.');
    } finally {
      if (request.current === controller) request.current = undefined;
      if (active.current && activeWorkspace.current === workspace) setBusy(false);
    }
  }
  return (
    <section>
      <h3>Private generation and processing</h3>
      <p>
        Offline generation is capability-gated. Video understanding combines
        sampled frames, a local audio transcript and optional SRT/VTT captions
        in one source-bound result when the registered CPU speech model is
        available. Timed SRT/VTT captions require an approved CPU speech
        deployment reporting CTC word offsets. Timings are relative to the
        decoded audio and are not verified subtitles. Private results expire
        within 24 hours.
      </p>
      <button type="button" disabled={busy} onClick={() => void run('list')}>
        Refresh models and jobs
      </button>
      <form
        onSubmit={(e) => {
          e.preventDefault();
          void run('list', undefined, { query: query.trim() });
        }}
      >
        <label>
          Search retained prompts, filenames and visual answers
          <input
            type="search"
            value={query}
            required
            maxLength={100}
            onChange={(e) => setQuery(e.target.value)}
          />
        </label>
        <button disabled={busy || !query.trim()}>Find private results</button>
      </form>
      <p role="status">
        {notice} {pending}
      </p>
      {view && !view.jobs.length && <p>No matching retained jobs.</p>}
      {view && view.erased_history == null && <p>Erased execution history unavailable.</p>}
      {view?.erased_history?.length ? <section><h4>Recent erased execution history</h4>
        {view.erased_history.map(h => <p key={h.job_id}>{h.job_id} · History erased ·
          {h.confirmed_attempts} of {h.attempts} releases confirmed · {h.primary_holds} primary and {h.delegated_holds} delegated holds retained.</p>)}
        <p>Only execution metadata remains; no replacement or artifact action is available.</p></section> : null}
      {view?.deployments.map((route) => (
        <details key={route.family + route.digest}>
          <summary>
            {route.family} · {route.model} · {route.revision}
          </summary>
          <p style={{ overflowWrap: 'anywhere' }}>
            {route.device} · {route.memory_mib} MiB · {route.digest}
          </p>
          <form
            onSubmit={(e) => {
              e.preventDefault();
              const fields = new FormData(e.currentTarget);
              const replaces = fields.get('replaces') || undefined;
              if (replaces && !window.confirm('Authorize a new job using the exact previously reviewed inputs and deployment?')) return;
              void run('submit', crypto.randomUUID(), {
                route, replaces,
                source: fields.get('source') || undefined,
                caption_source: fields.get('caption_source') || undefined,
                prompt: fields.get('prompt'),
                seed: Number(fields.get('seed')),
              });
            }}
          >
            {view.inputs[route.family] && (
              <>
                <p>
                  Choose a private upload up to 4 MiB. Video understanding
                  samples frames and transcribes supported audio locally.
                </p>
                <label>
                  Private source
                  <select required name="source">
                    <option value="">Choose a file</option>
                    {view.sources
                      .filter((s) =>
                        view.inputs[route.family]?.includes(s.mime),
                      )
                      .map((source) => (
                        <option key={source.token} value={source.token}>
                          {source.title} · {source.mime} · {source.object}
                        </option>
                      ))}
                  </select>
                </label>
                {route.family === 'video-understanding' && (
                  <label>
                    Optional subtitle or caption file
                    <select name="caption_source">
                      <option value="">No sidecar captions</option>
                      {view.sources
                        .filter((s) =>
                          ['text/vtt', 'application/x-subrip'].includes(s.mime),
                        )
                        .map((source) => (
                          <option key={source.token} value={source.token}>
                            {source.title} · {source.mime}
                          </option>
                        ))}
                    </select>
                  </label>
                )}
              </>
            )}
            {view.presets[route.family] ? (
              <label>
                Offline operation
                <select required name="prompt">
                  <option value="">Select an operation</option>
                  {view.presets[route.family]?.map((name) => (
                    <option key={name} value={name}>
                      {name}
                    </option>
                  ))}
                </select>
              </label>
            ) : (
              <>
                <label>
                  Question, prompt or speech text
                  <input name="prompt" required maxLength={512} />
                </label>
                <label>
                  Seed
                  <input
                    name="seed"
                    type="number"
                    min={0}
                    max={2147483647}
                    required
                    defaultValue={0}
                  />
                </label>
              </>
            )}
            <label>Request identity
              <select name="replaces">
                <option value="">New independent request</option>
                {view.jobs.filter(j => j.execution?.replacement_state === 'review_required' &&
                  j.route.digest === route.digest && j.route.family === route.family &&
                  j.route.revision === route.revision && j.route.device === route.device).map(j =>
                  <option key={j.id} value={j.id}>Fresh review of {j.id} (seed {j.seed})</option>)}
              </select>
            </label>
            <button disabled={busy || !!pending}>
              {view.inputs[route.family]
                ? 'Process this private upload'
                : 'Authorize private generation with this model'}
            </button>
          </form>
        </details>
      ))}
      {view?.jobs.map((job) => (
        <article key={job.id} style={{ overflowWrap: 'anywhere' }}>
          <h4>
            {job.route.model} · {job.state} · attempt {job.attempt}
          </h4>
          <p>
            {job.id} · Seed {job.seed} · Expires {job.expires_at} {job.error}
          </p>
          <NeuralExecutionStatus facts={job.execution} job={job.id} />
          {job.streaming_captions && job.workspace_id === workspace && <LongformMediaPanel streaming key={workspace + ':' + job.actor_id + ':' + job.id + ':stream'}
            workspace={workspace} actor={job.actor_id} job={job.id} />}
          {job.longform && !job.streaming_captions && job.workspace_id === workspace && <LongformMediaPanel key={workspace + ':' + job.actor_id + ':' + job.id}
            workspace={workspace} actor={job.actor_id} job={job.id} />}
          {job.video_intervals && job.workspace_id === workspace && <VideoIntervalPanel key={workspace + ':' + job.actor_id + ':' + job.id + ':video'}
            workspace={workspace} actor={job.actor_id} job={job.id} />}
          {job.receipt && (
            <>
              <p>
                {job.receipt.operation} · {job.receipt.mime} ·{' '}
                {job.receipt.bytes} bytes · {job.receipt.sha256}
              </p>
              {job.receipt.source_sha256 && (
                <details>
                  <summary>Source version</summary>
                  <p>{job.receipt.source_token}</p>
                  <p>SHA-256 {job.receipt.source_sha256}</p>
                </details>
              )}
              {job.receipt.caption_sha256 && (
                <details>
                  <summary>Caption sidecar version</summary>
                  <p>{job.receipt.caption_source_token}</p>
                  <p>SHA-256 {job.receipt.caption_sha256}</p>
                </details>
              )}
              <button
                type="button"
                disabled={busy}
                onClick={() => void run('read', job.id)}
              >
                Preview and export
              </button>
            </>
          )}
          {job.state === 'succeeded' && job.receipt?.source_token && job.receipt.source_sha256 &&
            ['application/x-subrip', 'text/vtt'].includes(job.receipt.mime) &&
            ['speech-caption-srt', 'speech-caption-vtt'].includes(job.route.family) && (
              <CaptionPanel streaming={job.streaming_captions} key={workspace + ':' + job.actor_id + ':' + job.id}
                workspace={workspace} actor={job.actor_id} job={job.id}
                generatedSha256={job.receipt.sha256} sourceToken={job.receipt.source_token} sourceSha256={job.receipt.source_sha256} />
            )}
          {['queued', 'running'].includes(job.state) ? (
            <button
              type="button"
              disabled={busy || job.execution?.can_cancel === false}
              onClick={() => void run('cancel', job.id)}
            >
              Cancel job
            </button>
          ) : (
            <button
              type="button"
              disabled={busy}
              onClick={() => {
                if (window.confirm('Erase this private prompt and result?'))
                  void run('erase', job.id);
              }}
            >
              Erase
            </button>
          )}
        </article>
      ))}
      {preview && (
        <div>
          {preview.text ? (
            <pre style={{ whiteSpace: 'pre-wrap', overflowWrap: 'anywhere' }}>
              {preview.text}
            </pre>
          ) : preview.mime === 'image/png' ? (
            <img src={preview.url} alt="Generated private preview" />
          ) : preview.mime === 'audio/wav' ? (
            <audio controls src={preview.url} />
          ) : (
            <video controls src={preview.url} />
          )}
          <a href={preview.url} download={preview.name}>
            Download private copy
          </a>
          <button type="button" onClick={() => setPreview(undefined)}>
            Close preview
          </button>
        </div>
      )}
    </section>
  );
}
