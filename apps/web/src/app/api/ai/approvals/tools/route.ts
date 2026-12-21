import { createSupabaseServerClient } from '@/server/supabase/server';
import { privateCoreOrigin } from '@/server/python-core';
import { configuredSameOrigin } from '@/server/request-origin';
import { boundedText } from '@/server/ai/python-offline';
import { approvalsAvailable } from '@/server/ai/python-approvals';
import { toolConsent, toolConsentCommand } from '@/lib/approvals';

const headers = { 'Cache-Control': 'no-store' };
const fail = (status: number) => Response.json({ error: 'Tool action unavailable' }, { status, headers });

export async function POST(request: Request) {
  if (!approvalsAvailable() || process.env.THINKFRAME_RUST_TOOLS_ENABLED !== 'true') return fail(404);
  if (!configuredSameOrigin(request, process.env.NEXT_PUBLIC_APP_URL)) return fail(403);
  if (request.headers.get('content-type')?.split(';')[0] !== 'application/json') return fail(400);
  try {
    const command = toolConsentCommand.parse(JSON.parse(await boundedText(request, 65536)));
    const supabase = await createSupabaseServerClient();
    const { data: { user }, error } = await supabase.auth.getUser();
    if (error || !user?.email_confirmed_at) return fail(401);
    const { data: { session } } = await supabase.auth.getSession();
    if (!session || session.user.id !== user.id) return fail(401);
    const execute = command.operation === 'execute_tool';
    const response = await fetch(new URL(execute ? '/v1/tools/execute' : '/v1/approvals',
      privateCoreOrigin(process.env.PYTHON_CORE_URL ?? '')), {
      method: 'POST', cache: 'no-store', redirect: 'error',
      signal: AbortSignal.any([request.signal, AbortSignal.timeout(15000)]),
      headers: { Authorization: 'Bearer ' + session.access_token, 'Content-Type': 'application/json' },
      body: JSON.stringify(execute ? { workspace_id: command.workspace_id, invocation_id: command.id,
        input: command.tool_input, name: command.tool_name, payload_digest: command.payload_digest } : command),
    });
    if (!response.ok) {
      await response.body?.cancel();
      return fail([400, 401, 403, 404, 409, 422, 429].includes(response.status) ? response.status : 503);
    }
    const raw = JSON.parse(await boundedText(response, 131072));
    if (execute) {
      if (raw?.invocation_id !== command.id || (raw.error === null) !== (raw.data != null)) return fail(502);
      return Response.json({ result: raw.data, error: raw.error }, { headers });
    }
    if (command.operation === 'list_tools') {
      const rows = toolConsent.array().max(50).parse(raw);
      if (rows.some(row => row.workspace_id !== command.workspace_id)) return fail(502);
      return Response.json(rows, { headers });
    }
    const row = toolConsent.parse(raw);
    if (row.workspace_id !== command.workspace_id || row.id !== command.id ||
        row.content_digest !== command.payload_digest ||
        (command.operation === 'approve_tool' || command.operation === 'reject_tool'
          ? row.reviewer_id !== user.id || row.requester_id === user.id : row.requester_id !== user.id))
      return fail(502);
    return Response.json(row, { headers });
  } catch {
    return fail(503);
  }
}
