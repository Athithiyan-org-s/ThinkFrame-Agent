import { z } from 'zod';
import { captionCue, captionDigest, captionExport, captionGeneration, captionView, captionLimits, legacyCaptionLimits } from './caption-contracts';

const scope = { workspace_id: z.string().uuid(), actor_id: z.string().uuid(), job_id: z.string().uuid() };
const version = z.number().int().min(0).max(63);
export const captionRegenerationCommand = z.object({
  workspace_id: z.string().uuid(), operation: z.literal('caption_regeneration'), job_id: z.string().uuid(),
  action: z.enum(['candidates', 'review', 'adopt']), candidate_job_id: z.string().uuid().optional(), request_id: z.string().uuid().optional(),
  expected_version: version.optional(), expected_sha256: captionDigest.optional(), decision_digest: captionDigest.optional(),
  consent: z.boolean().default(false),
}).strict();
export const captionRegenerationCandidates = z.object({
  ...scope, source_object: z.string().uuid(), source_version: z.string().min(1).max(256).regex(/^[\x20-\x7e]+$/),
  source_token: captionDigest, source_sha256: captionDigest, generated_sha256: captionDigest,
  version: z.number().int().min(0).max(64), head_revision: version, head_sha256: captionDigest,
  limits: captionLimits.default(legacyCaptionLimits), expires_at: z.string().datetime({ offset: true }), candidates: z.array(captionGeneration).max(20),
}).strict().refine((view) => view.head_revision <= view.version && new Set(view.candidates.map((candidate) => candidate.job_id)).size === view.candidates.length &&
  view.candidates.every((candidate) => candidate.bytes <= view.limits.max_bytes && candidate.job_id !== view.job_id && candidate.source_object === view.source_object &&
    candidate.source_version === view.source_version && candidate.source_token === view.source_token && candidate.source_sha256 === view.source_sha256));
export const captionRegenerationReview = z.object({
  ...scope, request_id: z.string().uuid(), expected_version: version, expected_head_revision: version, expected_sha256: captionDigest,
  generated_sha256: captionDigest, expires_at: z.string().datetime({ offset: true }), candidate: captionGeneration,
  limits: captionLimits.default(legacyCaptionLimits), cues: z.array(captionCue).min(1).max(2048), preview: captionExport, decision_digest: captionDigest,
}).strict().refine((value) => value.cues.length <= value.limits.max_cues && value.preview.bytes <= value.limits.max_bytes && value.candidate.bytes <= value.limits.max_bytes && value.expected_head_revision <= value.expected_version && value.candidate.job_id !== value.job_id &&
  value.request_id !== value.job_id && value.request_id !== value.candidate.job_id && Date.parse(value.expires_at) <= Date.parse(value.candidate.expires_at) &&
  value.preview.filename === `thinkframe-captions-${value.candidate.job_id}-r0.${value.candidate.format}` && value.preview.format === value.candidate.format &&
  value.preview.sha256 === value.candidate.sha256 && value.preview.bytes === value.candidate.bytes &&
  value.cues.every((cue, index) => cue.ordinal === index + 1 && cue.end_ms <= value.limits.duration_ms && (index === 0 || cue.start_ms >= value.cues[index - 1].end_ms)));
export const captionRegenerationAdoption = z.object({
  ...scope, adoption: z.object({
    request_id: z.string().uuid(), decision_digest: captionDigest, candidate_job_id: z.string().uuid(), revision: z.number().int().min(1).max(63),
    sha256: captionDigest, created_at: z.string().datetime({ offset: true }), available: z.boolean(),
  }).strict(), captions: captionView,
}).strict().refine((value) => {
  const retained = value.captions.history.find((row) => row.revision === value.adoption.revision);
  return value.captions.workspace_id === value.workspace_id && value.captions.actor_id === value.actor_id && value.captions.job_id === value.job_id &&
    value.adoption.available === !!retained?.available && (!retained || retained.origin === 'generated' &&
      retained.sha256 === value.adoption.sha256 && retained.generation?.job_id === value.adoption.candidate_job_id);
});
export type CaptionRegenerationCandidates = z.infer<typeof captionRegenerationCandidates>;
export type CaptionRegenerationReview = z.infer<typeof captionRegenerationReview>;
export type CaptionRegenerationAdoption = z.infer<typeof captionRegenerationAdoption>;
