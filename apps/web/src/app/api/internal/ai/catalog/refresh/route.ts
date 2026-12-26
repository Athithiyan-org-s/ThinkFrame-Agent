import { pythonPrimary } from '@/server/python-primary';
import { jsonError, jsonSuccess } from '@ai-platform/shared';
import { requestIdFor } from '@/server/http';
import { getServerEnv } from '@/server/env.server';
import { isCatalogRefreshAuthorized } from '@/server/ai/refresh-auth';
import { refreshRegistry } from '@/server/ai/registry';
import { runPythonCatalogMaintenance } from '@/server/python-catalog-maintenance';

export const runtime = 'nodejs';
export const dynamic = 'force-dynamic';

export async function POST(request: Request) {
  const requestId = requestIdFor(request);
  const error = (code: string, message: string, status: number) => {
    const response = jsonError(code, message, status, { requestId });
    response.headers.set('Cache-Control', 'no-store');
    return response;
  };

  try {
    const env = getServerEnv();
    if (!env.AI_PERSISTENT_CATALOG_ENABLED) {
      return error('NOT_FOUND', 'Not found.', 404);
    }
    if (
      !isCatalogRefreshAuthorized(
        request.headers.get('authorization'),
        env.AI_CATALOG_REFRESH_SECRET,
      )
    ) {
      return error('UNAUTHORIZED', 'Unauthorized.', 401);
    }
    // No caller-supplied provider URL, catalog payload, account or credential.
    if (process.env.PYTHON_CATALOG_MAINTENANCE_ENABLED === 'true') {
      return runPythonCatalogMaintenance(request, requestId);
    }
    if (pythonPrimary())
      return error('NOT_FOUND', 'Legacy catalog publication disabled.', 404);
    const result = await refreshRegistry();
    if (result.status === 'cooldown') {
      return error('CATALOG_COOLDOWN', 'Catalog refresh rate limited.', 429);
    }
    const response = jsonSuccess(result, { requestId });
    response.headers.set('Cache-Control', 'no-store');
    return response;
  } catch {
    return error('CATALOG_UNAVAILABLE', 'Catalog refresh unavailable.', 503);
  }
}
