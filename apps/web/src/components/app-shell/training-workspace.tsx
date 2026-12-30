'use client';

import { useEffect, useRef, useState } from 'react';
import { confirmedTraining, trainingCommand, type TrainingCommand, type TrainingJob, type TrainingProfile,
  type TrainingReport, type TrainingReview } from '@/lib/training';

export default function TrainingWorkspace({ workspace, actor, canStart }: { workspace: string; actor: string; canStart: boolean }) {
  const [report, setReport] = useState<TrainingReport>();
  const [review, setReview] = useState<TrainingReview>();
  const [confirmed, setConfirmed] = useState(false);
  const [change, setChange] = useState<{ action: 'cancel' | 'erase'; job: TrainingJob }>();
  const [changeConfirmed, setChangeConfirmed] = useState(false);
  const [recovery, setRecovery] = useState<string>();
  const [jobId, setJobId] = useState('');
  const [busy, setBusy] = useState(false);
  const [notice, setNotice] = useState('Read current registered profiles and retained jobs before preparing training.');
  const unreleased = !!report?.jobs.some((job) => job.release_unconfirmed || job.state === 'reconciliation_required');
  const binding = workspace + ':' + actor;
  const owner = useRef(binding); owner.current = binding;
  const active = useRef<string | undefined>(binding);
  const pending = useRef<{ binding: string; controller: AbortController } | undefined>(undefined);
  const current = () => owner.current === binding && active.current === binding;
  useEffect(() => {
    const previous = pending.current;
    if (previous && previous.binding !== binding) { pending.current = undefined; previous.controller.abort(); }
    active.current = binding; setReport(undefined); setReview(undefined); setConfirmed(false); setChange(undefined); setChangeConfirmed(false);
    setRecovery(undefined); setJobId(''); setBusy(false); setNotice('Read current registered profiles and retained jobs before preparing training.');
    return () => {
      if (active.current === binding) active.current = undefined;
      const request = pending.current;
      if (request?.binding === binding) { pending.current = undefined; request.controller.abort(); }
    };
  }, [binding]);

  async function send(command: TrainingCommand, exact?: TrainingReview) {
    if (!current() || pending.current) return;
    const parsed = trainingCommand.safeParse(command);
    if (!parsed.success) { setNotice('Use a complete training request with an exact valid job identity.'); return; }
    const body = parsed.data;
    if (['review', 'submit'].includes(body.action) && (!canStart || recovery || unreleased)) return;
    if (body.action === 'submit' && (!confirmed || !exact || exact.job_id !== body.id || exact.decision_digest !== body.decision_digest || Date.parse(exact.profile.expires_at) <= Date.now())) return;
    if (['cancel', 'erase'].includes(body.action) && (recovery || !changeConfirmed || !change || change.job.id !== body.id || change.action !== body.action)) return;
    const mutation = ['submit', 'cancel', 'erase'].includes(body.action);
    const controller = new AbortController(); pending.current = { binding, controller };
    setBusy(true); setConfirmed(false); setChangeConfirmed(false); setNotice('Reading the authoritative training ledger…');
    if (body.action !== 'submit') setReview(undefined);
    if (mutation) { setRecovery(body.id); setJobId(body.id ?? ''); }
    try {
      const response = await fetch('/api/ai/training', { method: 'POST', cache: 'no-store', signal: controller.signal,
        headers: { 'Content-Type': 'application/json', 'X-ThinkFrame-Actor': actor }, body: JSON.stringify(body) });
      if (!response.ok) {
        if (current() && [401, 403].includes(response.status)) setReport(undefined);
        throw Error();
      }
      const value = await confirmedTraining((await response.json()).data, workspace, actor, body);
      if (body.action === 'submit' && exact && value.jobs[0].registry_sha256 !== exact.registry_sha256) throw Error();
      if (body.action === 'erase' && value.jobs[0].erase_requested_at === null) throw Error();
      if (!current()) return;
      setReport(value); setReview(value.review ?? undefined); setChange(undefined);
      if (mutation || body.action === 'read' && body.id === recovery || body.action === 'list' && value.jobs.some((job) => job.id === recovery)) setRecovery(undefined);
      if (body.action === 'submit') setReview(undefined);
      setNotice(body.action === 'review' ? 'Exact profile and route review verified. Review alone does not authorize training.' :
        body.action === 'submit' ? 'Request received. Execution requires platform approval. Check the request for progress.' :
        body.action === 'cancel' ? 'Cancellation request returned the current durable job state. Unconfirmed process release continues to hold capacity.' :
        body.action === 'erase' ? 'Erasure request confirmed. Content is erased only when its lifecycle reports completion; unresolved process or storage holds remain visible.' :
        'Current caller-scoped training profiles and retained job evidence loaded.');
    } catch {
      if (current()) {
        setReview(undefined); setChange(undefined); setConfirmed(false);
        setNotice(mutation ? 'The mutation outcome is unconfirmed. Read the same job before another submission. No mutation was retried.' :
          'Training data is unavailable or its scope changed. Refresh your session and read the same job or current list before continuing.');
      }
    } finally {
      if (pending.current?.controller === controller) pending.current = undefined;
      if (current()) setBusy(false);
    }
  }
  const read = (identifier: string) => send({ workspace_id: workspace, action: 'read', id: identifier, consent: false });
  return <section className="app-page">
    <h2>My training requests</h2>
    <p>Training uses an operator-registered, caller-bound model and dataset profile. Review the complete fixed contract before submitting a training request. A platform administrator must approve execution. Results remain private and inactive.</p>
    {!canStart && <p>New training review and submission are unavailable for this role or deployment setting. Current job reads, cancellation and erasure remain available through their existing authorization.</p>}
    {unreleased && <p>A returned job still has unconfirmed process release or requires reconciliation. Read and reconcile its existing attempt before reviewing another training job.</p>}
    <button type="button" disabled={busy} onClick={() => void send({ workspace_id: workspace, action: 'list', consent: false })}>Read registered profiles and retained jobs</button>
    <form onSubmit={(event) => { event.preventDefault(); void read(jobId); }}>
      <label>Existing training job ID<input value={jobId} onChange={(event) => setJobId(event.target.value)} required pattern="[a-f0-9]{8}-([a-f0-9]{4}-){3}[a-f0-9]{12}" disabled={busy} /></label>
      <button disabled={busy}>Read this exact job</button>
    </form>
    <p role="status">{notice}</p>
    {recovery && <aside><p>Unconfirmed job: {recovery}. Current process state and retained reservations must be read before another training submission.</p>
      <button type="button" disabled={busy} onClick={() => void read(recovery)}>Read unconfirmed job</button></aside>}
    {report && <>
      <details><summary>Policy and caller scope</summary><p>Actor {report.actor_id} · Workspace {report.workspace_id}</p><p>{report.policy_mapping.join(' · ')}</p><p>No model activation occurred.</p></details>
      {canStart && <><h3>Registered training profiles</h3>
      {!report.profiles.length && <p>No currently eligible training profile is reported for this actor and workspace. Retained job management remains available.</p>}
      {report.profiles.map((offer) => <article key={offer.profile_sha256}>
        <h4>{offer.profile.model_id} · {offer.profile.mode}</h4><Profile profile={offer.profile} />
        <p>Profile SHA-256 {offer.profile_sha256}<br />Registry SHA-256 {offer.registry_sha256}</p>
        <p>Worker observation {offer.observed_at} · Cooperative process slot {offer.capacity_available ? 'reported available' : 'unavailable at that observation'}. This does not measure GPU or CPU utilization and does not authorize execution.</p>
        <button type="button" disabled={busy || !canStart || !!recovery || unreleased || Date.parse(offer.profile.expires_at) <= Date.now()}
          onClick={() => void send({ workspace_id: workspace, action: 'review', id: crypto.randomUUID(), profile_sha256: offer.profile_sha256, consent: false })}>Review training request</button>
      </article>)}
      </>}<h3>My training results</h3>
      <p>The list contains up to 30 retained caller-owned jobs. Read an older known job by its exact ID.</p>
      {!report.jobs.length && <p>No retained training jobs were returned.</p>}
      {report.jobs.map((job) => <article key={job.id}>
        <h4>{job.state.replaceAll('_', ' ')} · {job.id}</h4>
        {job.platform_review && <p>Platform review · {job.platform_review.replaceAll('_',' ')}</p>}
        <Job job={job} />
        <button type="button" disabled={busy} onClick={() => void read(job.id)}>Read current job</button>
        {['queued', 'running'].includes(job.state) && <button type="button" disabled={busy || !!recovery || job.cancel_requested} onClick={() => { setChange({ action: 'cancel', job }); setChangeConfirmed(false); setReview(undefined); }}>Review cancellation</button>}
        {!['queued', 'running'].includes(job.state) && job.erase_requested_at === null && <button type="button" disabled={busy || !!recovery} onClick={() => { setChange({ action: 'erase', job }); setChangeConfirmed(false); setReview(undefined); }}>Review private artifact erasure</button>}
      </article>)}
    </>}
    {canStart && review && <fieldset disabled={busy || !canStart || !!recovery || unreleased}>
      <legend>Exact training authorization review</legend>
      <Profile profile={review.profile} />
      <p>Job {review.job_id} · Actor {review.actor_id} · Workspace {review.workspace_id}</p>
      <p>Decision digest {review.decision_digest}<br />Profile {review.profile_sha256}<br />Registry {review.registry_sha256}</p>
      <details><summary>Complete immutable review and resource route</summary><pre>{JSON.stringify(review, null, 2)}</pre></details>
      <label><input type="checkbox" checked={confirmed} onChange={(event) => setConfirmed(event.target.checked)} /> Authorize this exact local training profile, model and dataset manifests, device, runtime, steps, resource ceilings and retention for the displayed job. No model activation or promotion is authorized.</label>
      <button type="button" disabled={!confirmed || Date.parse(review.profile.expires_at) <= Date.now()} onClick={() => void send({ workspace_id: workspace, action: 'submit', id: review.job_id, profile_sha256: review.profile_sha256, decision_digest: review.decision_digest, consent: true }, review)}>Submit training request</button>
      <button type="button" onClick={() => { setReview(undefined); setConfirmed(false); }}>Discard training review</button>
    </fieldset>}
    {change && <fieldset disabled={busy}>
      <legend>{change.action === 'cancel' ? 'Confirm training cancellation' : 'Confirm private training artifact erasure'}</legend>
      <p>Actor {actor} · Workspace {workspace} · Job {change.job.id}</p><p>Profile {change.job.profile_sha256} · Last observed fence {change.job.fence}</p>
      <p>{change.action === 'cancel' ? 'Request cancellation of this exact job. Process occupancy remains held until the worker confirms release.' : 'Permanently erase this job’s retained training outputs and profile content. Audit digests and unresolved resource holds remain; no registered model is activated or retired.'}</p>
      <label><input type="checkbox" checked={changeConfirmed} onChange={(event) => setChangeConfirmed(event.target.checked)} /> Confirm this exact {change.action === 'cancel' ? 'cancellation' : 'erasure'} request.</label>
      <button type="button" disabled={!changeConfirmed} onClick={() => void send({ workspace_id: workspace, action: change.action, id: change.job.id, consent: change.action === 'erase' })}>Confirm {change.action}</button>
      <button type="button" onClick={() => { setChange(undefined); setChangeConfirmed(false); }}>Keep current job</button>
    </fieldset>}
  </section>;
}

