import { createSupabaseServerClient } from '@/server/supabase/server';
import { configuredSameOrigin } from '@/server/request-origin';
import { boundedText } from '@/server/ai/python-offline';
import { privateCoreOrigin } from '@/server/python-core';

const headers = { 'Cache-Control': 'no-store' };
const unavailable = (status: number) =>
  Response.json({ error: 'Local catalog unavailable' }, { status, headers });

export async function POST(request: Request) {
  if (!configuredSameOrigin(request, process.env.NEXT_PUBLIC_APP_URL)) return unavailable(403);
  if (request.headers.get('content-type')?.split(';')[0]?.trim() !== 'application/json')
    return unavailable(400);
  try {
    const supabase = await createSupabaseServerClient();
    const { data: { user }, error } = await supabase.auth.getUser();
    if (error || !user?.email_confirmed_at) return unavailable(401);
    if(request.headers.get('X-ThinkFrame-Actor')!==user.id)return unavailable(409);
    const { data: { session }, error: sessionError } = await supabase.auth.getSession();
    if (sessionError || session?.user.id !== user.id) return unavailable(401);

    const response = await fetch(new URL('/v1/models/discover',
      privateCoreOrigin(process.env.PYTHON_CORE_URL ?? '')), {
      method: 'POST', redirect: 'error', cache: 'no-store',
      signal: AbortSignal.any([request.signal, AbortSignal.timeout(35000)]),
      headers: { Authorization: 'Bearer ' + session.access_token, 'Content-Type': 'application/json' },
    });
    if (!response.ok) {
      await response.body?.cancel();
      return unavailable(response.status === 403 ? 403 : 503);
    }
    const models = JSON.parse(await boundedText(response, 4 * 1024 * 1024));
    if (!Array.isArray(models)) return unavailable(502);
    return Response.json(models.map(({ model_id, alias, engine, format, architecture,
      context_length, size_bytes, quantization, projector_count }) => ({
        model_id, alias, engine, format, architecture, context_length, size_bytes, quantization,
        projectors: Number.isSafeInteger(projector_count) ? projector_count : 0,
      })), { headers });
  } catch {
    return unavailable(503);
  }
}
