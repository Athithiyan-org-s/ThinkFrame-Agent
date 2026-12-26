import { z } from 'zod';
import { mediaChunkAttempt } from './longform-media';

const sha = z.string().regex(/^[a-f0-9]{64}$/);
const summary = z.object({ frame_count: z.number().int().min(0).max(6),
  first_pts_ms: z.number().int().min(0).max(119999).nullable(), last_pts_ms: z.number().int().min(0).max(119999).nullable(),
  audio_state: z.enum(['timed', 'empty', 'short', 'untranscribed']), audio_sample_count: z.number().int().min(0).max(320000),
  audio_start_sample: z.number().int().min(0).max(1919999).nullable(), audio_end_sample: z.number().int().min(1).max(1920000).nullable(),
  cue_count: z.number().int().min(0).max(128), complete: z.boolean(),
}).strict().refine((value) => (value.frame_count === 0 ? value.first_pts_ms === null && value.last_pts_ms === null :
  value.first_pts_ms !== null && value.last_pts_ms !== null && value.last_pts_ms - value.first_pts_ms >= (value.frame_count - 1) * 4000) &&
  value.complete === ['timed', 'empty'].includes(value.audio_state) &&
  (value.audio_state === 'empty' ? value.audio_sample_count === 0 && value.audio_start_sample === null && value.audio_end_sample === null && value.cue_count === 0 :
    value.audio_start_sample !== null && value.audio_end_sample !== null && value.audio_sample_count > 0 && value.audio_end_sample - value.audio_start_sample === value.audio_sample_count) &&
  (value.audio_state === 'timed' ? value.audio_sample_count >= 4000 && value.cue_count > 0 : value.cue_count === 0) &&
  (value.audio_state !== 'short' || value.audio_sample_count < 4000) &&
  (value.audio_state !== 'untranscribed' || value.audio_sample_count >= 4000));
const interval = z.object({ ordinal: z.number().int().min(1).max(6), start_ms: z.number().int().min(0).max(100000),
  end_ms: z.number().int().min(20000).max(120000), state: z.enum(['pending', 'running', 'completed', 'interrupted', 'exhausted']),
  attempts: z.array(mediaChunkAttempt).max(1), evidence: summary.nullable(),
}).strict().refine((value) => value.start_ms === (value.ordinal - 1) * 20000 && value.end_ms === value.ordinal * 20000 &&
  value.attempts.every((attempt) => attempt.attempt === 1) &&
  (value.state === 'completed') === value.attempts.some((attempt) => attempt.state === 'published') &&
  (value.evidence !== null) === value.attempts.some((attempt) => attempt.state === 'published') &&
  (!value.evidence || ((value.evidence.first_pts_ms === null || value.evidence.first_pts_ms >= value.start_ms) &&
    (value.evidence.last_pts_ms === null || value.evidence.last_pts_ms < value.end_ms) &&
    (value.evidence.audio_start_sample === null || value.evidence.audio_start_sample * 1000 >= value.start_ms * 16000) &&
    (value.evidence.audio_end_sample === null || value.evidence.audio_end_sample * 1000 <= value.end_ms * 16000))));
export const videoIntervalView = z.object({ workspace_id: z.string().uuid(), actor_id: z.string().uuid(), job_id: z.string().uuid(), root_id: z.string().uuid(),
  graph_node: z.string().regex(/^[a-z][a-z0-9_-]{0,15}$/), graph_digest: sha, source_token: sha, source_sha256: sha,
  source_current: z.boolean(), state: z.enum(['queued', 'running', 'succeeded', 'failed', 'cancelled', 'reconciliation_required']),
  coverage: z.literal('bounded_source_pts_window'), understanding: z.literal('sampled_frames_with_ctc_audio'),
  full_source_duration_known: z.literal(false), continuous_comprehension: z.literal(false), window_start_ms: z.literal(0),
  window_end_ms: z.literal(120000), interval_ms: z.literal(20000), interval_count: z.literal(6),
  completed_count: z.number().int().min(0).max(6), expires_at: z.string().datetime({ offset: true }), intervals: z.array(interval).length(6),
  export: z.object({ ordinal: z.number().int().min(1).max(6), checkpoint_sha256: sha, source_token: sha, source_sha256: sha,
    mime: z.literal('text/plain'), bytes: z.number().int().min(44).max(8192), sha256: sha, data: z.string().max(10924),
    filename: z.string().regex(/^thinkframe-video-part-[0-9a-f-]{36}-[1-6]\.txt$/) }).strict().nullable(),
}).strict().refine((value) => value.intervals.every((entry, index) => entry.ordinal === index + 1) &&
  value.completed_count === value.intervals.filter((entry) => entry.state === 'completed').length &&
  (value.state !== 'succeeded' || (value.completed_count === 6 && value.intervals.every((entry) => entry.evidence?.complete))) &&
  (!value.export || (value.source_current && value.export.source_token === value.source_token && value.export.source_sha256 === value.source_sha256 &&
    value.export.checkpoint_sha256 === value.export.sha256 && value.export.filename === `thinkframe-video-part-${value.job_id}-${value.export.ordinal}.txt` &&
    value.intervals[value.export.ordinal - 1].attempts.some((attempt) => attempt.state === 'published' && attempt.sha256 === value.export!.checkpoint_sha256))));
export type VideoIntervalView = z.infer<typeof videoIntervalView>;
export function sameVideoIntervalSource(previous: VideoIntervalView, current: VideoIntervalView) {
  return (['workspace_id', 'actor_id', 'job_id', 'root_id', 'graph_node', 'graph_digest', 'source_token', 'source_sha256', 'expires_at'] as const)
    .every((key) => previous[key] === current[key]) && previous.intervals.every((entry, index) => entry.ordinal === current.intervals[index]?.ordinal &&
      entry.start_ms === current.intervals[index]?.start_ms && entry.end_ms === current.intervals[index]?.end_ms);
}
