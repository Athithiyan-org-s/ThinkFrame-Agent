import { z } from 'zod';
import { createSupabaseServerClient } from '@/server/supabase/server';
import { privateCoreOrigin } from '@/server/python-core';
import { boundedText } from '@/server/ai/python-offline';
import { localMode } from '@/server/ai/python-local';
import { localStatus } from '@/lib/local-status';

function fail(status: number) {
  return Response.json(
    { error: 'Local runtime status unavailable.' },
    { status, headers: { 'Cache-Control': 'no-store' } },
  );
}
export async function GET(request: Request) {
  if (!localMode()) return fail(404);
  const query = new URL(request.url).searchParams;
  const parsed = z.string().uuid().safeParse(query.get('workspace_id'));
  const keys = [...query.keys()];
  const fresh = query.get('fresh');
  if (
    !parsed.success ||
    new Set(keys).size !== keys.length ||
    keys.some((k) => k !== 'workspace_id' && k !== 'fresh') ||
    (fresh !== null && fresh !== 'true' && fresh !== 'false')
  )
    return fail(400);
  try {
    const supabase = await createSupabaseServerClient();
    const {
      data: { user },
      error,
    } = await supabase.auth.getUser();
    if (error || !user?.email_confirmed_at) return fail(401);
    const {
      data: { session },
      error: sessionError,
    } = await supabase.auth.getSession();
    if (sessionError || !session || session.user.id !== user.id)
      return fail(401);
    const url = new URL(
      '/v1/local/status',
      privateCoreOrigin(process.env.PYTHON_CORE_URL ?? ''),
    );
    url.searchParams.set('workspace_id', parsed.data);
    if (fresh !== null) url.searchParams.set('fresh', fresh);
    const response = await fetch(url, {
      headers: { Authorization: 'Bearer ' + session.access_token },
      redirect: 'error',
      cache: 'no-store',
      signal: AbortSignal.any([request.signal, AbortSignal.timeout(10000)]),
    });
    if (!response.ok) {
      await response.body?.cancel();
      return fail(response.status === 403 ? 403 : 503);
    }
    const row = localStatus.parse(
      JSON.parse(await boundedText(response, 4096)),
    );
    if (
      row.workspace_id !== parsed.data.toLowerCase() ||
      (fresh === 'true' && row.cached)
    )
      return fail(502);
    return Response.json(
      { data: row },
      { headers: { 'Cache-Control': 'no-store' } },
    );
  } catch {
    return fail(503);
  }
}
