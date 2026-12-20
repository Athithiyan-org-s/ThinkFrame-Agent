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
    const publish = command.operation === 'publish';
    if ((publish ? typeof command.artifact_id !== 'string' : command.operation !== 'read') || typeof command.workspace_id !== 'string' ||
        typeof command.objective_id !== 'string') return unavailable(400);
    const supabase = await createSupabaseServerClient();
    const { data: { user }, error } = await supabase.auth.getUser();
    if (error || !user?.email_confirmed_at) return unavailable(401);
    const { data: { session }, error: sessionError } = await supabase.auth.getSession();
    if (sessionError || session?.user.id !== user.id) return unavailable(401);

    const call = (payload: object) => fetch(
      new URL('/v1/aai/artifacts', privateCoreOrigin(process.env.PYTHON_CORE_URL ?? '')),
      {
        method: 'POST', body: JSON.stringify(payload), redirect: 'error', cache: 'no-store',
        signal: AbortSignal.any([request.signal, AbortSignal.timeout(25000)]),
        headers: { Authorization: 'Bearer ' + session.access_token, 'Content-Type': 'application/json' },
      },
    );
    const response = await call({ operation: 'read', workspace_id: command.workspace_id,
      objective_id: command.objective_id, limit: publish ? 50 : command.limit });
    if (!response.ok) {
      await response.body?.cancel();
      return unavailable([400, 401, 403, 404, 409, 413, 429].includes(response.status) ? response.status : 503);
    }
    const value = JSON.parse(await boundedText(response, 1024 * 1024));
    if (!Array.isArray(value) || value.some(row => !row || row.actor_id !== user.id ||
        row.workspace_id !== command.workspace_id || row.objective_id !== command.objective_id ||
        typeof row.id !== 'string' || typeof row.title !== 'string')) return unavailable(502);
    if (publish) {
      const item = value.find(row => row.id === command.artifact_id);
      if (!item || !['draft', 'published'].includes(item.status)) return unavailable(409);
      const upstream = await call({ operation: 'publish', workspace_id: command.workspace_id,
        artifact_id: item.id });
      if (!upstream.ok) {
        await upstream.body?.cancel();
        return unavailable(503);
      }
      const receipt = JSON.parse(await boundedText(upstream, 4096));
      if (!['PUBLISHED', 'ALREADY_PUBLISHED'].includes(receipt.outcome) ||
          (receipt.outcome === 'PUBLISHED' && receipt.artifact_id !== item.id) ||
          typeof receipt.receipt_digest !== 'string' ||
          !/^[a-f0-9]{64}$/.test(receipt.receipt_digest)) return unavailable(409);
      return Response.json({ id: item.id, receipt: receipt.receipt_digest }, { headers });
    }
    return Response.json(value.filter(row => ['draft', 'published'].includes(row.status))
      .map(({ id, title, status, content, created_at, publication_receipt_digest }) => ({ id, title, status, content, created_at, receipt: publication_receipt_digest })), { headers });
  } catch {
    return unavailable(503);
  }
}
