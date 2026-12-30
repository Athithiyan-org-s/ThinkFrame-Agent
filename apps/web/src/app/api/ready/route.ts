import { pythonPrimary } from '@/server/python-primary';
import { getPublicEnv } from '@/server/env';
import { jsonSuccess, jsonError } from '@ai-platform/shared';
import { requestIdFor } from '@/server/http';
import { privateCoreOrigin } from '@/server/python-core';
import { boundedText } from '@/server/ai/python-offline';

export const dynamic = 'force-dynamic';

export async function GET(request: Request) {
  const requestId = requestIdFor(request);
  const notReady = () => {
    const response = jsonError(
      'NOT_READY',
      'A required application dependency is unavailable.',
      503,
      { requestId },
    );
    response.headers.set('Cache-Control', 'no-store');
    return response;
  };

  try {
    const env = getPublicEnv();
    const url = env.NEXT_PUBLIC_SUPABASE_URL;
    const key = env.NEXT_PUBLIC_SUPABASE_ANON_KEY;
    if (!url || !key) return notReady();

    const coreUrl = process.env.PYTHON_CORE_URL;
    if (coreUrl) {
      const upstream = await fetch(
        new URL('/ready', privateCoreOrigin(coreUrl)),
        {
          cache: 'no-store',
          redirect: 'error',
          signal: AbortSignal.timeout(6500),
        },
      );
      if (upstream.status !== 200) {
        await upstream.body?.cancel().catch(() => undefined);
        return notReady();
      }
      const result: unknown = JSON.parse(await boundedText(upstream, 1024));
      if (
        !result ||
        typeof result !== 'object' ||
        !('status' in result) ||
        result.status !== 'ready'
      )
        return notReady();
    } else {
      if (pythonPrimary()) return notReady();
      const endpoint = new URL('/rest/v1/', url);
      if (
        !['http:', 'https:'].includes(endpoint.protocol) ||
        endpoint.username ||
        endpoint.password
      )
        return notReady();

      // Probe the Data API's schema endpoint with the public key only.
      // Do not query tenant tables or use a service-role credential.
      const upstream = await fetch(endpoint, {
        headers: { apikey: key, Accept: 'application/openapi+json' },
        cache: 'no-store',
        redirect: 'error',
        signal: AbortSignal.timeout(3000),
      });
      if (upstream.body) await upstream.body.cancel();
      if (!upstream.ok) return notReady();
    }

    const response = jsonSuccess(
      {
        status: 'ready',
        checks: {
          environment: true,
          supabaseConfiguration: true,
          supabaseDataApi: true,
        },
      },
      { requestId },
    );
    response.headers.set('Cache-Control', 'no-store');
    return response;
  } catch {
    return notReady();
  }
}
