import { createSupabaseServerClient } from '@/server/supabase/server';
import { configuredSameOrigin } from '@/server/request-origin';
import { boundedText } from '@/server/ai/python-offline';
import { privateCoreOrigin } from '@/server/python-core';
import { confirmedConnectors, connectorCommand } from '@/lib/connectors';

const headers = { 'Cache-Control': 'no-store', 'Referrer-Policy': 'no-referrer' };
const fail = (status: number) => Response.json({error: 'Connector registry unavailable'}, {status, headers});

export async function POST(request: Request) {
  if (!configuredSameOrigin(request, process.env.NEXT_PUBLIC_APP_URL)) return fail(403);
  if (request.headers.get('content-type')?.split(';')[0]?.trim() !== 'application/json') return fail(400);
  try {
    const parsed = connectorCommand.safeParse(JSON.parse(await boundedText(request, 2048)));
    if (!parsed.success) return fail(400);
    const command = parsed.data;
    const client = await createSupabaseServerClient();
    const {data: {user}, error} = await client.auth.getUser();
    if (error || !user?.email_confirmed_at) return fail(401);
    const {data: {session}, error: sessionError} = await client.auth.getSession();
    if (sessionError || session?.user.id !== user.id) return fail(401);
    const response = await fetch(new URL('/v1/connectors', privateCoreOrigin(process.env.PYTHON_CORE_URL ?? '')), {
      method: 'POST', cache: 'no-store', redirect: 'error', body: JSON.stringify(command),
      headers: {Authorization: 'Bearer ' + session.access_token, 'Content-Type': 'application/json'},
      signal: AbortSignal.any([request.signal, AbortSignal.timeout(15000)]),
    });
    if (response.status !== 200) {
      await response.body?.cancel();
      return fail([400, 401, 403, 404, 409, 413, 422, 429].includes(response.status) ? response.status : 503);
    }
    const data = confirmedConnectors(JSON.parse(await boundedText(response, 131072)), command.workspace_id.toLowerCase(), user.id, command.connector_id);
    return Response.json({data}, {headers});
  } catch { return fail(503); }
}
