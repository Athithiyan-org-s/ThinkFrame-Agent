import { createSupabaseServerClient } from '@/server/supabase/server';
import { configuredSameOrigin } from '@/server/request-origin';
import { boundedText } from '@/server/ai/python-offline';
import { privateCoreOrigin } from '@/server/python-core';

const headers = { 'Cache-Control': 'no-store' };
const unavailable = (status: number) =>
  Response.json({ error: 'Objective results unavailable' }, { status, headers });

export async function POST(request: Request) {
  if (!configuredSameOrigin(request, process.env.NEXT_PUBLIC_APP_URL)) return unavailable(403);
  if (request.headers.get('content-type')?.split(';')[0]?.trim() !== 'application/json')
    return unavailable(400);
  try {
    const body = await boundedText(request, 32768);
    const command = JSON.parse(body);
    if (command.operation !== 'read' || typeof command.workspace_id !== 'string' ||
        typeof command.objective_id !== 'string') return unavailable(400);
    const supabase = await createSupabaseServerClient();
    const { data: { user }, error } = await supabase.auth.getUser();
    if (error || !user?.email_confirmed_at) return unavailable(401);
    const { data: { session }, error: sessionError } = await supabase.auth.getSession();
    if (sessionError || session?.user.id !== user.id) return unavailable(401);

    const response = await fetch(
      new URL('/v1/aai/artifacts', privateCoreOrigin(process.env.PYTHON_CORE_URL ?? '')),
      {
        method: 'POST', body, redirect: 'error', cache: 'no-store',
        signal: AbortSignal.any([request.signal, AbortSignal.timeout(25000)]),
        headers: { Authorization: 'Bearer ' + session.access_token, 'Content-Type': 'application/json' },
      },
    );
    if (!response.ok) {
      await response.body?.cancel();
      return unavailable([400, 401, 403, 404, 409, 413, 429].includes(response.status) ? response.status : 503);
    }
    const value = JSON.parse(await boundedText(response, 1024 * 1024));
    if (!Array.isArray(value) || value.some(row => !row || row.actor_id !== user.id ||
        row.workspace_id !== command.workspace_id || row.objective_id !== command.objective_id ||
        typeof row.id !== 'string' || typeof row.title !== 'string')) return unavailable(502);
    return Response.json(value.filter(row => ['draft', 'published'].includes(row.status))
      .map(({ id, title, status, content, created_at }) => ({ id, title, status, content, created_at })), { headers });
  } catch {
    return unavailable(503);
  }
}
