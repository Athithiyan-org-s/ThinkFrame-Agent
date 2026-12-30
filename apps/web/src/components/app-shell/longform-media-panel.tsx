'use client';

import { useEffect, useRef, useState } from 'react';
import { longformView, sameLongformSource, type LongformView } from '@/lib/longform-media';
import { streamingCaptionView, sameStreamingCaptionSource, type StreamingCaptionView } from '@/lib/streaming-captions';

function isStreaming(view: LongformView | StreamingCaptionView): view is StreamingCaptionView {
  return 'schema' in view && view.schema === 'thinkframe.streaming-captions.v2';
}

export default function LongformMediaPanel({ workspace, actor, job, streaming = false }: { workspace: string; actor: string; job: string; streaming?: boolean }) {
  const [view, setView] = useState<LongformView | StreamingCaptionView>();
  const [busy, setBusy] = useState(false);
  const [notice, setNotice] = useState('');
  const [download, setDownload] = useState<{ url: string; name: string; text: string; sha256: string; checkpoint: string }>();
  const identity = workspace + ':' + actor + ':' + job + ':' + streaming;
  const current = useRef(identity); current.current = identity;
  const active = useRef(false);
  const request = useRef<AbortController | undefined>(undefined);
  useEffect(() => {
    active.current = true; setView(undefined); setDownload(undefined); setBusy(false); setNotice('');
    const hidden = () => { if (document.visibilityState !== 'visible') {
      request.current?.abort(); setDownload(undefined); setView(undefined);
    } };
    document.addEventListener('visibilitychange', hidden);
    return () => { document.removeEventListener('visibilitychange', hidden); active.current = false; request.current?.abort(); request.current = undefined; };
  }, [identity]);
  useEffect(() => () => { if (download) URL.revokeObjectURL(download.url); }, [download]);

  async function send(ordinal?: number, format?: 'srt' | 'vtt') {
    if (!active.current || request.current || document.visibilityState !== 'visible') return;
    const previous = view;
    const checkpoint = ordinal ? previous?.chunks[ordinal - 1]?.attempts.find((item) => item.state === 'published') : undefined;
    if (ordinal && (!previous?.source_current || !checkpoint || !format)) return;
    const controller = new AbortController(); request.current = controller; setBusy(true); setDownload(undefined);
    try {
      const response = await fetch('/api/ai/workflows', { method: 'POST', cache: 'no-store', signal: controller.signal,
        headers: { 'Content-Type': 'application/json', 'X-ThinkFrame-Actor': actor },
        body: JSON.stringify({ operation: streaming ? 'streaming_captions' : 'longform_media',
          workspace_id: workspace, job_id: job, action: ordinal ? 'export' : 'read', consent: false,
          ...(ordinal ? { chunk: ordinal, format } : {}) }) });
      if (!response.ok) throw Error();
      const result = (streaming ? streamingCaptionView : longformView).parse((await response.json()).data);
      if (result.workspace_id !== workspace || result.actor_id !== actor || result.job_id !== job ||
        (previous && (streaming ? !isStreaming(previous) || !isStreaming(result) ||
          !sameStreamingCaptionSource(previous, result) : isStreaming(previous) || isStreaming(result) || !sameLongformSource(previous, result)))) throw Error();
      let artifact: typeof download;
      if (ordinal) {
        const value = result.export;
        if (!value || value.ordinal !== ordinal || value.format !== format || value.checkpoint_sha256 !== checkpoint?.sha256) throw Error();
        const bytes = Uint8Array.from(atob(value.data), (char) => char.charCodeAt(0));
        const digest = Array.from(new Uint8Array(await crypto.subtle.digest('SHA-256', bytes)), (byte) => byte.toString(16).padStart(2, '0')).join('');
        if (bytes.byteLength !== value.bytes || digest !== value.sha256) throw Error();
        const text = new TextDecoder('utf-8', { fatal: true }).decode(bytes);
        if (!active.current || current.current !== identity || request.current !== controller || document.visibilityState !== 'visible') return;
        artifact = { url: URL.createObjectURL(new Blob([bytes], { type: value.mime })), name: value.filename, text,
          sha256: value.sha256, checkpoint: value.checkpoint_sha256 };
      } else if (result.export !== null) throw Error();
      if (!active.current || current.current !== identity || request.current !== controller || document.visibilityState !== 'visible') return;
      setView(result); setDownload(artifact);
      setNotice(ordinal ? 'Private partial export verified against its published checkpoint and converted output receipt.' : 'Current parent state and durable chunk checkpoints loaded.');
    } catch {
      if (active.current && current.current === identity && request.current === controller) {
        setView(undefined); setDownload(undefined); setNotice('Long-form progress or export is unavailable for this source and session. Read current jobs before continuing.');
      }
    } finally {
      if (request.current === controller) request.current = undefined;
      if (active.current && current.current === identity) setBusy(false);
    }
  }

  return <details>
    <summary>{streaming ? 'Streamed PCM caption progress and partial exports' : 'Long-form caption progress and partial exports'}</summary>
    <p>{streaming ? 'This exact reviewed operation supports finite PCM WAV/AIFF sources over 20 seconds and up to 600 seconds, within 32 MiB, through at most 30 bounded chunks. Each range retains its source sample offsets.' :
      'This independently reviewed operation processes private WAV/AIFF sources over 20 seconds and up to 120 seconds, within 4 MiB, using at most six bounded chunks.'} Chunk publication does not establish successful completion of the parent job.</p>
    <button type="button" disabled={busy} onClick={() => void send()}>Read durable chunk progress</button>
    <p role="status">{notice}</p>
    {view && <>
      <p>Parent state: {view.state.replaceAll('_', ' ')} · Published chunks {view.completed_count}/{view.chunk_count} · Expires {view.expires_at}</p>
      {'schema' in view && <p>Source size {view.source_bytes} bytes · {view.channels} channels · {view.sample_width} bytes per sample · Reviewed completion window {view.completion_seconds}s · Deadline {view.deadline}. Final captions are bounded to 2,048 cues and 256 KiB.</p>}
      <p>Source {view.frame_count} samples at {view.sample_rate} Hz · Duration {view.duration_ms} ms. Generated timing uses CTC offsets relative to the decoded source samples; subtitle alignment is not independently verified.</p>
      {!view.source_current && <p>The original source is no longer available to this session. Retained checkpoint metadata remains visible; private exports are unavailable.</p>}
      <details><summary>Exact source and graph identity</summary><pre style={{ whiteSpace: 'pre-wrap', overflowWrap: 'anywhere' }}>{JSON.stringify({ job: view.job_id, root: view.root_id, node: view.graph_node,
        graph_digest: view.graph_digest, source_token: view.source_token, source_sha256: view.source_sha256,
        ...('schema' in view ? { grant_digest: view.grant_digest } : {}) }, null, 2)}</pre></details>
      {view.chunks.map((chunk) => <section key={chunk.ordinal}>
        <h4>Chunk {chunk.ordinal} · {chunk.state}</h4>
        <p>Immutable sample range [{chunk.start_sample}, {chunk.end_sample}) · Source interval {Math.floor(chunk.start_sample * 1000 / view.sample_rate)}–{Math.floor(chunk.end_sample * 1000 / view.sample_rate)} ms.</p>
        <p style={{ overflowWrap: 'anywhere' }}>Input SHA-256 {chunk.input_sha256}</p>
        {!chunk.attempts.length && <p>No chunk attempt has been admitted.</p>}
        {chunk.attempts.map((attempt) => <details key={attempt.id}>
          <summary>Attempt {attempt.attempt} · {attempt.state} · fence {attempt.fence}</summary>
          <p>{attempt.id} · Started {attempt.started_at} · Finished {attempt.finished_at ?? 'Not reported'}</p>
          <p>Observed attempt wall time: {attempt.elapsed_ms === null ? 'Not reported' : attempt.elapsed_ms + ' ms'}. This is not CPU utilization.</p>
          <p>Process release: {attempt.process_release}.{attempt.process_release === 'unconfirmed' ? ' Processing resource holds remain unresolved.' : ' Child process release is confirmed.'}</p>
          <p>Published bytes: {attempt.bytes ?? 'Not published'} · Checkpoint SHA-256: {attempt.sha256 ?? 'Not published'}</p>
        </details>)}
        {chunk.state === 'completed' && view.source_current && <>
          <button type="button" disabled={busy} onClick={() => void send(chunk.ordinal, 'srt')}>Prepare private SRT for chunk {chunk.ordinal}</button>
          <button type="button" disabled={busy} onClick={() => void send(chunk.ordinal, 'vtt')}>Prepare private WebVTT for chunk {chunk.ordinal}</button>
        </>}
      </section>)}
      <p>Use the parent job controls to cancel the remaining work or erase retained outputs. A final artifact is available only after the parent reports success; completed chunks can remain available after an interrupted or cancelled parent while source access and retention permit.</p>
    </>}
    {download && <section><h4>Verified private partial export</h4><p>Checkpoint {download.checkpoint} · Export SHA-256 {download.sha256}</p>
      <pre style={{ whiteSpace: 'pre-wrap' }}>{download.text}</pre><a href={download.url} download={download.name}>Save {download.name}</a>
      <button type="button" onClick={() => setDownload(undefined)}>Close partial export</button></section>}
  </details>;
}
