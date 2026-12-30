import { hasNoAsciiControls } from './text-controls';
import { z } from 'zod';

const sha = z.string().regex(/^[a-f0-9]{64}$/);
const id = z.string().uuid();
const timestamp = z.string().datetime({ offset: true });
const safe = z.number().int().min(0).max(Number.MAX_SAFE_INTEGER);
const fence = safe.min(1);
const device = z.string().regex(/^(cpu|GPU-[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12})$/)
  .refine((value) => value !== 'GPU-00000000-0000-0000-0000-000000000000');
const action = z.enum(['list', 'review', 'submit', 'read', 'cancel', 'erase']);
export const trainingCommand = z.object({
  workspace_id: id, action, id: id.optional(), profile_sha256: sha.optional(), decision_digest: sha.optional(), consent: z.boolean().default(false),
}).strict().refine((value) => (value.action !== 'list') === (value.id !== undefined) &&
  ['review', 'submit'].includes(value.action) === (value.profile_sha256 !== undefined) &&
  (value.action === 'submit') === (value.decision_digest !== undefined) &&
  value.consent === ['submit', 'erase'].includes(value.action));
export type TrainingCommand = z.infer<typeof trainingCommand>;

export const trainingProfile = z.object({
  schema: z.literal('thinkframe.training-profile.v1'), id, workspace_id: id, actor_id: id,
  model_id: z.string().min(1).max(96).regex(/^[A-Za-z0-9][A-Za-z0-9._/-]*$/),
  model_revision: z.string().min(1).max(80).regex(/^[A-Za-z0-9._-]+$/),
  model_manifest_sha256: sha, dataset_sha256: sha, dataset_manifest_sha256: sha, resume_manifest_sha256: sha.nullable(),
  mode: z.enum(['classification', 'causal-lm']), labels: z.number().int().min(2).max(32),
  epochs: z.number().int().min(1).max(3), batch_size: z.number().int().min(1).max(8),
  max_steps: z.number().int().min(1).max(15000), max_seconds: z.number().int().min(30).max(7200),
  last_blocks: z.number().int().min(1).max(8).nullable(), save_resume_state: z.boolean(), device,
  memory_mib: z.number().int().min(512).max(32768), storage_bytes: z.number().int().min(1048576).max(34359738368),
  retention_hours: z.number().int().min(24).max(168),
  runtime: z.object({ torch: z.enum(['2.9.1', '2.9.1+cpu', '2.9.1+cu128']), transformers: z.literal('4.57.1'), safetensors: z.literal('0.6.2') }).strict(),
  expires_at: z.string().regex(/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$/).refine((value) => Number.isFinite(Date.parse(value))),
  review_reference: z.string().min(1).max(200).refine(hasNoAsciiControls), approved_for_training: z.literal(true),
}).strict();
export type TrainingProfile = z.infer<typeof trainingProfile>;
const trainingRoute = z.object({
  mode: z.literal('training'), profile_sha256: sha, registry_sha256: sha, artifact_digest: sha, device, workspace_id: id, actor_id: id,
}).strict();
export const trainingReview = z.object({
  schema: z.literal('thinkframe.training-review.v1'), job_id: id, workspace_id: id, actor_id: id,
  profile_sha256: sha, registry_sha256: sha, profile: trainingProfile, route: trainingRoute,
  policy_revision: z.number().int().min(1).max(2147483647).nullable(), execution_authorized: z.literal(false), decision_digest: sha,
}).strict();
export type TrainingReview = z.infer<typeof trainingReview>;
const checkpoint = z.object({ epoch: z.number().int().min(1).max(3), steps: z.number().int().min(1).max(15000), manifest_sha256: sha, resumable: z.boolean() }).strict();
const receipt = z.object({
  schema: z.literal('thinkframe.training-receipt.v1'), job_id: id, fence, workspace_id: id, actor_id: id,
  profile_sha256: sha, registry_sha256: sha, device,
  outcome: z.enum(['succeeded', 'failed', 'interrupted', 'cancelled', 'storage_limit', 'deadline_exceeded', 'not_started']),
  started_at: timestamp, finished_at: timestamp, elapsed_ms: z.number().int().min(0).max(7260000),
  child_cpu_ms: z.number().int().min(0).max(58080000), storage_bytes: z.number().int().min(0).max(34376515584).nullable(),
  process_reaped: z.literal(true), training_manifest_sha256: sha.nullable(), checkpoints: z.array(checkpoint).max(3), activated: z.literal(false),
}).strict().refine((value) => Date.parse(value.finished_at) >= Date.parse(value.started_at) &&
  (value.outcome === 'succeeded') === (value.training_manifest_sha256 !== null) &&
  (value.outcome !== 'succeeded' || value.storage_bytes !== null) && new Set(value.checkpoints.map((item) => item.epoch)).size === value.checkpoints.length);
