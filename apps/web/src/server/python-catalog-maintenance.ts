// Retained scheduler URLs; discovery and publication are Python-owned.
import 'server-only';
import {
  directAiCatalogSchema,
  type DirectProviderId,
} from '@ai-platform/contracts';
import { jsonError, jsonSuccess } from '@ai-platform/shared';
import { z } from 'zod';
import { privateCoreOrigin } from './python-core';
import { boundedMaintenanceResponse } from './python-maintenance';

const publication = z
  .object({
    status: z.literal('published'),
    snapshotId: z.string().uuid(),
    totalDiscovered: z.number().int().min(0).max(2000),
    zeroPriceCandidates: z.number().int().min(0).max(2000),
    verifiedHostedFree: z.literal(0),
  })
  .strict()
  .refine((value) => value.zeroPriceCandidates <= value.totalDiscovered);
const direct = directAiCatalogSchema.extend({
  inferenceEnabled: z.literal(false),
  catalogSource: z.literal('registry'),
});

export async function runPythonCatalogMaintenance(
  request: Request,
  requestId: string,
  provider?: DirectProviderId,
) {
  const fail = (code: string, message: string, status: number) => {
    const response = jsonError(code, message, status, { requestId });
    response.headers.set('Cache-Control', 'no-store');
    return response;
  };
  if (process.env.PYTHON_GEMINI_BYOK_ENABLED === 'true')
    return fail('NOT_FOUND', 'Not found.', 404);
  try {
    const authorization = request.headers.get('authorization');
    if (!authorization) return fail('UNAUTHORIZED', 'Unauthorized.', 401);
    const path = provider
      ? '/internal/ai/catalog/direct/' + provider
      : '/internal/ai/catalog/refresh';
    const response = await fetch(
      new URL(
        path,
        privateCoreOrigin(process.env.PYTHON_MAINTENANCE_URL ?? ''),
      ),
      {
        method: 'POST',
        headers: { Authorization: authorization, 'x-request-id': requestId },
        cache: 'no-store',
        redirect: 'error',
        signal: AbortSignal.any([request.signal, AbortSignal.timeout(45_000)]),
      },
    );
    if (response.status !== 200) {
      await response.body?.cancel();
      if (response.status === 429)
        return fail(
          provider ? 'PROVIDER_RATE_LIMITED' : 'CATALOG_COOLDOWN',
          'Catalog refresh rate limited.',
          429,
        );
      if (response.status === 404) return fail('NOT_FOUND', 'Not found.', 404);
      if (response.status === 401)
        return fail('UNAUTHORIZED', 'Unauthorized.', 401);
      throw new Error('Catalog unavailable');
    }
    const raw = await boundedMaintenanceResponse(response, 8 * 1024 * 1024);
    const schema = provider ? direct : publication;
    const value = z
      .object({ requestId: z.literal(requestId), data: schema })
      .strict()
      .parse(raw);
    if (
      provider &&
      (!('models' in value.data) ||
        value.data.providerId !== provider ||
        value.data.totalDiscovered !== value.data.models.length ||
        new Set(value.data.models.map((model) => model.providerModelId))
          .size !== value.data.totalDiscovered)
    )
      throw new Error('Catalog identity mismatch');
    const result = jsonSuccess(value.data, { requestId });
    result.headers.set('Cache-Control', 'no-store');
    return result;
  } catch {
    // Unknown publication outcome: never call the legacy publisher.
    return fail('CATALOG_UNAVAILABLE', 'Catalog refresh unavailable.', 503);
  }
}
