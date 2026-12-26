import {
  roleReport,
  capacityReport,
  policyRequest,
  policyReport,
} from '@/lib/execution-policy';
import { createSupabaseServerClient } from '@/server/supabase/server';
import { configuredSameOrigin } from '@/server/request-origin';
import { boundedText } from '@/server/ai/python-offline';
import { privateCoreOrigin } from '@/server/python-core';
const headers = { 'Cache-Control': 'no-store' };
const fail = (status: number) =>
  Response.json({ error: 'Policy operation unavailable' }, { status, headers });

export async function POST(request: Request) {
  if (!configuredSameOrigin(request, process.env.NEXT_PUBLIC_APP_URL))
    return fail(403);
  if (
    request.headers.get('content-type')?.split(';')[0]?.trim() !==
    'application/json'
  )
    return fail(400);
  try {
    const cmd = policyRequest.parse(
      JSON.parse(await boundedText(request, 2048)),
    );
    if (process.env.PYTHON_USAGE_READS_ENABLED !== 'true') return fail(404);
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
        '/v1/execution-policy',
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
    const data = (
      'scope' in cmd
        ? cmd.scope === 'roles'
          ? roleReport
          : capacityReport
        : policyReport
    ).parse(JSON.parse(await boundedText(response, 65536)));
    if (data.workspace_id !== cmd.workspace_id.toLowerCase()) return fail(502);
    return Response.json({ data }, { headers });
  } catch {
    return fail(503);
  }
}