function Profile({ profile }: { profile: TrainingProfile }) {
  return <dl>
    <dt>Operator profile</dt><dd>{profile.id} · {profile.review_reference}</dd>
    <dt>Registered model</dt><dd>{profile.model_id} · {profile.model_revision}<br />Manifest SHA-256 {profile.model_manifest_sha256}</dd>
    <dt>Private training data</dt><dd>Data SHA-256 {profile.dataset_sha256}<br />Manifest SHA-256 {profile.dataset_manifest_sha256}</dd>
    <dt>Resume source</dt><dd>{profile.resume_manifest_sha256 ?? 'No registered resume checkpoint'}</dd>
    <dt>Training configuration</dt><dd>{profile.mode} · Labels {profile.labels} · Epochs {profile.epochs} · Batch {profile.batch_size} · Maximum steps {profile.max_steps}<br />Last-block setting {profile.last_blocks ?? 'not specified'} · Save optimizer/resume state {profile.save_resume_state ? 'yes' : 'no'}</dd>
    <dt>Registered runtime and device</dt><dd>PyTorch {profile.runtime.torch} · Transformers {profile.runtime.transformers} · safetensors {profile.runtime.safetensors}<br />{profile.device}</dd>
    <dt>Resource ceilings</dt><dd>{profile.max_seconds} seconds · {profile.memory_mib} MiB memory · {profile.storage_bytes} bytes storage</dd>
    <dt>Retention and profile expiry</dt><dd>{profile.retention_hours} hours · Profile expires {profile.expires_at}</dd>
  </dl>;
}

