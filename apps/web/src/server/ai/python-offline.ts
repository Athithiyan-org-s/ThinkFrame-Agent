import 'server-only';
import { z } from 'zod';
import {
  offlineCommandSchema,
  offlineRunSchema,
  offlineThreadSchema,
  offlineCancelSchema,
  type OfflineCommand,
} from '@ai-platform/contracts';
import { createSupabaseServerClient } from '@/server/supabase/server';
import { privateCoreOrigin } from '@/server/python-core';
import { configuredSameOrigin } from '@/server/request-origin';
import { pythonPrimary } from '@/server/python-primary';

export function offlineUiEnabled() {
  return (
    process.env.PYTHON_OFFLINE_EXECUTION_ENABLED === 'true' &&
    process.env.RUNNER_ENVIRONMENT === 'github-hosted' &&
    ['http://127.0.0.1:55433', 'http://localhost:55433'].includes(
      process.env.NEXT_PUBLIC_SUPABASE_URL ?? '',
    ) &&
    ['http://127.0.0.1:8000', 'http://localhost:8000'].includes(
      process.env.PYTHON_CORE_URL ?? '',
    )
  );
}

export async function boundedText(
  response: Request | Response,
  maxBytes: number,
) {
  const reader = response.body?.getReader();
  if (!reader) throw new Error('Missing body');
  const decoder = new TextDecoder('utf-8', { fatal: true });
  let size = 0;
  let result = '';
  try {
    while (true) {
      const next = await reader.read();
      if (next.done) break;
      size += next.value.byteLength;
      if (size > maxBytes) throw new Error('Body too large');
      result += decoder.decode(next.value, { stream: true });
    }
    result += decoder.decode();
    checkJsonFields(result);
    return result;
  } finally {
    await reader.cancel().catch(() => undefined);
    reader.releaseLock();
  }
}

/**
 * A schema or JSON.parse alone only sees the last value for a repeated key.
 * Check both commands and receipts before the proxy can discard conflicting fields.
 * The caller's parser still validates the JSON grammar and command schema.
 */
function checkJsonFields(raw: string) {
  const scopes: Array<Set<string> | null> = [];
  const invalid = () => new Error('Invalid JSON fields');
  for (let i = 0; i < raw.length; i++) {
    const char = raw[i];
    if (char === '{' || char === '[') {
      if (scopes.length >= 128) throw invalid();
      scopes.push(char === '{' ? new Set() : null);
    } else if (char === '}' || char === ']') {
      scopes.pop();
    } else if (char === '"') {
      const start = i;
      while (++i < raw.length && raw[i] !== '"') {
        if (raw[i] === '\\') i++;
      }
      if (i >= raw.length) throw invalid();
      let next = i + 1;
      while (next < raw.length && /\s/.test(raw[next])) next++;
      const token = raw.slice(start, i + 1);
      const isKey = raw[next] === ':';
      if (isKey || token.includes('\\u')) {
        const decoded: string = JSON.parse(token);
        if (/[\uD800-\uDFFF]/u.test(decoded)) throw invalid();
        if (isKey) {
          const keys = scopes[scopes.length - 1];
          if (!keys || keys.has(decoded)) throw invalid();
          keys.add(decoded);
        }
      }
    } else if (char === '-' || (char >= '0' && char <= '9')) {
      const start = i;
      while (i + 1 < raw.length && /[0-9eE.+-]/.test(raw[i + 1])) i++;
      if (!Number.isFinite(Number(raw.slice(start, i + 1)))) throw invalid();
    }
  }
}

export function offlineError(status: number) {
  const allowed = [400, 401, 403, 404, 409, 413, 422, 502, 503];
  return Response.json(
    {
      error: {
        code: status === 409 ? 'CONFLICT' : 'OFFLINE_UNAVAILABLE',
        message: 'Offline request was not completed.',
      },
    },
    {
      status: allowed.includes(status) ? status : 503,
      headers: { 'Cache-Control': 'no-store' },
    },
  );
}

