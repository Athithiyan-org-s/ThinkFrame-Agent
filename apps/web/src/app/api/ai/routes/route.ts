import { createSupabaseServerClient } from '@/server/supabase/server';
import { configuredSameOrigin } from '@/server/request-origin';
import { boundedText } from '@/server/ai/python-offline';
import { privateCoreOrigin } from '@/server/python-core';
import { localMode } from '@/server/ai/python-local';
import { geminiChatAvailable } from '@/server/ai/python-gemini-chat';

const headers = { 'Cache-Control': 'no-store' };
const fail = (status: number) =>
  Response.json({ error: 'Route unavailable' }, { status, headers });

export async function POST(request: Request) {
  if (!configuredSameOrigin(request, process.env.NEXT_PUBLIC_APP_URL))
    return fail(403);
  if (
    request.headers.get('content-type')?.split(';')[0]?.trim() !==
    'application/json'
  )
    return fail(400);
  try {
    const body = await boundedText(request, 65536);
    const cmd = JSON.parse(body);
    if (cmd.operation !== 'propose_revision' && new TextEncoder().encode(body).length > 16384) return fail(413);
    const local = localMode()?.durable;
    const hosted = geminiChatAvailable();
    if (!local && !hosted) return fail(404);
    const scope = local && hosted ? 'intelligence' : local ? 'local' : 'gemini';
    const client = await createSupabaseServerClient();
    const {
      data: { user },
      error,
    } = await client.auth.getUser();
    if (error || !user?.email_confirmed_at) return fail(401);
    const {
      data: { session },
      error: sessionError,
    } = await client.auth.getSession();
    if (sessionError || session?.user.id !== user.id) return fail(401);
    const response = await fetch(
      new URL(
        '/v1/' + scope + '/routes',
        privateCoreOrigin(process.env.PYTHON_CORE_URL ?? ''),
      ),
      {
        method: 'POST',
        body,
        redirect: 'error',
        cache: 'no-store',
        headers: {
          Authorization: 'Bearer ' + session.access_token,
          'Content-Type': 'application/json',
        },
        signal: AbortSignal.any([request.signal, AbortSignal.timeout(
          cmd.graph_node && ['preview', 'submit'].includes(cmd.operation) ? 50000 : 15000,
        )]),
      },
    );
    if (response.status !== 200) {
      await response.body?.cancel();
      return fail(
        [400, 401, 403, 404, 409, 413, 422, 429].includes(response.status)
          ? response.status
          : 503,
      );
    }
    const adaptation = ['graph_adaptation', 'propose_revision', 'accept_revision', 'reject_revision'].includes(cmd.operation);
    const data = JSON.parse(await boundedText(response, adaptation ? 2 * 1024 * 1024 : 262144));
    if (
      data.workspace_id !== cmd.workspace_id ||
      data.id !== cmd.id ||
      data.actor_id !== user.id ||
      (cmd.operation === 'submit' && data.decision !== cmd.decision)
    )
      return fail(502);
    return Response.json(data, { headers });
  } catch {
    return fail(400);
  }
}