function Job({ job }: { job: TrainingJob }) {
  return <>
    <p>Created {job.created_at} · Deadline {job.deadline} · Retained until {job.retained_until}</p>
    <p>Attempt {job.attempt} · Worker fence {job.fence} · Dispatch fence {job.dispatch_fence ?? 'not dispatched'} · Cancellation {job.cancel_requested ? 'requested' : 'not requested'}</p>
    {job.error_code && <p>Reported error {job.error_code}</p>}
    <p>Process release {job.release_unconfirmed ? 'unconfirmed; occupied capacity and unresolved holds remain' : 'no unconfirmed process release reported'}. Model activation: disabled.</p>
    <p>Erasure {job.erased_at ? 'completed at ' + job.erased_at : job.erase_requested_at ? 'requested at ' + job.erase_requested_at + '; physical cleanup is pending' : 'not requested'}</p>
    {job.profile ? <details><summary>Retained exact profile</summary><Profile profile={job.profile} /></details> : <p>Profile content is no longer returned. Retention, erasure and audit bindings remain authoritative.</p>}
    <p>Profile SHA-256 {job.profile_sha256}<br />Registry SHA-256 {job.registry_sha256}<br />Receipt SHA-256 {job.receipt_digest ?? 'not reported'}</p>
    {job.receipt ? <>
      <p>Authenticated worker outcome {job.receipt.outcome} · Supervised wall time {job.receipt.elapsed_ms} ms · Child-process CPU time {job.receipt.child_cpu_ms} ms.</p>
      <p>Storage measurement {job.receipt.storage_bytes === null ? 'unavailable; unresolved storage is retained conservatively' : job.receipt.storage_bytes + ' bytes'}. These receipts do not report physical GPU utilization.</p>
      <p>Training manifest {job.receipt.training_manifest_sha256 ?? 'no successful training manifest'}</p>
      <ul>{job.receipt.checkpoints.map((checkpoint) => <li key={checkpoint.epoch}>Epoch {checkpoint.epoch} · {checkpoint.steps} steps · Manifest {checkpoint.manifest_sha256} · Resume state {checkpoint.resumable ? 'retained' : 'not retained'}</li>)}</ul>
    </> : <p>No retained authenticated completion receipt is available. Progress or success must not be inferred from a reservation.</p>}
    <details><summary>Compute allocation intervals</summary>
      {!job.compute_intervals.length && <p>No allocation interval reported.</p>}
      {job.compute_intervals.map((interval) => <p key={interval.fence}>Fence {interval.fence} · {interval.device_class}<br />Started {interval.started} · Reserved until {interval.reserved_until}<br />Closed {interval.closed ?? 'not confirmed'} · Outcome {interval.outcome ?? 'unsettled'}<br />Reserved time ceiling {interval.reserved_time_ms === null ? 'not reported' : interval.reserved_time_ms + ' ms'}</p>)}
    </details>
  </>;
}
