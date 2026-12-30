import { z } from 'zod';

export const captionDigest = z.string().regex(/^[a-f0-9]{64}$/);
export const captionLanguage = z.string().max(35).regex(/^[A-Za-z]{2,8}(?:-[A-Za-z0-9]{1,8}){0,3}$/);
const timestamp = z.string().datetime({ offset: true });
export const captionLimits = z.object({
  version: z.union([z.literal(1), z.literal(2)]), max_cues: z.number().int(),
  max_bytes: z.number().int(), duration_ms: z.number().int().min(1).max(600000),
}).strict().refine((value) => value.version === 1
  ? value.max_cues === 128 && value.max_bytes === 16384 && value.duration_ms <= 120000
  : value.max_cues === 2048 && value.max_bytes === 262144 && value.duration_ms >= 20000);
export const legacyCaptionLimits = { version: 1 as const, max_cues: 128, max_bytes: 16384, duration_ms: 120000 };
export function sameCaptionLimits(left: z.infer<typeof captionLimits>, right: z.infer<typeof captionLimits>) {
  return left.version === right.version && left.max_cues === right.max_cues && left.max_bytes === right.max_bytes && left.duration_ms === right.duration_ms;
}
export const captionGeneration = z.object({
  job_id: z.string().uuid(), source_object: z.string().uuid(),
  source_version: z.string().min(1).max(256).regex(/^[\x20-\x7e]+$/),
  source_token: captionDigest, source_sha256: captionDigest, sha256: captionDigest, receipt_digest: captionDigest,
  model: z.string().regex(/^[A-Za-z0-9][A-Za-z0-9._/-]{0,95}$/),
  model_revision: z.string().regex(/^[A-Za-z0-9._-]{1,80}$/), model_digest: captionDigest,
  device: z.string().regex(/^(cpu|GPU-[a-f0-9-]{36})$/), format: z.enum(['srt', 'vtt']),
  bytes: z.number().int().min(44).max(262144), language: captionLanguage.nullable(),
  created_at: timestamp, expires_at: timestamp,
}).strict().refine((value) => Date.parse(value.expires_at) > Date.parse(value.created_at));
export type CaptionGeneration = z.infer<typeof captionGeneration>;

const revision = z.object({
  revision: z.number().int().min(0).max(64), sha256: captionDigest,
  mime: z.enum(['application/x-subrip', 'text/vtt']), bytes: z.number().int().min(0).max(262144),
  origin: z.enum(['generated', 'user_edited']), language: captionLanguage.nullable(),
  language_origin: z.enum(['model_reported', 'user_supplied', 'unspecified']), created_at: timestamp,
  timing_revision: z.number().int().min(0).max(63), generation: captionGeneration.nullable(),
  available: z.boolean(), erased_at: timestamp.nullable(),
}).strict();
function provenance(value: z.infer<typeof revision>) {
  if (value.language_origin !== (value.language ? value.origin === 'generated' ? 'model_reported' : 'user_supplied' : 'unspecified') ||
      value.available !== (value.erased_at === null) || (value.available ? value.bytes < 44 : value.bytes !== 0)) return false;
  if (value.revision === 0) return value.origin === 'generated' && value.timing_revision === 0 && value.generation === null && value.available;
  if (value.origin === 'generated') return value.timing_revision === value.revision && !!value.generation &&
    value.sha256 === value.generation.sha256 && value.mime === (value.generation.format === 'srt' ? 'application/x-subrip' : 'text/vtt') &&
    value.language === value.generation.language && (!value.available || value.bytes === value.generation.bytes);
  return value.timing_revision === 0 ? value.generation === null : value.timing_revision < value.revision && value.generation !== null;
}
export const captionRevision = revision.refine(provenance);
export const captionCue = z.object({
  ordinal: z.number().int().min(1).max(2048), start_ms: z.number().int().min(0).max(599999),
  end_ms: z.number().int().min(1).max(600000),
  text: z.string().min(1).max(384).refine((text) => new TextEncoder().encode(text).length <= 384),
}).strict().refine((cue) => cue.end_ms > cue.start_ms);
export const captionSelected = revision.extend({ cues: z.array(captionCue).min(1).max(2048) }).strict()
  .refine((value) => provenance(value) && value.available && value.cues.every((cue, index) =>
    cue.ordinal === index + 1 && (index === 0 || cue.start_ms >= value.cues[index - 1].end_ms)));
