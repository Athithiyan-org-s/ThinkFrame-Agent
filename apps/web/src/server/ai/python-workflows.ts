import 'server-only';
import { z } from 'zod';
import { createHash } from 'node:crypto';
import { createSupabaseServerClient } from '@/server/supabase/server';
import { privateCoreOrigin } from '@/server/python-core';
import { configuredSameOrigin } from '@/server/request-origin';
import { boundedText } from '@/server/ai/python-offline';
import { longformView } from '@/lib/longform-media';
import { streamingCaptionView } from '@/lib/streaming-captions';
import { videoIntervalView } from '@/lib/video-intervals';
import { captionRegenerationCandidates, captionRegenerationReview, captionRegenerationAdoption } from '@/lib/caption-regeneration';
import {
  neuralView,
  captionView,
  rootResourceView,
  rootResourceFields,
  scheduleHistory,
  workflowProgress,
  speechHistory,
  renderHistory,
  mediaItems,
  workflowCommand,
  scheduleCommand,
  workflowRun,
  workflowSchedule,
  cancelStatus,
  workflowCatalog,
} from '@/lib/workflows';

export function workflowsAvailable() {
  return (
    process.env.THINKFRAME_WORKFLOWS_ENABLED === 'true' &&
    process.env.THINKFRAME_RUST_TOOLS_ENABLED === 'true'
  );
}
export function schedulesAvailable() {
  return (
    workflowsAvailable() &&
    process.env.THINKFRAME_WORKFLOW_SCHEDULES_ENABLED === 'true'
  );
}
function fail(status: number) {
  return Response.json(
    {
      error:
        'Workflow operation was not confirmed. Refresh history before retrying.',
    },
    {
      status: [400, 401, 403, 404, 409, 413, 422, 429, 502, 503].includes(
        status,
      )
        ? status
        : 503,
      headers: { 'Cache-Control': 'no-store' },
    },
  );
}
export async function workflowProxy(request: Request, schedules: boolean) {
  if (schedules && !schedulesAvailable())
    return fail(404);
  if (!configuredSameOrigin(request, process.env.NEXT_PUBLIC_APP_URL))
    return fail(403);
  if (
    request.headers
      .get('content-type')
      ?.split(';', 1)[0]
      .trim()
      .toLowerCase() !== 'application/json'
  )
    return fail(400);
  let command;
  try {
    const encoded = await boundedText(request, schedules ? 65536 : 1048576);
    const raw: unknown = JSON.parse(encoded);
    const captionAppend = !schedules && typeof raw === 'object' && raw !== null && !Array.isArray(raw) &&
      'operation' in raw && raw.operation === 'caption_revisions' && 'action' in raw && raw.action === 'append';
    if (!captionAppend && new TextEncoder().encode(encoded).length > 65536) return fail(413);
    const parsed = (schedules ? scheduleCommand : workflowCommand).safeParse(
      raw,
    );
    if (!parsed.success) return fail(400);
    command = parsed.data;
    if (!schedules && command.operation !== 'root_resources' && (['streaming_captions', 'video_intervals', 'longform_media', 'caption_revisions', 'caption_regeneration', 'neural_media', 'speech', 'media_list', 'media_reserve'].includes(command.operation)
      ? process.env.THINKFRAME_MEDIA_STORAGE_ENABLED !== 'true'
      : !workflowsAvailable())) return fail(404);
    if (command.operation === 'root_resources') {
      if (command.action === 'configure'
        ? !command.consent || command.expected_revision === undefined || command.expected_digest === undefined || command.limits === undefined
        : command.consent || command.expected_revision !== undefined || command.expected_digest !== undefined || command.limits !== undefined)
        return fail(400);
    }
    if ((command.operation === 'longform_media' || command.operation === 'streaming_captions') && ((command.action === 'export') !== (command.chunk !== undefined) ||
      (command.action === 'read' && command.format !== undefined))) return fail(400);
    if (command.operation === 'video_intervals' && (command.action === 'export') !== (command.interval !== undefined)) return fail(400);
    if (command.operation === 'caption_regeneration') {
      const review = command.action !== 'candidates';
      if ([command.candidate_job_id, command.request_id, command.expected_version, command.expected_sha256].some((value) => (value !== undefined) !== review) ||
        (command.decision_digest !== undefined) !== (command.action === 'adopt') || command.consent !== (command.action === 'adopt') ||
        review && (command.candidate_job_id === command.job_id || command.request_id === command.job_id || command.request_id === command.candidate_job_id)) return fail(400);
    }
    if (command.operation === 'caption_revisions') {
      const mutation = command.action === 'append' || command.action === 'erase';
      if ((command.consent === true) !== mutation ||
          mutation !== (command.expected_version !== undefined && command.expected_sha256 !== undefined) ||
          (command.action !== 'read' && command.revision !== undefined) ||
          (command.action === 'append' && (command.format === undefined || command.edits === undefined)) ||
          (command.action !== 'append' && (command.edits !== undefined || command.language !== undefined || command.expected_timing_revision !== undefined)) ||
          (['history', 'erase'].includes(command.action) && command.format !== undefined) ||
          (!mutation && (command.expected_version !== undefined || command.expected_sha256 !== undefined)))
        return fail(400);
    }
    if (
      command.operation === 'media_render' &&
      ((command.action === 'list') !== (command.id === undefined) ||
        (command.action === 'submit') !== (command.design !== undefined) ||
        (command.consent === true) !==
          ['submit', 'erase'].includes(command.action))
    )
      return fail(400);
  } catch {
    return fail(400);
  }
  try {
    const supabase = await createSupabaseServerClient();
    const {
      data: { user },
      error,
    } = await supabase.auth.getUser();
    if (error || !user?.email_confirmed_at) return fail(401);
    if ((['caption_regeneration', 'caption_revisions', 'streaming_captions'].includes(command.operation) ||
      command.operation === 'neural_media' && command.action !== 'list') &&
      request.headers.get('X-ThinkFrame-Actor') !== user.id) return fail(403);
    const {
      data: { session },
      error: sessionError,
    } = await supabase.auth.getSession();
    if (sessionError || !session || session.user.id !== user.id)
      return fail(401);
    const response = await fetch(
      new URL(
        schedules ? '/v1/workflow-schedules' : '/v1/workflows',
        privateCoreOrigin(process.env.PYTHON_CORE_URL ?? ''),
      ),
      {
        method: 'POST',
        headers: {
          Authorization: 'Bearer ' + session.access_token,
          'Content-Type': 'application/json',
        },
        body: JSON.stringify(command),
        cache: 'no-store',
        redirect: 'error',
        signal: AbortSignal.any([request.signal, AbortSignal.timeout(15000)]),
      },
    );
    if (!response.ok) {
      await response.body?.cancel();
      return fail(response.status);
    }
    if (response.status !== 200) return fail(502);
    const raw: unknown = JSON.parse(
      await boundedText(response, 2 * 1024 * 1024),
    );
    let data: unknown;
    const bound = (row: { workspace_id: string; actor_id: string }) =>
      row.workspace_id === command.workspace_id.toLowerCase() &&
      row.actor_id === user.id;
    if (command.operation === 'root_resources') {
      const view = rootResourceView.parse(raw);
      if (!bound(view) || view.root_id !== command.root_id.toLowerCase() ||
          (command.action === 'configure' && (view.budget_revision !== (command.expected_revision ?? -1) + 1 ||
            rootResourceFields.some((field) => view.limits.find((row) => row.resource === field.resource &&
              row.unit === (field.scale === 1000 ? 'milliseconds' : field.unit))?.ceiling !== (command.limits?.[field.key] ?? -1) * field.scale))))
        return fail(502);
      data = view;
    } else if (command.operation === 'history') {
      const history = scheduleHistory.parse(raw);
      if (
        !bound(history) ||
        history.id !== command.id.toLowerCase() ||
        history.before !== (command.before?.toLowerCase() ?? null)
      )
        return fail(502);
      data = history;
    } else if (command.operation === 'progress') {
      const progress = workflowProgress.parse(raw);
      if (!bound(progress) || progress.id !== command.id.toLowerCase())
        return fail(502);
      data = progress;
    } else if (command.operation === 'video_intervals') {
      const view = videoIntervalView.parse(raw);
      if (!bound(view) || view.job_id !== command.job_id.toLowerCase() ||
        (command.action === 'read' && view.export !== null) ||
        (command.action === 'export' && (!view.export || view.export.ordinal !== command.interval))) return fail(502);
      if (view.export) {
        const bytes = Buffer.from(view.export.data, 'base64');
        if (bytes.length !== view.export.bytes || bytes.toString('base64') !== view.export.data ||
          createHash('sha256').update(bytes).digest('hex') !== view.export.sha256 || view.export.sha256 !== view.export.checkpoint_sha256) return fail(502);
      }
      data = view;
    } else if (command.operation === 'longform_media' || command.operation === 'streaming_captions') {
      const view = (command.operation === 'streaming_captions' ? streamingCaptionView : longformView).parse(raw);
      if (!bound(view) || view.job_id !== command.job_id.toLowerCase() ||
        (command.action === 'read' && view.export !== null) ||
        (command.action === 'export' && (!view.export || view.export.ordinal !== command.chunk ||
          (command.format !== undefined && view.export.format !== command.format)))) return fail(502);
      if (view.export) {
        const bytes = Buffer.from(view.export.data, 'base64');
        if (bytes.length !== view.export.bytes || bytes.toString('base64') !== view.export.data ||
          createHash('sha256').update(bytes).digest('hex') !== view.export.sha256) return fail(502);
      }
      data = view;
    } else if (command.operation === 'caption_regeneration') {
      if (command.action === 'candidates') {
        const view = captionRegenerationCandidates.parse(raw);
        if (!bound(view) || view.job_id !== command.job_id.toLowerCase()) return fail(502);
        data = view;
      } else if (command.action === 'review') {
        const view = captionRegenerationReview.parse(raw);
        if (!bound(view) || view.job_id !== command.job_id.toLowerCase() || view.request_id !== command.request_id ||
          view.candidate.job_id !== command.candidate_job_id || view.expected_version !== command.expected_version ||
          view.expected_sha256 !== command.expected_sha256) return fail(502);
        const bytes = Buffer.from(view.preview.data, 'base64');
        if (bytes.length !== view.preview.bytes || bytes.toString('base64') !== view.preview.data ||
          createHash('sha256').update(bytes).digest('hex') !== view.preview.sha256) return fail(502);
        data = view;
      } else {
        const view = captionRegenerationAdoption.parse(raw);
        if (!bound(view) || view.job_id !== command.job_id.toLowerCase() || view.adoption.request_id !== command.request_id ||
          view.adoption.decision_digest !== command.decision_digest || view.adoption.candidate_job_id !== command.candidate_job_id ||
          view.adoption.revision !== (command.expected_version ?? -1) + 1) return fail(502);
        if (view.captions.export) {
          const artifact = view.captions.export, bytes = Buffer.from(artifact.data, 'base64');
          if (bytes.length !== artifact.bytes || bytes.toString('base64') !== artifact.data ||
            createHash('sha256').update(bytes).digest('hex') !== artifact.sha256) return fail(502);
        }
        data = view;
      }
    } else if (command.operation === 'caption_revisions') {
      const view = captionView.parse(raw);
      const selected = view.selected;
      if (!bound(view) || view.job_id !== command.job_id.toLowerCase() ||
          (command.action === 'history' && (selected !== null || view.export !== null)) ||
          (command.action === 'read' && (!selected || selected.revision !== (command.revision ?? view.head_revision))) ||
          (command.action === 'append' && (!selected || selected.origin !== 'user_edited' ||
            view.version !== (command.expected_version ?? -1) + 1 || view.head_revision !== view.version ||
            selected.revision !== view.head_revision || selected.sha256 !== view.head_sha256 ||
            selected.timing_revision !== (command.expected_timing_revision ?? 0) ||
            selected.language !== (command.language ?? null) ||
            selected.cues.length !== command.edits?.length ||
            selected.cues.some((cue, index) => cue.ordinal !== command.edits?.[index]?.ordinal ||
              cue.text !== command.edits?.[index]?.text))) ||
          (command.action === 'erase' && ((view.version !== (command.expected_version ?? -1) + 1 &&
            !(view.version === command.expected_version && command.expected_sha256 === view.generated_sha256)) ||
            view.head_revision !== 0 || view.head_sha256 !== view.generated_sha256 ||
            view.history.length !== 1 || (selected !== null && selected.revision !== 0))))
        return fail(502);
      if (view.export) {
        const bytes = Buffer.from(view.export.data, 'base64');
        if (bytes.length !== view.export.bytes || bytes.toString('base64') !== view.export.data ||
            createHash('sha256').update(bytes).digest('hex') !== view.export.sha256 ||
            (command.format !== undefined && view.export.format !== command.format))
          return fail(502);
      }
      data = view;
    } else if (command.operation === 'neural_media') {
      const view = neuralView.parse(raw);
      if (
        !bound(view) ||
        view.deployments.some((r) => r.workspace !== view.workspace_id) ||
        (['submit', 'read'].includes(command.action) &&
          (view.jobs.length !== 1 ||
            view.jobs[0]?.id !== command.id?.toLowerCase()))
      )
        return fail(502);
      for (const job of view.jobs) {
        const r = job.receipt;
        if (
          !bound(job) ||
          job.route.workspace !== view.workspace_id ||
          (job.state === 'succeeded') !== !!r ||
          !!job.data !== (command.action === 'read' && !!r) ||
          (r &&
            (r.model_digest !== job.route.digest ||
              r.revision !== job.route.revision ||
              r.device !== job.route.device ||
              r.seed !== job.seed))
        )
          return fail(502);
        if (job.data && r) {
          const bytes = Buffer.from(job.data, 'base64');
          if (
            bytes.length !== r.bytes ||
            createHash('sha256').update(bytes).digest('hex') !== r.sha256
          )
            return fail(502);
        }
      }
      data = view;
    } else if (command.operation === 'media_render') {
      const rows = renderHistory.parse(raw);
      if (
        !rows.every(bound) ||
        new Set(rows.map((row) => row.id)).size !== rows.length ||
        (['submit', 'read'].includes(command.action) &&
          (rows.length !== 1 || rows[0].id !== command.id?.toLowerCase())) ||
        (command.action === 'submit' &&
          rows[0].mime !==
            (command.design?.kind === 'graphic' ? 'image/bmp' : 'audio/wav')) ||
        rows.some(
          (row) =>
            row.artifact &&
            (command.action !== 'read' ||
              createHash('sha256')
                .update(Buffer.from(row.artifact.hex, 'hex'))
                .digest('hex') !== row.artifact.sha256),
        ) ||
        (command.action === 'read' &&
          rows[0].state === 'succeeded' &&
          !rows[0].artifact)
      )
        return fail(502);
      data = rows;
    } else if (command.operation === 'speech') {
      const rows = speechHistory.parse(raw);
      if (
        rows.some(
          (row) =>
            !bound(row) ||
            !row.path.startsWith(row.workspace_id + '/' + user.id + '/'),
        ) ||
        new Set(rows.map((row) => row.id)).size !== rows.length ||
        (command.action === 'submit' &&
          !rows.some(
            (row) => row.id === command.id && row.path === command.path,
          ))
      )
        return fail(502);
      data = rows;
    } else if (
      command.operation === 'media_list' ||
      command.operation === 'media_reserve'
    ) {
      const rows = mediaItems.parse(raw);
      if (
        rows.some(
          (row) =>
            !bound(row) ||
            !row.path.startsWith(row.workspace_id + '/' + user.id + '/'),
        )
      )
        return fail(502);
      data = rows;
    } else if (command.operation === 'list') {
      const rows = (
        schedules
          ? z.array(workflowSchedule).max(20)
          : z.array(workflowRun).max(10)
      ).parse(raw);
      if (
        !rows.every(bound) ||
        new Set(rows.map((row) => row.id)).size !== rows.length
      )
        return fail(502);
      data = rows;
    } else if (command.operation === 'catalog') {
      const catalog = workflowCatalog.parse(raw);
      if (catalog.workspace_id !== command.workspace_id.toLowerCase())
        return fail(502);
      data = catalog;
    } else if (command.operation === 'cancel') {
      data = cancelStatus.parse(raw);
    } else {
      const row = (
        schedules && command.operation !== 'trigger'
          ? workflowSchedule
          : workflowRun
      ).parse(raw);
      if (
        !bound(row) ||
        (command.operation !== 'trigger' && row.id !== command.id.toLowerCase())
      )
        return fail(502);
      data = row;
    }
    return Response.json(
      { data },
      { headers: { 'Cache-Control': 'no-store' } },
    );
  } catch {
    return fail(503);
  }
}
