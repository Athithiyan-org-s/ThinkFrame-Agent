import { createSupabaseServerClient } from '@/server/supabase/server';
import { configuredSameOrigin } from '@/server/request-origin';
import { boundedText } from '@/server/ai/python-offline';
import { privateCoreOrigin } from '@/server/python-core';
import { confirmedEntitlementView, entitlementCommand } from '@/lib/entitlements';

const headers = { 'Cache-Control': 'no-store' };
const fail = (status: number) => Response.json({ error: 'Workspace entitlement operation unavailable' }, { status, headers });

export async function POST(request: Request) {
  if (!configuredSameOrigin(request, process.env.NEXT_PUBLIC_APP_URL)) return fail(403);
  if (request.headers.get('content-type')?.split(';')[0]?.trim() !== 'application/json') return fail(400);
  if (process.env.PYTHON_USAGE_READS_ENABLED !== 'true') return fail(404);
  try {
    const parsed = entitlementCommand.safeParse(JSON.parse(await boundedText(request, 16384)));
    if (!parsed.success) return fail(400);
    const cmd = parsed.data;
    const client = await createSupabaseServerClient();
    const { data: { user }, error } = await client.auth.getUser();
    if (error || !user?.email_confirmed_at) return fail(401);
    const { data: { session }, error: sessionError } = await client.auth.getSession();
    if (sessionError || session?.user.id !== user.id) return fail(401);
    const response = await fetch(new URL('/v1/entitlements', privateCoreOrigin(process.env.PYTHON_CORE_URL ?? '')), {
      method: 'POST', redirect: 'error', cache: 'no-store', body: JSON.stringify(cmd),
      headers: { Authorization: 'Bearer ' + session.access_token, 'Content-Type': 'application/json' },
      signal: AbortSignal.any([request.signal, AbortSignal.timeout(15000)]),
    });
    if (response.status !== 200) {
      await response.body?.cancel();
      return fail([400, 401, 403, 404, 409, 413, 422, 429].includes(response.status) ? response.status : 503);
    }
    const data = confirmedEntitlementView(JSON.parse(await boundedText(response, 2097152)), cmd.workspace_id.toLowerCase(), user.id, cmd.change ?? undefined);
    return Response.json({ data }, { headers });
  } catch { return fail(503); }
}