export async function sessionToken(expectedActor?: string) {
  const supabase = await createSupabaseServerClient();
  const {
    data: { user },
    error,
  } = await supabase.auth.getUser();
  if (error || !user?.email_confirmed_at) return null;
  if (expectedActor !== undefined && expectedActor !== user.id) return null;
  const {
    data: { session },
    error: sessionError,
  } = await supabase.auth.getSession();
  return !sessionError && session?.user.id === user.id
    ? session.access_token
    : null;
}

// Client schemas remain a defensive boundary; Python owns dispatch in
// migrated mode. The legacy resource mapping is rollback-only.
const responseSchemas = {
  threads: z.array(offlineThreadSchema).max(100),
  create_thread: offlineThreadSchema,
  runs: z.array(offlineRunSchema).max(50),
  submit: offlineRunSchema,
  read: offlineRunSchema,
  cancel: offlineCancelSchema,
};

function legacyCommandRoute(command: OfflineCommand) {
  const q = new URLSearchParams({ workspace_id: command.workspace_id });
  const root = '/v1/offline';
  switch (command.operation) {
    case 'threads':
      return {
        path: root + '/threads?' + q,
        body: null,
      };
    case 'create_thread':
      return {
        path: root + '/threads',
        body: {
          workspace_id: command.workspace_id,
          id: command.id,
          title: command.title,
        },
      };
    case 'runs':
      if (command.thread_id) q.set('thread_id', command.thread_id);
      return {
        path: root + '/runs?' + q,
        body: null,
      };
    case 'submit':
      return {
        path: root + '/runs',
        body: {
          workspace_id: command.workspace_id,
          id: command.id,
          thread_id: command.thread_id,
          prompt: command.prompt,
          models: command.models,
          regenerate_id: command.regenerate_id,
        },
      };
    case 'read':
      return {
        path: root + '/runs/' + command.id + '?' + q,
        body: null,
      };
    case 'cancel':
      return {
        path: root + '/runs/' + command.id + '/cancel',
        body: { workspace_id: command.workspace_id, model: command.model },
      };
  }
}

export async function offlineCommand(request: Request) {
  if (!offlineUiEnabled()) return offlineError(404);
  const usePython = process.env.PYTHON_OFFLINE_COMMANDS_ENABLED === 'true';
  // A Python-primary deployment must not select the rollback dispatcher.
  // Keep the disposable execution and command feature gates independent.
  if (pythonPrimary() && !usePython) return offlineError(503);
  if (
    usePython &&
    !configuredSameOrigin(request, process.env.NEXT_PUBLIC_APP_URL)
  )
    return offlineError(403);
  if (
    usePython &&
    request.headers.get('content-type')?.split(';', 1)[0] !== 'application/json'
  )
    return offlineError(400);
  try {
    const token = await sessionToken();
    if (!token) return offlineError(401);
    const parsed = offlineCommandSchema.safeParse(
      JSON.parse(await boundedText(request, 32000)),
    );
    if (!parsed.success) return offlineError(400);
    const command = parsed.data;
    const { path, body } = usePython
      ? { path: '/internal/offline/command', body: command }
      : legacyCommandRoute(command);
    const schema = responseSchemas[command.operation];
    const response = await fetch(
      new URL(path, privateCoreOrigin(process.env.PYTHON_CORE_URL ?? '')),
      {
        method: body ? 'POST' : 'GET',
        headers: {
          Authorization: 'Bearer ' + token,
          ...(body ? { 'Content-Type': 'application/json' } : {}),
        },
        ...(body ? { body: JSON.stringify(body) } : {}),
        cache: 'no-store',
        redirect: 'error',
        signal: AbortSignal.timeout(12000),
      },
    );
    if (!response.ok) return offlineError(response.status);
    const raw: unknown = JSON.parse(
      await boundedText(response, 2 * 1024 * 1024),
    );
    const envelope = z.object({ data: z.unknown() }).strict().safeParse(raw);
    if (usePython && !envelope.success) return offlineError(502);
    const result = schema.safeParse(
      usePython && envelope.success ? envelope.data.data : raw,
    );
    if (!result.success) return offlineError(502);
    const rows = Array.isArray(result.data) ? result.data : [result.data];
    if (
      rows.some(
        (row) =>
          'workspace_id' in row && row.workspace_id !== command.workspace_id,
      )
    )
      return offlineError(502);
    if (
      (command.operation === 'read' ||
        command.operation === 'submit' ||
        command.operation === 'create_thread') &&
      (Array.isArray(result.data) ||
        !('id' in result.data) ||
        result.data.id !== command.id)
    )
      return offlineError(502);
    if (
      command.operation === 'runs' &&
      rows.some(
        (row) => !('thread_id' in row) || row.thread_id !== command.thread_id,
      )
    )
      return offlineError(502);
    return Response.json(
      { data: result.data },
      { headers: { 'Cache-Control': 'no-store' } },
    );
  } catch {
    return offlineError(503);
  }
}

