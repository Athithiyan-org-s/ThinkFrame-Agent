import { z } from 'zod';
import { sessionToken } from '@/server/ai/python-offline';
import { privateCoreOrigin } from '@/server/python-core';
import { configuredSameOrigin } from '@/server/request-origin';

const maxBytes = 32 * 1024 * 1024;
const noStore = { 'Cache-Control': 'private, no-store' };
function error(status: number) {
  return Response.json({ error: 'Private media operation unavailable.' }, { status, headers: noStore });
}

async function transfer(request: Request) {
  if (process.env.THINKFRAME_MEDIA_STORAGE_ENABLED !== 'true') return error(404);
  if (request.method !== 'GET' && !configuredSameOrigin(request, process.env.NEXT_PUBLIC_APP_URL))
    return error(403);
  const query = new URL(request.url).searchParams;
  const workspace = z.string().uuid().safeParse(query.get('workspace'));
  const upload = request.method === 'POST';
  const name = query.get('name');
  if (!workspace.success || query.size !== (upload ? 1 : 2) ||
      (!upload && (!name || !/^[0-9a-f-]{36}\.[a-z0-9]{2,4}$/.test(name)))) return error(400);
  try {
    const token = await sessionToken();
    if (!token) return error(401);
    const target = new URL('/internal/workspaces/' + workspace.data + '/media-file',
      privateCoreOrigin(process.env.PYTHON_CORE_URL ?? ''));
    const headers = new Headers({ Authorization: 'Bearer ' + token });
    if (upload) {
      const title = request.headers.get('x-media-title');
      if (!title || title.length > 640 || !request.body) return error(400);
      if (Number(request.headers.get('content-length')) > maxBytes) return error(413);
      headers.set('x-media-title', title);
      headers.set('content-type', request.headers.get('content-type') ?? '');
    } else {
      target.searchParams.set('name', name!);
    }
    const options: RequestInit & { duplex?: 'half' } = {
      method: request.method, headers, redirect: 'error', cache: 'no-store',
      signal: AbortSignal.any([request.signal, AbortSignal.timeout(60000)]),
      ...(upload ? { body: request.body, duplex: 'half' as const } : {}),
    };
    const result = await fetch(target, options);
    if (request.method === 'GET' && result.status === 200) {
      const size = Number(result.headers.get('content-length'));
      if (result.body && Number.isSafeInteger(size) && size > 0 && size <= maxBytes)
        return new Response(result.body, { headers: {
          ...noStore, 'Content-Type': result.headers.get('content-type') ?? 'application/octet-stream',
          'Content-Length': String(size), 'Content-Disposition': 'attachment',
          'Content-Security-Policy': "default-src 'none'; sandbox", 'X-Content-Type-Options': 'nosniff',
        } });
    }
    await result.body?.cancel();
    if (request.method !== 'GET' && result.status === 204) return new Response(null, { status: 204, headers: noStore });
    return error([400, 401, 403, 404, 409, 413, 422, 429, 503].includes(result.status) ? result.status : 502);
  } catch {
    return error(503);
  }
}

export { transfer as GET, transfer as POST, transfer as DELETE };