const interval = z.object({
  fence, device_class: z.enum(['cpu', 'cuda']), started: timestamp, reserved_until: timestamp, closed: timestamp.nullable(),
  outcome: z.enum(['interrupted', 'succeeded', 'failed', 'cancelled', 'reconciliation_required']).nullable(), reserved_time_ms: safe.nullable(),
}).strict();
export const trainingJob = z.object({
  platform_review:z.enum(['awaiting_review','approved','paused','expired','dispatched','closed']).optional(),
  id, workspace_id: id, actor_id: id, state: z.enum(['queued', 'running', 'succeeded', 'failed', 'cancelled', 'reconciliation_required']),
  attempt: z.number().int().min(0).max(2), fence: safe, dispatch_fence: fence.nullable(), created_at: timestamp, deadline: timestamp,
  cancel_requested: z.boolean(), error_code: z.string().regex(/^[A-Z][A-Z0-9_]{0,63}$/).nullable(),
  profile_sha256: sha, registry_sha256: sha, profile: trainingProfile.nullable(), receipt: receipt.nullable(), receipt_digest: sha.nullable(),
  retained_until: timestamp, erase_requested_at: timestamp.nullable(), erased_at: timestamp.nullable(), release_unconfirmed: z.boolean(),
  activated: z.literal(false), compute_intervals: z.array(interval).max(2),
}).strict();
export type TrainingJob = z.infer<typeof trainingJob>;
const offer = z.object({ profile: trainingProfile, profile_sha256: sha, registry_sha256: sha, observed_at: timestamp,
  capacity_available: z.boolean(), execution_authorized: z.literal(false) }).strict();
export const trainingReport = z.object({
  schema: z.literal('thinkframe.training.v1'), workspace_id: id, actor_id: id, action, command_id: id.nullable(),
  profile_sha256: sha.nullable(), decision_digest: sha.nullable(), reused: z.boolean(), review: trainingReview.nullable(),
  profiles: z.array(offer).max(16), jobs: z.array(trainingJob).max(30), activated: z.literal(false),
  policy_mapping: z.tuple([z.literal('local_inference'), z.literal('cpu_compute_or_gpu_compute'), z.literal('workspace_job_and_time_limits')]),
}).strict();
export type TrainingReport = z.infer<typeof trainingReport>;

function canonical(value: unknown): string {
  if (value === null || typeof value === 'string' || typeof value === 'boolean' || typeof value === 'number') return JSON.stringify(value);
  if (Array.isArray(value)) return '[' + value.map(canonical).join(',') + ']';
  if (typeof value !== 'object') throw Error('Invalid training contract');
  return '{' + Object.entries(value).sort(([left], [right]) => left < right ? -1 : left > right ? 1 : 0)
    .map(([key, item]) => JSON.stringify(key) + ':' + canonical(item)).join(',') + '}';
}
async function fingerprint(value: unknown) {
  const bytes = new TextEncoder().encode(canonical(value));
  return Array.from(new Uint8Array(await crypto.subtle.digest('SHA-256', bytes)), (value) => value.toString(16).padStart(2, '0')).join('');
}

