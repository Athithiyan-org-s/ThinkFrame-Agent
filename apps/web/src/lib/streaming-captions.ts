import { z } from 'zod';
import { mediaChunkAttempt } from './longform-media';

const digest = z.string().regex(/^[a-f0-9]{64}$/);
const timestamp = z.string().datetime({ offset: true });
const attempt = mediaChunkAttempt.refine((value) => value.attempt === 1 && (value.elapsed_ms === null || value.elapsed_ms <= 100000));
const chunk = z.object({
  ordinal: z.number().int().min(1).max(30), start_sample: z.number().int().min(0).max(28800000),
  end_sample: z.number().int().min(1).max(28800000), input_bytes: z.number().int().min(44).max(4194304),
  input_sha256: digest, state: z.enum(['pending', 'running', 'completed', 'interrupted', 'exhausted']),
  attempts: z.array(attempt).max(1),
}).strict().refine((value) => value.start_sample < value.end_sample &&
  (value.state === 'completed') === (value.attempts.length === 1 && value.attempts[0].state === 'published'));
export const streamingCaptionView = z.object({
  schema: z.literal('thinkframe.streaming-captions.v2'),
  workspace_id: z.string().uuid(), actor_id: z.string().uuid(), job_id: z.string().uuid(), root_id: z.string().uuid(),
  graph_node: z.string().regex(/^[a-z][a-z0-9_-]{0,15}$/), graph_digest: digest, grant_digest: digest,
  source_token: digest, source_sha256: digest, source_current: z.boolean(),
  state: z.enum(['queued', 'running', 'succeeded', 'failed', 'cancelled', 'reconciliation_required']),
  origin: z.literal('generated'), timing: z.literal('ctc_source_sample_offsets'),
  source_bytes: z.number().int().min(44).max(33554432), sample_rate: z.number().int().min(8000).max(48000),
  channels: z.union([z.literal(1), z.literal(2)]), sample_width: z.union([z.literal(1), z.literal(2), z.literal(3), z.literal(4)]),
  frame_count: z.number().int().min(160001).max(28800000), duration_ms: z.number().int().min(20000).max(600000),
  chunk_count: z.number().int().min(2).max(30), completed_count: z.number().int().min(0).max(30),
  completion_seconds: z.number().int().min(60).max(3060), deadline: timestamp, expires_at: timestamp,
  chunks: z.array(chunk).min(2).max(30),
  export: z.object({
    ordinal: z.number().int().min(1).max(30), checkpoint_sha256: digest, source_token: digest, source_sha256: digest,
    format: z.enum(['srt', 'vtt']), mime: z.enum(['application/x-subrip', 'text/vtt']),
    bytes: z.number().int().min(44).max(16384), sha256: digest, data: z.string().max(21848),
    filename: z.string().regex(/^thinkframe-caption-part-[0-9a-f-]{36}-[0-9]{1,2}\.(srt|vtt)$/),
  }).strict().nullable(),
}).strict().refine((view) => {
  const maximum = Math.min(20 * view.sample_rate, Math.floor((4194304 - 44) / (view.channels * view.sample_width)));
  return Date.parse(view.deadline) <= Date.parse(view.expires_at) &&
    view.duration_ms === Math.floor(view.frame_count * 1000 / view.sample_rate) &&
    view.frame_count > 20 * view.sample_rate && view.frame_count <= 600 * view.sample_rate &&
    view.chunk_count === Math.ceil(view.frame_count / maximum) && view.chunks.length === view.chunk_count &&
    view.completion_seconds >= view.chunk_count * 100 + 60 &&
    view.completed_count === view.chunks.filter((item) => item.state === 'completed').length &&
    (view.state !== 'succeeded' || view.completed_count === view.chunk_count) &&
    view.chunks.every((item, index) => {
      const frames = item.end_sample - item.start_sample, size = frames * view.channels * view.sample_width;
      return item.ordinal === index + 1 && item.start_sample === Math.floor(index * view.frame_count / view.chunk_count) &&
        item.end_sample === Math.floor((index + 1) * view.frame_count / view.chunk_count) && frames <= maximum &&
        item.input_bytes === 44 + size + (size % 2);
    }) && (!view.export || (view.source_current && view.export.ordinal <= view.chunk_count &&
      view.export.source_token === view.source_token && view.export.source_sha256 === view.source_sha256 &&
      view.export.mime === (view.export.format === 'srt' ? 'application/x-subrip' : 'text/vtt') &&
      view.export.filename === `thinkframe-caption-part-${view.job_id}-${view.export.ordinal}.${view.export.format}` &&
      view.chunks[view.export.ordinal - 1].attempts.some((item) => item.state === 'published' && item.sha256 === view.export!.checkpoint_sha256)));
});
export type StreamingCaptionView = z.infer<typeof streamingCaptionView>;
export function sameStreamingCaptionSource(previous: StreamingCaptionView, current: StreamingCaptionView): boolean {
  return ['schema', 'workspace_id', 'actor_id', 'job_id', 'root_id', 'graph_node', 'graph_digest', 'grant_digest',
    'source_token', 'source_sha256', 'source_bytes', 'sample_rate', 'channels', 'sample_width', 'frame_count',
    'duration_ms', 'chunk_count', 'completion_seconds', 'deadline', 'expires_at'].every((key) =>
      previous[key as keyof StreamingCaptionView] === current[key as keyof StreamingCaptionView]) &&
    previous.chunks.every((item, index) => item.ordinal === current.chunks[index]?.ordinal &&
      item.start_sample === current.chunks[index]?.start_sample && item.end_sample === current.chunks[index]?.end_sample &&
      item.input_bytes === current.chunks[index]?.input_bytes && item.input_sha256 === current.chunks[index]?.input_sha256);
}