export async function offlineEvents(request: Request) {
  if (!offlineUiEnabled()) return offlineError(404);
  const q = new URL(request.url).searchParams;
  const parsed = z
    .object({ workspace_id: z.string().uuid(), id: z.string().uuid() })
    .strict()
    .safeParse(Object.fromEntries(q));
  if (!parsed.success || [...q.keys()].length !== 2) return offlineError(400);
  try {
    const token = await sessionToken();
    if (!token) return offlineError(401);
    const { workspace_id, id } = parsed.data;
    const url = new URL(
      '/v1/offline/runs/' + id + '/events',
      privateCoreOrigin(process.env.PYTHON_CORE_URL ?? ''),
    );
    url.searchParams.set('workspace_id', workspace_id);
    const upstream = await fetch(url, {
      headers: { Authorization: 'Bearer ' + token },
      cache: 'no-store',
      redirect: 'error',
      signal: AbortSignal.any([request.signal, AbortSignal.timeout(35000)]),
    });
    if (!upstream.ok) return offlineError(upstream.status);
    if (
      !upstream.body ||
      !upstream.headers.get('content-type')?.startsWith('text/event-stream')
    )
      return offlineError(502);
    const reader = upstream.body.getReader();
    const decoder = new TextDecoder('utf-8', { fatal: true });
    const encoder = new TextEncoder();
    let pending = '';
    let count = 0;
    let bytes = 0;
    let ended = false;
    const body = new ReadableStream<Uint8Array>({
      async pull(controller) {
        try {
          // One frame per pull. A network chunk may contain any fraction
          // of a UTF-8 character, delimiter or group of events.
          while (!ended) {
            const split = pending.indexOf('\n\n');
            if (split < 0) {
              const next = await reader.read();
              if (next.done) {
                pending += decoder.decode();
                if (pending) throw new Error('Truncated stream');
                controller.close();
                return;
              }
              bytes += next.value.byteLength;
              if (bytes > 4 * 1024 * 1024) throw new Error('Stream limit');
              pending += decoder.decode(next.value, { stream: true });
              continue;
            }
            const frame = pending.slice(0, split);
            pending = pending.slice(split + 2);
            if (++count > 150) throw new Error('Frame limit');
            if (frame.startsWith('data: ')) {
              const raw = frame.slice(6);
              checkJsonFields(raw);
              const run = offlineRunSchema.parse(JSON.parse(raw));
              if (run.workspace_id !== workspace_id || run.id !== id)
                throw new Error('Stream scope');
              ended = run.state !== 'queued' && run.state !== 'running';
              controller.enqueue(
                encoder.encode('data: ' + JSON.stringify(run) + '\n\n'),
              );
            } else if (
              frame ===
              'event: unavailable\ndata: {"code": "STREAM_INTERRUPTED"}'
            ) {
              ended = true;
              controller.enqueue(
                encoder.encode(
                  'event: unavailable\ndata: {"code":"STREAM_INTERRUPTED"}\n\n',
                ),
              );
            } else throw new Error('Invalid frame');
            if (ended) {
              controller.close();
              await reader.cancel().catch(() => undefined);
            }
            return;
          }
        } catch {
          await reader.cancel().catch(() => undefined);
          controller.error(new Error('Offline stream interrupted'));
        }
      },
      async cancel() {
        ended = true;
        await reader.cancel().catch(() => undefined);
      },
    });
    return new Response(body, {
      headers: {
        'Content-Type': 'text/event-stream',
        'Cache-Control': 'no-store',
        'X-Accel-Buffering': 'no',
      },
    });
  } catch {
    return offlineError(503);
  }
}