export const captionExport = z.object({
  format: z.enum(['srt', 'vtt']), mime: z.enum(['application/x-subrip', 'text/vtt']),
  bytes: z.number().int().min(44).max(262144), sha256: captionDigest, data: z.string().min(4).max(349528),
  filename: z.string().regex(/^thinkframe-captions-[a-f0-9-]{36}-r[0-9]{1,2}\.(srt|vtt)$/),
}).strict().refine((value) => value.mime === (value.format === 'srt' ? 'application/x-subrip' : 'text/vtt'));
export const captionView = z.object({
  workspace_id: z.string().uuid(), actor_id: z.string().uuid(), job_id: z.string().uuid(),
  source_token: captionDigest, source_sha256: captionDigest, generated_sha256: captionDigest, expires_at: timestamp,
  version: z.number().int().min(0).max(64), head_revision: z.number().int().min(0).max(64), head_sha256: captionDigest,
  limits: captionLimits.default(legacyCaptionLimits),
  history: z.array(captionRevision).min(1).max(65), selected: captionSelected.nullable(), export: captionExport.nullable(),
}).strict().refine((view) => {
  const first = view.history[0], last = view.history.at(-1), selected = view.selected;
  return view.history.every((item) => item.bytes <= view.limits.max_bytes &&
      (!item.generation || item.generation.bytes <= view.limits.max_bytes)) &&
    (!selected || selected.cues.length <= view.limits.max_cues && selected.cues.every((cue) => cue.end_ms <= view.limits.duration_ms)) &&
    (!view.export || view.export.bytes <= view.limits.max_bytes) &&
    view.head_revision <= view.version && first.revision === 0 && first.sha256 === view.generated_sha256 &&
    last?.revision === view.head_revision && last.sha256 === view.head_sha256 &&
    view.history.every((item, index) => item.revision <= view.version && (index === 0 || item.revision > view.history[index - 1].revision) &&
      (!item.generation || item.generation.job_id !== view.job_id && item.generation.source_token === view.source_token && item.generation.source_sha256 === view.source_sha256)) &&
    ((!selected && !view.export) || (!!selected && !!view.export &&
      view.history.some((item) => item.revision === selected.revision && item.sha256 === selected.sha256 && item.mime === selected.mime &&
        item.bytes === selected.bytes && item.origin === selected.origin && item.language === selected.language && item.language_origin === selected.language_origin &&
        item.timing_revision === selected.timing_revision && item.available === selected.available && item.erased_at === selected.erased_at &&
        item.created_at === selected.created_at && JSON.stringify(item.generation) === JSON.stringify(selected.generation)) &&
      view.export.filename === `thinkframe-captions-${view.job_id}-r${selected.revision}.${view.export.format}`));
});
export type CaptionView = z.infer<typeof captionView>;
export type CaptionCue = z.infer<typeof captionCue>;

export function captionOrigin(revision: { revision: number; origin: string }) {
  return revision.origin === 'user_edited' ? 'User-edited text' : revision.revision === 0 ? 'Generated original' : 'Adopted generated track';
}

export async function verifiedCaptionBytes(artifact: z.infer<typeof captionExport>) {
  const bytes = Uint8Array.from(atob(artifact.data), (value) => value.charCodeAt(0));
  const digest = Array.from(new Uint8Array(await crypto.subtle.digest('SHA-256', bytes)), (value) => value.toString(16).padStart(2, '0')).join('');
  let binary = '';
  for (let offset = 0; offset < bytes.length; offset += 8192) binary += String.fromCharCode(...bytes.subarray(offset, offset + 8192));
  if (bytes.length !== artifact.bytes || digest !== artifact.sha256 || btoa(binary) !== artifact.data) throw Error('Caption receipt changed');
  return bytes;
}
