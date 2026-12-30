'use client';
import { useEffect, useRef, useState } from 'react';
import { videoIntervalView, sameVideoIntervalSource, type VideoIntervalView } from '@/lib/video-intervals';

export default function VideoIntervalPanel({ workspace, actor, job }: { workspace: string; actor: string; job: string }) {
  const [view, setView] = useState<VideoIntervalView>();
  const [busy, setBusy] = useState(false), [notice, setNotice] = useState('');
  const [output, setOutput] = useState<{ url: string; name: string; text: string; digest: string }>();
  const identity = workspace + ':' + actor + ':' + job, current = useRef(identity); current.current = identity;
  const active = useRef(false), request = useRef<AbortController | undefined>(undefined);
  useEffect(() => {
    active.current = true; setView(undefined); setOutput(undefined); setBusy(false); setNotice('');
    return () => { active.current = false; request.current?.abort(); request.current = undefined; };
  }, [identity]);
  useEffect(() => () => { if (output) URL.revokeObjectURL(output.url); }, [output]);
  async function send(ordinal?: number) {
    if (!active.current || request.current) return;
    const previous = view, checkpoint = ordinal ? previous?.intervals[ordinal - 1]?.attempts.find((attempt) => attempt.state === 'published') : undefined;
    if (ordinal && (!previous?.source_current || !checkpoint)) return;
    const controller = new AbortController(); request.current = controller; setBusy(true); setOutput(undefined);
    try {
      const response = await fetch('/api/ai/workflows', { method: 'POST', cache: 'no-store', signal: controller.signal,
        headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ operation: 'video_intervals', workspace_id: workspace,
          job_id: job, action: ordinal ? 'export' : 'read', consent: false, ...(ordinal ? { interval: ordinal } : {}) }) });
      if (!response.ok) throw Error();
      const next = videoIntervalView.parse((await response.json()).data);
      if (next.workspace_id !== workspace || next.actor_id !== actor || next.job_id !== job || (previous && !sameVideoIntervalSource(previous, next))) throw Error();
      let prepared: typeof output;
      if (ordinal) {
        const artifact = next.export;
        if (!artifact || artifact.ordinal !== ordinal || artifact.checkpoint_sha256 !== checkpoint?.sha256) throw Error();
        const bytes = Uint8Array.from(atob(artifact.data), (char) => char.charCodeAt(0));
        const digest = Array.from(new Uint8Array(await crypto.subtle.digest('SHA-256', bytes)), (byte) => byte.toString(16).padStart(2, '0')).join('');
        if (bytes.length !== artifact.bytes || digest !== artifact.sha256 || digest !== artifact.checkpoint_sha256) throw Error();
        const text = new TextDecoder('utf-8', { fatal: true }).decode(bytes);
        if (!active.current || current.current !== identity || request.current !== controller) return;
        prepared = { url: URL.createObjectURL(new Blob([bytes], { type: artifact.mime })), name: artifact.filename, text, digest };
      } else if (next.export !== null) throw Error();
      if (!active.current || current.current !== identity || request.current !== controller) return;
      setView(next); setOutput(prepared); setNotice(ordinal ? 'Private interval text verified against the exact published checkpoint.' : 'Current parent state and durable interval progress loaded.');
    } catch {
      if (active.current && current.current === identity && request.current === controller) { setView(undefined); setOutput(undefined); setNotice('Interval progress or export is unavailable for this source and session. Read current parent jobs before continuing.'); }
    } finally {
      if (request.current === controller) request.current = undefined;
      if (active.current && current.current === identity) setBusy(false);
    }
  }
  return <details>
    <summary>Sampled video interval progress and private exports</summary>
    <p>This independently reviewed operation covers a fixed source presentation-time window from 0–120 seconds in six adjacent intervals. It samples up to six frames per interval and retains measured extracted audio clocks with generated CTC evidence. Full-file duration is unknown. These observations do not establish continuous video comprehension.</p>
    <button type="button" disabled={busy} onClick={() => void send()}>Read durable interval progress</button>
    <p role="status">{notice}</p>
    {view && <>
      <p>Parent state: {view.state.replaceAll('_', ' ')} · Published intervals {view.completed_count}/6 · Expires {view.expires_at}. Published partials do not establish parent success.</p>
      {!view.source_current && <p>Source access is no longer current. Retained checkpoint metadata remains visible; private exports are unavailable.</p>}
      <details><summary>Exact source and graph identity</summary><pre style={{ whiteSpace: 'pre-wrap', overflowWrap: 'anywhere' }}>{JSON.stringify({ job: view.job_id, root: view.root_id, node: view.graph_node, graph: view.graph_digest, source_version: view.source_token, source_sha256: view.source_sha256 }, null, 2)}</pre></details>
      {view.intervals.map((interval) => <section key={interval.ordinal} aria-label={'Source interval ' + interval.ordinal}>
        <h4>Interval {interval.ordinal} · {interval.state.replaceAll('_', ' ')}</h4>
        <p>Immutable source PTS range [{interval.start_ms}, {interval.end_ms}) ms.</p>
        {interval.evidence ? <>
          <p>Observed frames: {interval.evidence.frame_count}. First PTS: {interval.evidence.first_pts_ms ?? 'not observed'}{interval.evidence.first_pts_ms !== null ? ' ms' : ''}; last PTS: {interval.evidence.last_pts_ms ?? 'not observed'}{interval.evidence.last_pts_ms !== null ? ' ms' : ''}.</p>
          <p>Audio state: {interval.evidence.audio_state}. Decoded samples: {interval.evidence.audio_sample_count} at 16,000 Hz. Source sample range: {interval.evidence.audio_start_sample === null ? 'unavailable' : `[${interval.evidence.audio_start_sample}, ${interval.evidence.audio_end_sample})`}. Generated cues: {interval.evidence.cue_count}.</p>
          <p>{interval.evidence.complete ? 'This published interval satisfies its bounded evidence contract.' : 'This published interval remains partial; short or untranscribed audio cannot establish complete parent success.'} Caption timing is relative to the measured extracted PCM; subtitle alignment is not independently verified.</p>
        </> : <p>No interval evidence has been published.</p>}
        {!interval.attempts.length && <p>No interval attempt has been admitted.</p>}
        {interval.attempts.map((attempt) => <details key={attempt.id}>
          <summary>Attempt {attempt.attempt} · {attempt.state} · fence {attempt.fence}</summary>
          <p>Observed elapsed wall time: {attempt.elapsed_ms === null ? 'not reported' : attempt.elapsed_ms + ' ms'}. This does not measure CPU utilization.</p>
          <p>Process release: {attempt.process_release}. {attempt.process_release === 'unconfirmed' ? 'Processing resource holds remain unresolved.' : 'Child process release is confirmed.'}</p>
          <pre style={{ whiteSpace: 'pre-wrap', overflowWrap: 'anywhere' }}>{JSON.stringify(attempt, null, 2)}</pre>
        </details>)}
        {view.source_current && interval.state === 'completed' && <button type="button" disabled={busy} onClick={() => void send(interval.ordinal)}>Prepare private text for interval {interval.ordinal}</button>}
      </section>)}
      <p>Use the parent job controls to cancel remaining work or erase retained outputs. Final private text is available only after parent success. Video interval evidence is not an editable caption track.</p>
    </>}
    {output && <section aria-label="Verified interval export"><p>Exact checkpoint SHA-256 {output.digest}</p><pre style={{ whiteSpace: 'pre-wrap', overflowWrap: 'anywhere' }}>{output.text}</pre>
      <a href={output.url} download={output.name}>Save {output.name}</a><button type="button" onClick={() => setOutput(undefined)}>Close private export</button></section>}
  </details>;
}
