import { jsonError, jsonSuccess } from '@ai-platform/shared';
import { z } from 'zod';
import { requestIdFor } from '@/server/http';
import { configuredSameOrigin } from '@/server/request-origin';
import { createSupabaseServerClient } from '@/server/supabase/server';
import {
  readConnectionMutation,
  requestGeminiConnection,
} from '@/server/ai/gemini-connection';

export const dynamic = 'force-dynamic';
export const runtime = 'nodejs';

async function handle(request: Request, method: 'GET' | 'PUT' | 'DELETE' | 'POST') {
  const requestId = requestIdFor(request);
  const error = (code: string, message: string, status: number) => {
    const response = jsonError(code, message, status, { requestId });
    response.headers.set('Cache-Control', 'no-store');
    return response;
  };
  try {
    if (process.env.PYTHON_GEMINI_BYOK_ENABLED !== 'true' && method !== 'GET' && method !== 'DELETE')
      return error('NOT_FOUND', 'Gemini connection is unavailable.', 404);
    const url = new URL(request.url);
    const workspace = z
      .string()
      .uuid()
      .safeParse(url.searchParams.get('workspaceId'));
    if (!workspace.success || [...url.searchParams.keys()].length !== 1)
      return error('INVALID_QUERY', 'Invalid workspace selection.', 400);
    // Cookie-authenticated writes require an exact same-origin browser request.
    if (
      method !== 'GET' &&
      !configuredSameOrigin(request, process.env.NEXT_PUBLIC_APP_URL)
    )
      return error('FORBIDDEN', 'Connection request denied.', 403);
    const supabase = await createSupabaseServerClient();
    const {
      data: { user },
      error: userError,
    } = await supabase.auth.getUser();
    if (userError || !user || !user.email_confirmed_at)
      return error('UNAUTHORIZED', 'A verified account is required.', 401);
    const expectedActor = request.headers.get('x-thinkframe-actor');
    if ((method !== 'GET' && expectedActor === null) || (expectedActor !== null && expectedActor !== user.id))
      return error('ACTOR_CHANGED', 'Your signed-in account changed. Read the connection again.', 409);
    const {
      data: { session },
      error: sessionError,
    } = await supabase.auth.getSession();
    if (sessionError || !session || session.user.id !== user.id)
      return error('UNAUTHORIZED', 'Unauthorized.', 401);

    const mutation =
      method === 'GET'
        ? undefined
        : await readConnectionMutation(request, method);
    if (mutation === null)
      return error('INVALID_BODY', 'Invalid connection request.', 400);
    const result = await requestGeminiConnection(
      process.env.PYTHON_CORE_URL ?? '',
      session.access_token,
      workspace.data,
      mutation,
    );
    if (result.status === 401)
      return error('UNAUTHORIZED', 'Unauthorized.', 401);
    if (result.status === 403)
      return error('FORBIDDEN', 'Connection access denied.', 403);
    if (result.status === 400)
      return error('INVALID_BODY', 'Invalid connection request.', 400);
    if (result.status === 409)
      return error('CONNECTION_CHANGED', 'Refresh connection status.', 409);
    if (result.status === 422)
      return error(
        'PROVIDER_CREDENTIAL_REJECTED',
        'Google rejected this key for Gemini Models API access. Check its API restrictions and project access.',
        422,
      );
    if (result.status === 424)
      return error(
        'MODEL_UNAVAILABLE',
        'The configured Gemini model is not listed with generateContent access for this project.',
        424,
      );
    if (result.status === 429)
      return error(
        'CONNECTION_COOLDOWN',
        'Wait before verifying again or replacing the key.',
        429,
      );
    if (result.status === 404)
      return error('NOT_FOUND', 'Gemini connection is unavailable.', 404);
    if (result.status !== 200 || !result.data)
      return error('UNAVAILABLE', 'Refresh connection status.', 503);
    const response = jsonSuccess(result.data, { requestId });
    response.headers.set('Cache-Control', 'no-store');
    return response;
  } catch {
    return error('UNAVAILABLE', 'Connection unavailable.', 503);
  }
}

export function GET(request: Request) {
  return handle(request, 'GET');
}

export function PUT(request: Request) {
  return handle(request, 'PUT');
}

export function DELETE(request: Request) {
  return handle(request, 'DELETE');
}

export function POST(request: Request) {
  return handle(request, 'POST');
}
