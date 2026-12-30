import {
  hubPreferenceCommandSchema,
  hubPreferencesSchema,
} from '@ai-platform/contracts';
import { createSupabaseServerClient } from '@/server/supabase/server';
import { privateCoreOrigin } from '@/server/python-core';
import { configuredSameOrigin } from '@/server/request-origin';
import { boundedText } from '@/server/ai/python-offline';

export const dynamic = 'force-dynamic';

function fail(status: number) {
  return Response.json(
    {
      error: {
        code: 'PREFERENCES_UNAVAILABLE',
        message: 'Request not completed.',
      },
    },
    { status, headers: { 'Cache-Control': 'no-store' } },
  );
}

async function preferences(request: Request, write: boolean) {
  if (
    process.env.PYTHON_GEMINI_BYOK_ENABLED === 'true' ||
    process.env.PYTHON_MODEL_HUB_ENABLED !== 'true' ||
    process.env.PYTHON_MODEL_HUB_PREFERENCES_ENABLED !== 'true'
  )
    return fail(404);
  if (new URL(request.url).search) return fail(400);
  // Reject cross-site browser writes before reading their bodies.
  if (write && !configuredSameOrigin(request, process.env.NEXT_PUBLIC_APP_URL))
    return fail(403);
  if (
    write &&
    request.headers.get('content-type')?.split(';', 1)[0] !== 'application/json'
  )
    return fail(400);
  try {
    const supabase = await createSupabaseServerClient();
    const {
      data: { user },
      error,
    } = await supabase.auth.getUser();
    if (error || !user?.email_confirmed_at) return fail(401);
    const {
      data: { session },
      error: sessionError,
    } = await supabase.auth.getSession();
    if (sessionError || session?.user.id !== user.id) return fail(401);
    let body: string | undefined;
    if (write) {
      try {
        const parsed = hubPreferenceCommandSchema.safeParse(
          JSON.parse(await boundedText(request, 4096)),
        );
        if (!parsed.success) return fail(400);
        body = JSON.stringify(parsed.data);
      } catch {
        return fail(400);
      }
    }
    const response = await fetch(
      new URL(
        '/v1/models/preferences',
        privateCoreOrigin(process.env.PYTHON_CORE_URL ?? ''),
      ),
      {
        method: write ? 'POST' : 'GET',
        headers: {
          Authorization: 'Bearer ' + session.access_token,
          ...(write ? { 'Content-Type': 'application/json' } : {}),
        },
        body,
        cache: 'no-store',
        redirect: 'error',
        signal: AbortSignal.timeout(12000),
      },
    );
    if (response.status !== 200)
      return fail(
        [400, 401, 403, 404, 413].includes(response.status)
          ? response.status
          : 503,
      );
    const parsed = hubPreferencesSchema.safeParse(
      JSON.parse(await boundedText(response, 128 * 1024)),
    );
    if (!parsed.success) return fail(502);
    return Response.json(
      { data: parsed.data },
      { headers: { 'Cache-Control': 'no-store' } },
    );
  } catch {
    return fail(503);
  }
}

export const GET = (request: Request) => preferences(request, false);
export const POST = (request: Request) => preferences(request, true);
