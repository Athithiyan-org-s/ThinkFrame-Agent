import { createSupabaseServerClient } from '@/server/supabase/server';
import { configuredSameOrigin } from '@/server/request-origin';
import { boundedText } from '@/server/ai/python-offline';
import { privateCoreOrigin } from '@/server/python-core';

const headers = { 'Cache-Control': 'no-store' };
const unavailable = (status: number) =>
  Response.json({ error: 'Execution request unavailable' }, { status, headers });

export async function POST(request: Request) {
  if (!configuredSameOrigin(request, process.env.NEXT_PUBLIC_APP_URL)) return unavailable(403);
  if (request.headers.get('content-type')?.split(';')[0]?.trim() !== 'application/json')
    return unavailable(400);
  try {
    const body = await boundedText(request, 32768);
    const command = JSON.parse(body);
    if (command.operation !== 'permission' && (!['submit', 'read', 'cancel'].includes(command.operation) || typeof command.id !== 'string' || typeof command.workspace_id !== 'string' ||
        typeof command.objective_id !== 'string')) return unavailable(400);
    // The dashboard deliberately uses a single request ID per saved objective.
    if (command.operation !== 'permission' && command.id !== command.objective_id) return unavailable(400);
    if (command.operation === 'submit' && (!Number.isSafeInteger(command.objective_version) ||
        command.objective_version < 1 || command.objective_version > 16)) return unavailable(400);
    const supabase = await createSupabaseServerClient();
    const { data: { user }, error } = await supabase.auth.getUser();
    if (error || !user?.email_confirmed_at) return unavailable(401);
    const { data: { session }, error: sessionError } = await supabase.auth.getSession();
    if (sessionError || session?.user.id !== user.id) return unavailable(401);

    if (command.operation === 'permission') {
      const response = await fetch(new URL('/v1/aai/sandbox-permission',
        privateCoreOrigin(process.env.PYTHON_CORE_URL ?? '')), {
        method: 'POST', redirect: 'error', cache: 'no-store',
        signal: AbortSignal.any([request.signal, AbortSignal.timeout(20000)]),
        headers: { Authorization: 'Bearer ' + session.access_token, 'Content-Type': 'application/json' },
        body: JSON.stringify({ workspace_id: command.workspace_id, enabled: command.enabled,
          capability: command.capability }),
      });
      if (!response.ok) return unavailable(response.status === 403 ? 403 : 503);
      const grant = JSON.parse(await boundedText(response, 2048));
      if (grant.capability !== command.capability || grant.enabled !== command.enabled ||
          typeof grant.expires_at !== 'string') return unavailable(502);
      return Response.json(grant, { headers });
    }
    const response = await fetch(
      new URL('/v1/aai/execution-requests', privateCoreOrigin(process.env.PYTHON_CORE_URL ?? '')),
      {
        method: 'POST', body: JSON.stringify({
          operation: command.operation, workspace_id: command.workspace_id, id: command.id,
          objective_id: command.objective_id,
          ...(command.operation === 'submit' ? { objective_version: command.objective_version } : {}),
        }), redirect: 'error', cache: 'no-store',
        signal: AbortSignal.any([request.signal, AbortSignal.timeout(25000)]),
        headers: { Authorization: 'Bearer ' + session.access_token, 'Content-Type': 'application/json' },
      },
    );
    if (!response.ok) {
      await response.body?.cancel();
      return unavailable([400, 401, 403, 404, 409, 413, 429].includes(response.status) ? response.status : 503);
    }
    const value = JSON.parse(await boundedText(response, 1024 * 1024));
    if (command.operation === 'cancel') {
      if (typeof value !== 'string') return unavailable(502);
      return Response.json({ status: value }, { headers });
    }
    if (!value || value.actor_id !== user.id || value.workspace_id !== command.workspace_id ||
        value.objective_id !== command.objective_id || value.id !== command.id) return unavailable(404);
    if (command.operation === 'submit' && value.objective_version !== command.objective_version)
      return unavailable(409);
    const { status, job_state, cancel_requested, summary } = value;
    if (typeof summary !== 'string' || !summary || summary.length > 128) return unavailable(502);
    return Response.json({ status, job_state, cancel_requested, summary }, { headers });
  } catch {
    return unavailable(503);
  }
}
