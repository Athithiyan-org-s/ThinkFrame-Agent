import { createSupabaseServerClient } from '@/server/supabase/server';
import { configuredSameOrigin } from '@/server/request-origin';
import { boundedText } from '@/server/ai/python-offline';
import { privateCoreOrigin } from '@/server/python-core';

const headers = { 'Cache-Control': 'no-store' };
const unavailable = (status: number) =>
  Response.json({ error: 'Local routing unavailable' }, { status, headers });

export async function POST(request: Request) {
  if (!configuredSameOrigin(request, process.env.NEXT_PUBLIC_APP_URL)) return unavailable(403);
  if (request.headers.get('content-type')?.split(';')[0]?.trim() !== 'application/json')
    return unavailable(400);
  try {
    const body = await boundedText(request, 1024);
    const command = JSON.parse(body);
    if (typeof command?.workspace_id !== 'string' ||
        !/^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/i.test(command.workspace_id))
      return unavailable(400);
    if (typeof command.objective_id !== 'string' || command.objective_id.length !== 36)
      return unavailable(400);
    const supabase = await createSupabaseServerClient();
    const { data: { user }, error } = await supabase.auth.getUser();
    if (error || !user?.email_confirmed_at) return unavailable(401);
    const { data: { session }, error: sessionError } = await supabase.auth.getSession();
    if (sessionError || session?.user.id !== user.id) return unavailable(401);

    const response = await fetch(new URL('/v1/autonomous/model-route',
      privateCoreOrigin(process.env.PYTHON_CORE_URL ?? '')), {
      method: 'POST', redirect: 'error', cache: 'no-store',
      signal: AbortSignal.any([request.signal, AbortSignal.timeout(25000)]),
      headers: { Authorization: 'Bearer ' + session.access_token, 'Content-Type': 'application/json' },
      body: JSON.stringify({ workspace_id: command.workspace_id, objective_id: command.objective_id }),
    });
    if (!response.ok) {
      await response.body?.cancel();
      return unavailable([401, 403, 404, 409, 429].includes(response.status) ? response.status : 503);
    }
    const { engine, device, input_tokens, output_reserved, context_limit, capacity_reserved } =
      JSON.parse(await boundedText(response, 2048));
    if (capacity_reserved !== false || typeof engine !== 'string' ||
        !['cpu', 'cuda'].includes(device) ||
        ![input_tokens, output_reserved, context_limit].every(n => Number.isSafeInteger(n) && n > 0)
        || input_tokens + output_reserved > context_limit) return unavailable(502);
    return Response.json({ engine, device, input_tokens, output_reserved, context_limit }, { headers });
  } catch {
    return unavailable(503);
  }
}
