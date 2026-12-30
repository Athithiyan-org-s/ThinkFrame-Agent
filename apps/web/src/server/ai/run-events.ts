import 'server-only';
import { z } from 'zod';
import { createSupabaseServerClient } from '@/server/supabase/server';
import { privateCoreOrigin } from '@/server/python-core';
import { ConnectionLost, runFrames } from '@/lib/run-events';

const scope = z
  .object({ workspace_id: z.string().uuid(), id: z.string().uuid() })
  .strict();

export async function relayRunEvents<
  T extends { id: string; workspace_id: string; actor_id: string },
>(
  request: Request,
  root: '/v1/gemini/chats' | '/v1/local/runs',
  parse: (raw: unknown) => T,
  error: (status: number) => Response,
) {
  if (
    !['same-origin', 'none', null].includes(
      request.headers.get('sec-fetch-site'),
    )
  )
    return error(403);
  const params = new URL(request.url).searchParams;
  const parsed = scope.safeParse(Object.fromEntries(params));
  if (!parsed.success || [...params.keys()].length !== 2) return error(400);
  const workspace = parsed.data.workspace_id.toLowerCase();
  const id = parsed.data.id.toLowerCase();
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
    const url = new URL(
      root + '/' + id + '/events',
      privateCoreOrigin(process.env.PYTHON_CORE_URL ?? ''),
    );
    url.searchParams.set('workspace_id', workspace);
    const abort = new AbortController();
    const upstream = await fetch(url, {
      headers: {
        Authorization: 'Bearer ' + session.access_token,
        Accept: 'text/event-stream',
      },
      cache: 'no-store',
      redirect: 'error',
      signal: AbortSignal.any([
        request.signal,
        abort.signal,
        AbortSignal.timeout(35000),
      ]),
    });
    if (
      upstream.status !== 200 ||
      !upstream.body ||
      upstream.headers.get('content-type')?.split(';', 1)[0].trim() !==
        'text/event-stream'
    ) {
      await upstream.body?.cancel().catch(() => undefined);
      return error(upstream.status === 200 ? 502 : upstream.status);
    }
    const frames = runFrames(upstream);
    const encoder = new TextEncoder();
    let closed = false;
    const body = new ReadableStream<Uint8Array>({
      async pull(controller) {
        if (closed) return;
        try {
          const next = await frames.next();
          if (next.done) {
            closed = true;
            controller.close();
            return;
          }
          const frame = next.value;
          let message: string;
          if (frame.kind === 'snapshot') {
            const row = parse(frame.data);
            if (
              row.workspace_id !== workspace ||
              row.id !== id ||
              row.actor_id !== user.id
            )
              throw new Error('Invalid stream scope');
            message = 'data: ' + JSON.stringify(row) + '\n\n';
          } else if (frame.kind === 'heartbeat') message = ': heartbeat\n\n';
          else message = 'event: ' + frame.kind + '\ndata: {}\n\n';
          controller.enqueue(encoder.encode(message));
        } catch (cause) {
          closed = true;
          abort.abort();
          await frames.return(undefined).catch(() => undefined);
          try {
            controller.enqueue(
              encoder.encode(
                cause instanceof ConnectionLost
                  ? 'event: reconnect\ndata: {}\n\n'
                  : 'event: unavailable\ndata: {}\n\n',
              ),
            );
            controller.close();
          } catch {
            // The downstream consumer disconnected.
          }
        }
      },
      async cancel() {
        closed = true;
        abort.abort();
        await frames.return(undefined).catch(() => undefined);
      },
    });
    return new Response(body, {
      headers: {
        'Content-Type': 'text/event-stream',
        'Cache-Control': 'no-store, no-transform',
        'X-Accel-Buffering': 'no',
        'X-Content-Type-Options': 'nosniff',
      },
    });
  } catch {
    return error(503);
  }
}
