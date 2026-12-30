import { createSupabaseServerClient } from '@/server/supabase/server';
import { configuredSameOrigin } from '@/server/request-origin';
import { boundedText } from '@/server/ai/python-offline';
import { privateCoreOrigin } from '@/server/python-core';
import { billingCommand, confirmedBilling } from '@/lib/billing';
const headers = { 'Cache-Control': 'no-store' };
const fail = (status: number) =>
  Response.json(
    { error: 'Billing operation unavailable' },
    { status, headers },
  );

export async function POST(request: Request) {
  if (!configuredSameOrigin(request, process.env.NEXT_PUBLIC_APP_URL))
    return fail(403);
  if (
    request.headers.get('content-type')?.split(';')[0]?.trim() !==
    'application/json'
  )
    return fail(400);
  try {
    const parsed = billingCommand.safeParse(JSON.parse(await boundedText(request, 4096)));
    if (!parsed.success) return fail(400);
    const cmd = parsed.data;
    if (process.env.PYTHON_USAGE_READS_ENABLED !== 'true') return fail(404);
    const client = await createSupabaseServerClient();
    const {
      data: { user },
      error,
    } = await client.auth.getUser();
    if (error || !user?.email_confirmed_at) return fail(401);
    const expectedActor = request.headers.get('X-ThinkFrame-Actor');
    if ((expectedActor !== null && expectedActor !== user.id) || (cmd.change && expectedActor !== user.id)) return fail(409);
    const {
      data: { session },
      error: sessionError,
    } = await client.auth.getSession();
    if (sessionError || session?.user.id !== user.id) return fail(401);
    const response = await fetch(
      new URL(
        '/v1/billing',
        privateCoreOrigin(process.env.PYTHON_CORE_URL ?? ''),
      ),
      {
        method: 'POST',
        body: JSON.stringify(cmd),
        redirect: 'error',
        cache: 'no-store',
        headers: {
          Authorization: 'Bearer ' + session.access_token,
          'Content-Type': 'application/json',
          'X-ThinkFrame-Actor': user.id,
        },
        signal: AbortSignal.any([request.signal, AbortSignal.timeout(15000)]),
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
    const data = await confirmedBilling(JSON.parse(await boundedText(response, 2097152)), cmd.workspace_id, user.id, cmd);
    return Response.json({ data }, { headers });
  } catch {
    return fail(503);
  }
}
