import { z } from 'zod';

const digest = z.string().regex(/^[a-f0-9]{64}$/);
export const mediaChunkAttempt = z.object({ id: z.string().uuid(), attempt: z.number().int().min(1).max(2),
  fence: z.number().int().min(1).max(Number.MAX_SAFE_INTEGER), state: z.enum(['started', 'published', 'interrupted']),
  started_at: z.string().datetime({ offset: true }), finished_at: z.string().datetime({ offset: true }).nullable(),
  elapsed_ms: z.number().int().min(0).max(300000).nullable(), sha256: digest.nullable(), bytes: z.number().int().min(44).max(16384).nullable(),
  process_release: z.enum(['confirmed', 'unconfirmed']).default('unconfirmed'),
}).strict().refine((item) => (item.state === 'published') === (item.sha256 !== null && item.bytes !== null) &&
  (item.sha256 === null) === (item.bytes === null) && (item.state !== 'published' ||
    (item.finished_at !== null && item.elapsed_ms !== null && item.process_release === 'confirmed')));
const chunk = z.object({ ordinal: z.number().int().min(1).max(6), start_sample: z.number().int().min(0).max(5760000),
  end_sample: z.number().int().min(1).max(5760000), input_sha256: digest,
  state: z.enum(['pending', 'running', 'completed', 'interrupted', 'exhausted']), attempts: z.array(mediaChunkAttempt).max(2),
}).strict().refine((item) => item.start_sample < item.end_sample && item.attempts.every((entry, index) => entry.attempt === index + 1) &&
  item.attempts.filter((entry) => entry.state === 'published').length <= 1 &&
  (item.state === 'completed') === item.attempts.some((entry) => entry.state === 'published'));
export const longformView = z.object({ workspace_id: z.string().uuid(), actor_id: z.string().uuid(), job_id: z.string().uuid(), root_id: z.string().uuid(),
  graph_node: z.string().regex(/^[a-z][a-z0-9_-]{0,15}$/), graph_digest: digest, source_token: digest, source_sha256: digest,
  source_current: z.boolean(), state: z.enum(['queued', 'running', 'succeeded', 'failed', 'cancelled', 'reconciliation_required']),
  origin: z.literal('generated'), timing: z.literal('ctc_source_sample_offsets'), sample_rate: z.number().int().min(8000).max(48000),
  frame_count: z.number().int().min(160001).max(5760000), duration_ms: z.number().int().min(20000).max(120000),
  chunk_count: z.number().int().min(2).max(6), completed_count: z.number().int().min(0).max(6),
  expires_at: z.string().datetime({ offset: true }), chunks: z.array(chunk).min(2).max(6),
  export: z.object({ ordinal: z.number().int().min(1).max(6), checkpoint_sha256: digest, source_token: digest, source_sha256: digest,
    format: z.enum(['srt', 'vtt']), mime: z.enum(['application/x-subrip', 'text/vtt']), bytes: z.number().int().min(44).max(16384),
    sha256: digest, data: z.string().max(21848), filename: z.string().regex(/^thinkframe-caption-part-[0-9a-f-]{36}-[1-6]\.(srt|vtt)$/),
  }).strict().nullable(),
}).strict().refine((view) => view.chunks.length === view.chunk_count && view.duration_ms === Math.floor(view.frame_count * 1000 / view.sample_rate) &&
  view.frame_count > 20 * view.sample_rate && view.frame_count <= 120 * view.sample_rate &&
  view.completed_count === view.chunks.filter((item) => item.state === 'completed').length &&
  (view.state !== 'succeeded' || view.completed_count === view.chunk_count) &&
  view.chunks.every((item, index) => item.ordinal === index + 1 && item.start_sample === Math.floor(index * view.frame_count / view.chunk_count) &&
    item.end_sample === Math.floor((index + 1) * view.frame_count / view.chunk_count) && item.end_sample - item.start_sample <= 20 * view.sample_rate) &&
  (!view.export || (view.source_current && view.export.ordinal <= view.chunk_count && view.export.source_token === view.source_token &&
    view.export.source_sha256 === view.source_sha256 && view.export.mime === (view.export.format === 'srt' ? 'application/x-subrip' : 'text/vtt') &&
    view.export.filename === `thinkframe-caption-part-${view.job_id}-${view.export.ordinal}.${view.export.format}` &&
    view.chunks[view.export.ordinal - 1].attempts.some((item) => item.state === 'published' && item.sha256 === view.export!.checkpoint_sha256))));
export type LongformView = z.infer<typeof longformView>;

export function sameLongformSource(previous: LongformView, current: LongformView): boolean {
  return ['workspace_id', 'actor_id', 'job_id', 'root_id', 'graph_node', 'graph_digest', 'source_token', 'source_sha256',
    'sample_rate', 'frame_count', 'chunk_count'].every((key) => previous[key as keyof LongformView] === current[key as keyof LongformView]) &&
    previous.chunks.every((item, index) => item.ordinal === current.chunks[index]?.ordinal && item.start_sample === current.chunks[index]?.start_sample &&
      item.end_sample === current.chunks[index]?.end_sample && item.input_sha256 === current.chunks[index]?.input_sha256);
}
