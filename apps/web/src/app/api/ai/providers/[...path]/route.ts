import { privateCoreOrigin } from '@/server/python-core';
import { readMutationBody, readTransportJson } from '@/server/python-json';
import { configuredSameOrigin } from '@/server/request-origin';
import { createSupabaseServerClient } from '@/server/supabase/server';
import { getActiveWorkspaceId } from '@/server/workspaces/active-workspace';

const headers = { 'Cache-Control': 'private, no-store' };
const fail = (status: number) => Response.json({ detail: 'Provider request unavailable' }, { status, headers });

async function handle(request: Request, context: { params: Promise<{ path: string[] }> }) {
  const path = (await context.params).path.join('/');
  const method = request.method;
  if (!/^(GET (policy|models|byok|usage)|PUT policy|POST (byok|chat|usage\/page)|DELETE byok\/[a-f0-9-]{36})$/.test(method + ' ' + path))
    return fail(404);
  if (method !== 'GET' && !configuredSameOrigin(request, process.env.NEXT_PUBLIC_APP_URL)) return fail(403);
  try {
    const client = await createSupabaseServerClient();
    const { data: { user }, error } = await client.auth.getUser();
    if (error || !user?.email_confirmed_at) return fail(401);
    const { data: { session }, error: sessionError } = await client.auth.getSession();
    if (sessionError || session?.user.id !== user.id) return fail(401);
    const actor=request.headers.get('X-ThinkFrame-Actor');
    const expected=request.headers.get('X-ThinkFrame-Workspace');
    if(actor!==user.id) return fail(409);
    const workspace=await getActiveWorkspaceId();
    if(!workspace||workspace!==expected) return fail(409);
    let streaming = false;
    let body: string | undefined;
    if (method === 'POST' || method === 'PUT') {
      if (request.headers.get('content-type')?.split(';')[0]?.trim() !== 'application/json') return fail(415);
      const parsed = await readMutationBody(request);
      if (!parsed.ok) return parsed.response;
      if (path === 'chat') {
        if (!workspace || parsed.body.workspace_id !== workspace) return fail(409);
        streaming = parsed.body.provider_key === 'local_llama_cpp' && parsed.body.stream === true;
        parsed.body.stream = streaming;
      }
      body = JSON.stringify(parsed.body);
    }
    const target = new URL('/v1/providers/' + path, privateCoreOrigin(process.env.PYTHON_CORE_URL ?? ''));
    if(path==='models'){
      target.searchParams.set('workspace_id',workspace);
    }
    const response = await fetch(target, {
      method, body, redirect: 'error', cache: 'no-store',
      signal: AbortSignal.any([request.signal, AbortSignal.timeout(75000)]),
      headers: { Authorization: 'Bearer ' + session.access_token, 'Content-Type': 'application/json' },
    });
    if (!response.ok && (response.status >= 500 || path.startsWith('byok'))) {
      await response.body?.cancel();
      return fail(response.status >= 500 ? 503 : response.status);
    }
    if (streaming && response.ok && response.body && response.headers.get('content-type')?.startsWith('text/event-stream'))
      return new Response(response.body, {headers:{...headers,'Content-Type':'text/event-stream','X-Accel-Buffering':'no'}});
    return Response.json(await readTransportJson(response, 524288), { status: response.status, headers });
  } catch {
    return fail(503);
  }
}

export { handle as GET, handle as PUT, handle as POST, handle as DELETE };