export async function confirmedTraining(raw: unknown, workspaceId: string, actorId: string, command: TrainingCommand): Promise<TrainingReport> {
  const report = trainingReport.parse(raw), body = trainingCommand.parse(command);
  const scope = (value: { workspace_id: string; actor_id: string }) => value.workspace_id === workspaceId && value.actor_id === actorId;
  if (!scope(report) || body.workspace_id.toLowerCase() !== workspaceId || report.action !== body.action || report.command_id !== (body.id?.toLowerCase() ?? null) ||
    report.profile_sha256 !== (body.profile_sha256 ?? null) || report.decision_digest !== (body.decision_digest ?? null) || report.reused && body.action !== 'submit' ||
    new Set(report.profiles.map((item) => item.profile_sha256)).size !== report.profiles.length ||
    new Set(report.profiles.map((item) => item.profile.id)).size !== report.profiles.length || new Set(report.jobs.map((job) => job.id)).size !== report.jobs.length) throw Error('Training response changed scope');
  async function registered(profile: TrainingProfile, digest: string) {
    if (!scope(profile) || await fingerprint(profile) !== digest) throw Error('Registered training profile changed');
  }
  for (const entry of report.profiles) {
    await registered(entry.profile, entry.profile_sha256);
    if (Date.parse(entry.profile.expires_at) <= Date.parse(entry.observed_at)) throw Error('Expired training offer');
  }
  for (const job of report.jobs) {
    if (!scope(job) || Date.parse(job.deadline) < Date.parse(job.created_at) || Date.parse(job.retained_until) < Date.parse(job.deadline) ||
      job.dispatch_fence !== null && job.dispatch_fence !== job.fence || job.release_unconfirmed && (job.dispatch_fence === null || job.receipt !== null) ||
      job.state === 'queued' && job.dispatch_fence !== null || job.erased_at !== null && (job.erase_requested_at === null || job.profile !== null || job.receipt !== null) ||
      new Set(job.compute_intervals.map((item) => item.fence)).size !== job.compute_intervals.length) throw Error('Training lifecycle binding changed');
    if (job.profile) await registered(job.profile, job.profile_sha256);
    for (const allocation of job.compute_intervals) {
      if (allocation.fence > job.fence || Date.parse(allocation.started) < Date.parse(job.created_at) || Date.parse(allocation.reserved_until) < Date.parse(allocation.started) ||
        allocation.closed !== null && (Date.parse(allocation.closed) < Date.parse(allocation.started) || Date.parse(allocation.closed) > Date.parse(allocation.reserved_until)) ||
        job.profile && allocation.device_class !== (job.profile.device === 'cpu' ? 'cpu' : 'cuda')) throw Error('Training allocation interval changed');
    }
    if (job.receipt) {
      const evidence = job.receipt, profile = job.profile;
      if (!profile || !scope(evidence) || job.release_unconfirmed || ['queued', 'running', 'reconciliation_required'].includes(job.state) ||
        evidence.job_id !== job.id || evidence.fence !== job.dispatch_fence || evidence.profile_sha256 !== job.profile_sha256 ||
        evidence.registry_sha256 !== job.registry_sha256 || evidence.device !== profile.device || await fingerprint(evidence) !== job.receipt_digest ||
        job.state === 'succeeded' && evidence.outcome !== 'succeeded' || evidence.outcome === 'succeeded' &&
          (evidence.storage_bytes === null || evidence.storage_bytes > profile.storage_bytes || Date.parse(evidence.finished_at) > Date.parse(job.deadline)) ||
        evidence.checkpoints.some((item) => item.epoch > profile.epochs || item.steps > profile.max_steps)) throw Error('Training receipt changed fence');
    }
  }
  const review = report.review;
  if (review) {
    await registered(review.profile, review.profile_sha256);
    const { decision_digest, ...contract } = review;
    if (!['review', 'submit'].includes(body.action) || !scope(review) || review.job_id !== body.id?.toLowerCase() || review.profile_sha256 !== body.profile_sha256 ||
      !scope(review.route) || review.route.profile_sha256 !== review.profile_sha256 || review.route.registry_sha256 !== review.registry_sha256 ||
      review.route.artifact_digest !== review.profile.model_manifest_sha256 || review.route.device !== review.profile.device ||
      await fingerprint(contract) !== decision_digest || body.action === 'submit' && decision_digest !== body.decision_digest) throw Error('Exact training review changed');
  } else if (body.action === 'review') throw Error('Missing exact training review');
  if (['submit', 'read', 'cancel', 'erase'].includes(body.action) && (report.jobs.length !== 1 || report.jobs[0].id !== body.id?.toLowerCase())) throw Error('Training request returned another job');
  if (body.action === 'submit' && (report.jobs[0].profile_sha256 !== body.profile_sha256 || review && report.jobs[0].registry_sha256 !== review.registry_sha256)) throw Error('Training admission changed');
  return report;
}
