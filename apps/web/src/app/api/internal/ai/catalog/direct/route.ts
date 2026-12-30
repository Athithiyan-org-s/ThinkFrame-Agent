import { pythonPrimary } from '@/server/python-primary';
import { directProviderIdSchema } from '@ai-platform/contracts';
import { jsonError, jsonSuccess } from '@ai-platform/shared';
import { requestIdFor } from '@/server/http';
import { getServerEnv } from '@/server/env.server';
import { isCatalogRefreshAuthorized } from '@/server/ai/refresh-auth';
import {
  createDirectCatalogAdapter,
  DirectCatalogError,
  readPythonDeepSeekCatalog,
  readPythonGeminiCatalog,
  readPythonGroqCatalog,
} from '@/server/ai/direct-catalog';

import { privateCoreOrigin } from '@/server/python-core';
import { publishDirectRegistry } from '@/server/ai/registry';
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
    if (!env.AI_DIRECT_DISCOVERY_ENABLED) {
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
    const params = new URL(request.url).searchParams;
    const provider = directProviderIdSchema.safeParse(params.get('provider'));
    if (!provider.success || params.getAll('provider').length !== 1) {
      return error('INVALID_PROVIDER', 'Unknown direct provider.', 400);
    }
    // Provider keys and endpoints are server-controlled, never supplied by a
    // workspace user. This endpoint does not accept model or prompt input.
    const pythonEnabled = {
      groq: process.env.PYTHON_GROQ_DISCOVERY_ENABLED === 'true',
      gemini: process.env.PYTHON_GEMINI_DISCOVERY_ENABLED === 'true',
      deepseek: process.env.PYTHON_DEEPSEEK_DISCOVERY_ENABLED === 'true',
    };
    const usePython = pythonEnabled[provider.data];
    if (
      !usePython &&
      (provider.data === 'deepseek' ||
        (provider.data === 'gemini' &&
          process.env.PYTHON_VAULT_CATALOG_ENABLED === 'true'))
    ) {
      return error('NOT_FOUND', 'Private catalog unavailable.', 404);
    }
    if (
      env.AI_PERSISTENT_CATALOG_ENABLED &&
      process.env.PYTHON_CATALOG_MAINTENANCE_ENABLED === 'true'
    ) {
      if (!usePython)
        return error('NOT_FOUND', 'Private catalog unavailable.', 404);
      return runPythonCatalogMaintenance(request, requestId, provider.data);
    }
    if (pythonPrimary())
      return error('NOT_FOUND', 'Legacy direct catalog disabled.', 404);
    const readPythonCatalog = {
      groq: readPythonGroqCatalog,
      gemini: readPythonGeminiCatalog,
      deepseek: readPythonDeepSeekCatalog,
    }[provider.data];
    const catalog = usePython
      ? await readPythonCatalog(
          privateCoreOrigin(process.env.PYTHON_CORE_URL ?? ''),
          request.headers.get('authorization')!,
          request.signal,
        )
      : await createDirectCatalogAdapter(
          provider.data,
          provider.data === 'gemini'
            ? env.GOOGLE_GENERATIVE_AI_API_KEY
            : env.GROQ_API_KEY,
        ).discover(request.signal);
    if (env.AI_PERSISTENT_CATALOG_ENABLED) {
      const publication = await publishDirectRegistry(catalog, provider.data);
      if (publication.status === 'cooldown') {
        return error('PROVIDER_RATE_LIMITED', 'Catalog refresh cooldown.', 429);
      }
    }
    const response = jsonSuccess(
      {
        ...catalog,
        inferenceEnabled: false,
        catalogSource: env.AI_PERSISTENT_CATALOG_ENABLED
          ? 'registry'
          : 'direct-list',
      },
      { requestId },
    );
    response.headers.set('Cache-Control', 'no-store');
    return response;
  } catch (cause) {
    if (cause instanceof DirectCatalogError) {
      const status = cause.code === 'PROVIDER_RATE_LIMITED' ? 429 : 503;
      return error(cause.code, 'Direct catalog unavailable.', status);
    }
    return error('CATALOG_UNAVAILABLE', 'Direct catalog unavailable.', 503);
  }
}
