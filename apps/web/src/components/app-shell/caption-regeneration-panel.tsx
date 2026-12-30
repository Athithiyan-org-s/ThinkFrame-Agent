'use client';

import { useEffect, useRef, useState } from 'react';
import { type CaptionGeneration, type CaptionView, verifiedCaptionBytes, sameCaptionLimits } from '@/lib/caption-contracts';
import { captionRegenerationCandidates, captionRegenerationReview, captionRegenerationAdoption,
  type CaptionRegenerationCandidates, type CaptionRegenerationReview, type CaptionRegenerationAdoption } from '@/lib/caption-regeneration';

export default function CaptionRegenerationPanel({ workspace, actor, job, sourceToken, sourceSha256, generatedSha256, disabled, onBusy, onAdopted, onUncertain, streaming = false }: {
  workspace: string; actor: string; job: string; sourceToken: string; sourceSha256: string; generatedSha256: string; disabled: boolean; streaming?: boolean;
  onBusy: (busy: boolean) => void; onAdopted: (captions: CaptionView) => void; onUncertain: () => void;
}) {
  const [candidates, setCandidates] = useState<CaptionRegenerationCandidates>();
  const [review, setReview] = useState<CaptionRegenerationReview>();
  const [receipt, setReceipt] = useState<CaptionRegenerationAdoption['adoption']>();
  const [cuePage, setCuePage] = useState(0);
  const [confirmed, setConfirmed] = useState(false);
  const [busy, setBusy] = useState(false);
  const [notice, setNotice] = useState('');
  const [file, setFile] = useState<{ url: string; name: string }>();
  const binding = [workspace, actor, job, sourceToken, sourceSha256, generatedSha256, streaming].join(':');
  const currentBinding = useRef(binding); currentBinding.current = binding;
  const active = useRef<string | undefined>(binding);
  const pending = useRef<{ binding: string; controller: AbortController } | undefined>(undefined);
  const busyListener = useRef(onBusy); busyListener.current = onBusy;
  const current = () => active.current === binding && currentBinding.current === binding && document.visibilityState === 'visible';
  useEffect(() => {
    const previous = pending.current;
    if (previous && previous.binding !== binding) { pending.current = undefined; previous.controller.abort(); }
    active.current = binding; setCandidates(undefined); setCuePage(0); setReview(undefined); setReceipt(undefined); setFile(undefined); setConfirmed(false); setBusy(false); busyListener.current(false); setNotice('');
    const hidden = () => { if (document.visibilityState !== 'visible') {
      pending.current?.controller.abort(); pending.current = undefined; setCandidates(undefined); setReview(undefined);
      setReceipt(undefined); setFile(undefined); setConfirmed(false); setBusy(false); busyListener.current(false);
    } };
    document.addEventListener('visibilitychange', hidden);
    return () => {
      document.removeEventListener('visibilitychange', hidden);
      if (active.current === binding) active.current = undefined;
      const cancelled = pending.current;
      if (cancelled?.binding === binding) { pending.current = undefined; cancelled.controller.abort(); }
      if (currentBinding.current === binding) busyListener.current(false);
    };
  }, [binding]);
  useEffect(() => () => { if (file) URL.revokeObjectURL(file.url); }, [file]);

  async function request(action: 'candidates' | 'review' | 'adopt', candidate?: CaptionGeneration) {
    if (!current() || pending.current || disabled) return;
    const baseline = candidates, exact = review;
    if (action === 'review' && (!candidate || !baseline || baseline.version >= 63)) return;
    if (action === 'adopt' && (!confirmed || !exact || Date.parse(exact.expires_at) <= Date.now())) return;
    const requestID = action === 'review' ? crypto.randomUUID() : exact?.request_id;
    const controller = new AbortController(); pending.current = { binding, controller };
    const responseCurrent = () => current() && pending.current?.controller === controller && !controller.signal.aborted;
    setBusy(true); onBusy(true); setConfirmed(false); setFile(undefined); setNotice('Reading independently released caption evidence…');
    if (action !== 'adopt') { setReview(undefined); setReceipt(undefined); }
    try {
      const response = await fetch('/api/ai/workflows', { method: 'POST', cache: 'no-store', signal: controller.signal,
        headers: { 'Content-Type': 'application/json', 'X-ThinkFrame-Actor': actor },
        body: JSON.stringify({ workspace_id: workspace, operation: 'caption_regeneration', job_id: job, action,
          consent: action === 'adopt', ...(action === 'candidates' ? {} : {
            request_id: requestID, candidate_job_id: action === 'review' ? candidate?.job_id : exact?.candidate.job_id,
            expected_version: action === 'review' ? baseline?.version : exact?.expected_version,
            expected_sha256: action === 'review' ? baseline?.head_sha256 : exact?.expected_sha256,
          }), ...(action === 'adopt' ? { decision_digest: exact?.decision_digest } : {}) }),
      });
      if (!response.ok) throw Error();
      const raw = (await response.json()).data;
      if (action === 'candidates') {
        const value = captionRegenerationCandidates.parse(raw);
        if (value.limits.version !== (streaming ? 2 : 1) || value.workspace_id !== workspace || value.actor_id !== actor || value.job_id !== job ||
          value.source_token !== sourceToken || value.source_sha256 !== sourceSha256 || value.generated_sha256 !== generatedSha256) throw Error();
        if (!responseCurrent()) return;
        setCandidates(value); setNotice('Retained independently completed caption jobs loaded. No inference was requested.');
      } else if (action === 'review') {
        const value = captionRegenerationReview.parse(raw);
        if (!candidate || !baseline || !sameCaptionLimits(value.limits, baseline.limits) || value.workspace_id !== workspace || value.actor_id !== actor || value.job_id !== job || value.request_id !== requestID ||
          value.generated_sha256 !== generatedSha256 || value.expected_version !== baseline.version || value.expected_head_revision !== baseline.head_revision ||
          value.expected_sha256 !== baseline.head_sha256 || JSON.stringify(value.candidate) !== JSON.stringify(candidate) ||
          value.candidate.source_token !== sourceToken || value.candidate.source_sha256 !== sourceSha256 || Date.parse(value.expires_at) <= Date.now()) throw Error();
        const bytes = await verifiedCaptionBytes(value.preview);
        if (!responseCurrent()) return;
        setReview(value); setCuePage(0); setFile({ url: URL.createObjectURL(new Blob([bytes], { type: value.preview.mime })), name: value.preview.filename });
        setNotice('Exact generated track and authenticated private artifact loaded. Review the measured timings, source version and model receipt before adoption.');
      } else {
        const value = captionRegenerationAdoption.parse(raw);
        if (!exact || !sameCaptionLimits(value.captions.limits, exact.limits) || value.workspace_id !== workspace || value.actor_id !== actor || value.job_id !== job ||
          value.adoption.request_id !== exact.request_id || value.adoption.decision_digest !== exact.decision_digest ||
          value.adoption.candidate_job_id !== exact.candidate.job_id || value.adoption.sha256 !== exact.candidate.sha256 || value.adoption.revision !== exact.expected_version + 1 ||
          value.captions.source_token !== sourceToken || value.captions.source_sha256 !== sourceSha256 || value.captions.generated_sha256 !== generatedSha256) throw Error();
        if (value.captions.export) await verifiedCaptionBytes(value.captions.export);
        if (!responseCurrent()) return;
        setReceipt(value.adoption); setReview(undefined); setCandidates(undefined); onAdopted(value.captions);
        setNotice(value.adoption.available ? 'Immutable generated-track adoption confirmed. The parent panel displays the current server head, which may have advanced after this receipt.' :
          'The adoption receipt is confirmed, but that accepted track is now erased or unavailable. The parent panel displays current retained history.');
      }
    } catch {
      if (responseCurrent()) {
        setReview(undefined); setCandidates(undefined); setFile(undefined);
        if (action === 'adopt') onUncertain();
        setNotice(action === 'adopt' ? 'Adoption outcome unconfirmed. Read current caption metadata and reload candidates before another exact review. No retry or inference request was sent.' :
          'The source, head, candidate receipt or retention changed. Reload candidates before a new review. No inference or caption change was requested.');
      }
    } finally {
      if (pending.current?.controller === controller) {
        if (current()) { setBusy(false); onBusy(false); }
        pending.current = undefined;
      }
    }
  }

  return <details>
    <summary>Review and adopt an independently regenerated caption track</summary>
    <p>Regeneration runs through a separately authorized media job for this exact private source version. Adoption uses that job’s released caption artifact and measured timing; it does not run a model or validate subtitle alignment.</p>
    <button type="button" disabled={disabled || busy} onClick={() => void request('candidates')}>Find retained same-source caption jobs</button>
    <p role="status">{notice}</p>
    {candidates && <>
      <p>Target history version {candidates.version} · Head revision {candidates.head_revision} · Retention {candidates.expires_at}</p>
      <p>Source object {candidates.source_object} · Immutable source version {candidates.source_version}</p>
      {!candidates.candidates.length && <p>No eligible independently completed caption job is retained for this source. Create and review a separate caption operation through the existing media controls, then return here.</p>}
      {candidates.candidates.map((candidate) => <article key={candidate.job_id}>
        <h5>Generated job {candidate.job_id}</h5><GenerationEvidence candidate={candidate} />
        <button type="button" disabled={disabled || busy || candidates.version >= 63 || Date.parse(candidate.expires_at) <= Date.now()}
          onClick={() => void request('review', candidate)}>Review this exact generated track</button>
      </article>)}
      {candidates.version >= 63 && <p>The shared edit and adoption limit has been reached. The final full-history erase remains available when added tracks exist.</p>}
    </>}
    {review && <fieldset disabled={disabled || busy}>
      <legend>Exact generated-track adoption review</legend><GenerationEvidence candidate={review.candidate} />
      <p>Target job {review.job_id} · Actor {review.actor_id} · Workspace {review.workspace_id}</p>
      <p>Expected history version {review.expected_version} · Expected head revision {review.expected_head_revision}</p>
      <p>Expected head SHA-256 {review.expected_sha256}</p><p>Request {review.request_id} · Review expires {review.expires_at}</p>
      <p>Exact decision digest {review.decision_digest}</p>
      <p>Showing cues {cuePage * 32 + 1}–{Math.min(cuePage * 32 + 32, review.cues.length)} of {review.cues.length}. The exact review covers the entire track.</p>
      <button type="button" disabled={cuePage === 0} onClick={() => setCuePage((page) => Math.max(0, page - 1))}>Previous cues</button>
      <button type="button" disabled={(cuePage + 1) * 32 >= review.cues.length} onClick={() => setCuePage((page) => page + 1)}>Next cues</button>
      <table><thead><tr><th>Cue</th><th>Measured start ms</th><th>Measured end ms</th><th>Generated text</th></tr></thead>
        <tbody>{review.cues.slice(cuePage * 32, cuePage * 32 + 32).map((cue) => <tr key={cue.ordinal}><td>{cue.ordinal}</td><td>{cue.start_ms}</td><td>{cue.end_ms}</td><td>{cue.text}</td></tr>)}</tbody></table>
      {file && <a href={file.url} download={file.name}>Download reviewed private {file.name}</a>}
      <label><input type="checkbox" checked={confirmed} onChange={(event) => setConfirmed(event.target.checked)} /> Adopt this exact released track, source version, timing and receipt as a new immutable revision. This does not authorize inference.</label>
      <button type="button" disabled={!confirmed || Date.parse(review.expires_at) <= Date.now()} onClick={() => void request('adopt')}>Adopt reviewed generated track</button>
      <button type="button" onClick={() => { setReview(undefined); setConfirmed(false); setFile(undefined); }}>Discard adoption review</button>
    </fieldset>}
    {receipt && <details><summary>Immutable adoption receipt</summary><pre>{JSON.stringify(receipt, null, 2)}</pre></details>}
  </details>;
}

function GenerationEvidence({ candidate }: { candidate: CaptionGeneration }) {
  return <dl>
    <dt>Registered model and artifact</dt><dd>{candidate.model} · {candidate.model_revision}<br />{candidate.model_digest}</dd>
    <dt>Device</dt><dd>{candidate.device}</dd><dt>Private source</dt><dd>{candidate.source_object} · {candidate.source_version}<br />{candidate.source_token}<br />SHA-256 {candidate.source_sha256}</dd>
    <dt>Released artifact</dt><dd>{candidate.format.toUpperCase()} · {candidate.bytes} bytes · {candidate.sha256}</dd>
    <dt>Authenticated generation receipt</dt><dd>{candidate.receipt_digest}</dd>
    <dt>Language</dt><dd>{candidate.language ?? 'Unspecified'}{candidate.language ? ' (model reported)' : ''}</dd>
    <dt>Retention</dt><dd>{candidate.created_at} to {candidate.expires_at}</dd>
  </dl>;
}
