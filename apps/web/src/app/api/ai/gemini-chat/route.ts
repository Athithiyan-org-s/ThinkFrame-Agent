import { createSupabaseServerClient } from '@/server/supabase/server';
import { privateCoreOrigin } from '@/server/python-core';
import { configuredSameOrigin } from '@/server/request-origin';
import { boundedText } from '@/server/ai/python-offline';
import {
  geminiChatAvailable,
  geminiContextAvailable,
} from '@/server/ai/python-gemini-chat';
import { relayRunEvents } from '@/server/ai/run-events';
import {
  reviewedTurn,
  hostedEffectCapacity,
  routeChoices,
  historyIndex,
  objectiveView,
  objectiveRecoveryView,
  geminiCommand,
  geminiRun,
  geminiHistory,
  geminiCancel,
  geminiForget,
  geminiAgent,
  geminiContextPreview,
  type GeminiRun,
} from '@/lib/gemini-chat';

function error(status: number) {
  return Response.json(
    {
      error:
        'Gemini operation was not confirmed. Refresh history before another submission.',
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

export async function POST(request: Request) {
  if (!geminiChatAvailable()) return error(404);
  if (!configuredSameOrigin(request, process.env.NEXT_PUBLIC_APP_URL))
    return error(403);
  if (
    request.headers
      .get('content-type')
      ?.split(';', 1)[0]
      .trim()
      .toLowerCase() !== 'application/json'
  )
    return error(400);
  let command;
  try {
    const parsed = geminiCommand.safeParse(
      JSON.parse(await boundedText(request, 16384)),
    );
    if (!parsed.success) return error(400);
    command = parsed.data;
  } catch {
    return error(400);
  }
  if (
    (command.operation === 'context_preview' ||
      command.operation === 'context_submit') &&
    !geminiContextAvailable()
  )
    return error(404);
  try {
    const supabase = await createSupabaseServerClient();
    const {
      data: { user },
      error: identityError,
    } = await supabase.auth.getUser();
    if (identityError || !user?.email_confirmed_at) return error(401);
    const {
      data: { session },
      error: sessionError,
    } = await supabase.auth.getSession();
    if (sessionError || !session || session.user.id !== user.id)
      return error(401);
    const response = await fetch(
      new URL(
        '/v1/gemini/chats',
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
        signal: AbortSignal.any([
          request.signal,
          AbortSignal.timeout(
            (command.operation === 'context_preview' ||
              command.operation === 'context_submit') &&
              command.method === 'vector' &&
              Boolean(command.document_query?.trim())
              ? 80000
              : 15000,
          ),
        ]),
      },
    );
    if (!response.ok) {
      await response.body?.cancel();
      return error(response.status);
    }
    if (response.status !== 200) return error(502);
    const raw: unknown = JSON.parse(await boundedText(response, 1024 * 1024));
    const bound = (row: GeminiRun) =>
      row.workspace_id === command.workspace_id.toLowerCase() &&
      row.actor_id === user.id;
    let data: unknown;
    if (command.operation === 'turn_preview') {
      const view = reviewedTurn.parse(raw);
      if (
        view.actor_id !== user.id ||
        view.workspace_id !== command.workspace_id.toLowerCase() ||
        view.id !== command.id.toLowerCase() ||
        view.source_id !== command.source_id.toLowerCase() ||
        view.action !== command.action ||
        (command.action === 'edit' && view.prompt !== command.prompt) ||
        (command.action !== 'regenerate' &&
          view.max_output !== command.max_output)
      )
        return error(502);
      data = view;
    } else if (command.operation === 'hosted_capacity') {
      const view = hostedEffectCapacity.parse(raw);
      if (
        view.workspace_id !== command.workspace_id.toLowerCase() ||
        view.actor_id !== user.id
      )
        return error(502);
      data = view;
    } else if (command.operation === 'routes') {
      const choices = routeChoices.parse(raw);
      if (
        choices.priority !== command.priority ||
        (choices.priority &&
          choices.options.some(
            (o) =>
              o.length_stops === undefined ||
              o.length_stops > o.samples ||
              o.samples > 0 != (o.median_tokens != null),
          )) ||
        choices.workspace_id !== command.workspace_id.toLowerCase() ||
        choices.actor_id !== user.id ||
        choices.source_id !== command.source_id.toLowerCase()
      )
        return error(502);
      data = choices;
    } else if (
      command.operation === 'browse' ||
      command.operation === 'organize'
    ) {
      const rows = historyIndex.parse(raw);
      if (
        rows.some(
          (row) =>
            row.workspace_id !== command.workspace_id.toLowerCase() ||
            row.actor_id !== user.id ||
            (command.operation === 'organize'
              ? row.id !== command.id.toLowerCase() ||
                row.revision !== command.revision + 1
              : row.archived !== command.archived),
        )
      )
        return error(502);
      data = rows;
    } else if (command.operation === 'objective_recovery') {
      const view = objectiveRecoveryView.parse(raw);
      if (
        view.root_id !== command.root_id.toLowerCase() ||
        view.workspace_id !== command.workspace_id.toLowerCase() ||
        view.actor_id !== user.id
      )
        return error(502);
      data = view;
    } else if (command.operation === 'objective_forget') {
      const removed = geminiForget.parse(raw);
      if (!removed.removed) return error(502);
      data = removed;
    } else if (
      command.operation === 'objective_start' ||
      command.operation === 'objective_stop' ||
      command.operation === 'objective_read' ||
      command.operation === 'objective_advance' ||
      command.operation === 'objective_siblings'
    ) {
      const view = objectiveView.parse(raw);
      const expected =
        command.operation === 'objective_start' ? command.id : command.root_id;
      if (
        view.root_id !== expected.toLowerCase() ||
        view.workspace_id !== command.workspace_id.toLowerCase() ||
        view.actor_id !== user.id ||
        (command.operation === 'objective_start' && command.task !== view.task)
      )
        return error(502);
      if (command.operation === 'objective_start') {
        const root = view.steps[0]?.run;
        if (!root) return error(502);
        const manifest = JSON.parse(root.prompt);
        if (
          manifest.aggregate_input_limit !== command.aggregate_input_limit ||
          manifest.aggregate_total_limit !== command.aggregate_total_limit
        )
          return error(502);
      }
      data = view;
    } else if (command.operation === 'context_preview') {
      const preview = geminiContextPreview.parse(raw);
      if (
        preview.workspace_id !== command.workspace_id.toLowerCase() ||
        preview.actor_id !== user.id ||
        preview.id !== command.id.toLowerCase() ||
        preview.mode !== command.mode ||
        preview.max_output !==
          (command.mode !== 'chat'
            ? Math.min(command.max_output, 256)
            : command.max_output) ||
        (!command.document_query && preview.documents.length) ||
        (!command.use_memories && preview.memory_ids.length)
      )
        return error(502);
      data = preview;
    } else if (
      command.operation === 'agent_start' ||
      command.operation === 'agent_read' ||
      command.operation === 'agent_advance'
    ) {
      const view = geminiAgent.parse(raw);
      const expected =
        command.operation === 'agent_start' ? command.id : command.root_id;
      if (
        view.root_id !== expected.toLowerCase() ||
        view.workspace_id !== command.workspace_id.toLowerCase() ||
        view.actor_id !== user.id
      )
        return error(502);
      data = view;
    } else if (
      command.operation === 'thread' ||
      command.operation === 'list' ||
      command.operation === 'compare' ||
      command.operation === 'agent_list'
    ) {
      const rows = geminiHistory.parse(raw);
      if (
        !rows.every(bound) ||
        new Set(rows.map((row) => row.id)).size !== rows.length
      )
        return error(502);
      if (
        command.operation === 'compare' &&
        (rows.length !== command.ids.length ||
          rows.some(
            (row, i) =>
              row.id !== command.ids[i].toLowerCase() ||
              row.answer_state !== 'available',
          ))
      )
        return error(502);
      data = rows;
    } else if (command.operation === 'cancel') {
      data = geminiCancel.parse(raw);
    } else if (
      command.operation === 'forget' ||
      command.operation === 'forget_thread'
    ) {
      data = geminiForget.parse(raw);
    } else {
      const row = geminiRun.parse(raw);
      if (!bound(row) || row.id !== command.id.toLowerCase()) return error(502);
      if (
        (command.operation === 'edit' || command.operation === 'submit') &&
        (row.prompt !== command.prompt || row.max_output !== command.max_output)
      )
        return error(502);
      if (
        command.operation === 'context_submit' &&
        row.max_output !==
          (command.mode !== 'chat'
            ? Math.min(command.max_output, 256)
            : command.max_output)
      )
        return error(502);
      data = row;
    }
    return Response.json(
      { data },
      { headers: { 'Cache-Control': 'no-store' } },
    );
  } catch {
    // Never retry a selected write through a second backend.
    return error(503);
  }
}

export async function GET(request: Request) {
  if (!geminiChatAvailable()) return error(404);
  return relayRunEvents(
    request,
    '/v1/gemini/chats',
    (raw) => geminiRun.parse(raw),
    error,
  );
}
