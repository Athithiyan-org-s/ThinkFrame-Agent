import { jsonError, jsonSuccess } from '@ai-platform/shared';
import { requestIdFor } from '@/server/http';
import { createSupabaseServerClient } from '@/server/supabase/server';
import { readPythonUsage } from '@/server/workspaces/python-usage';

export const dynamic = 'force-dynamic';
export const runtime = 'nodejs';

export async function GET(request: Request) {
  const requestId = requestIdFor(request);
  const error = (code: string, message: string, status: number) => {
    const response = jsonError(code, message, status, { requestId });
    response.headers.set('Cache-Control', 'no-store');
    return response;
  };
  try {
    if (process.env.PYTHON_USAGE_READS_ENABLED !== 'true')
      return error('NOT_FOUND', 'Not found.', 404);
    const supabase = await createSupabaseServerClient();
    const {
      data: { user },
      error: userError,
    } = await supabase.auth.getUser();
    if (userError || !user || !user.email_confirmed_at)
      return error('UNAUTHORIZED', 'A verified account is required.', 401);
    const {
      data: { session },
      error: sessionError,
    } = await supabase.auth.getSession();
    if (sessionError || !session || session.user.id !== user.id)
      return error('UNAUTHORIZED', 'Unauthorized.', 401);
    const result = await readPythonUsage(
      process.env.PYTHON_CORE_URL ?? '',
      session.access_token,
      new URL(request.url).searchParams,
    );
    if (result.status === 401)
      return error('UNAUTHORIZED', 'Unauthorized.', 401);
    if (result.status === 403)
      return error('FORBIDDEN', 'Usage access denied.', 403);
    if (result.status === 400)
      return error('INVALID_QUERY', 'Invalid usage range or cursor.', 400);
    if (result.status !== 200)
      return error('UNAVAILABLE', 'Usage unavailable.', result.status);
    const response = jsonSuccess(result.data, { requestId });
    response.headers.set('Cache-Control', 'no-store');
    return response;
  } catch {
    return error('UNAVAILABLE', 'Usage unavailable.', 503);
  }
}
