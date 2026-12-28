import { checkJsonFields } from '@/lib/json-fields';
import {
  aiCatalogSchema,
  aiModalitySchema,
  type AiCatalog,
  type AiModel,
  type AiModality,
} from '@ai-platform/contracts';
import { z } from 'zod';
import { privateCoreOrigin } from '../python-core';

export const OPENROUTER_CATALOG = 'https://openrouter.ai/api/v1/models';
const MAX_BODY_BYTES = 8 * 1024 * 1024;
const MAX_MODELS = 2000;
const CACHE_MS = 60_000;

const upstreamModelSchema = z.object({
  id: z
    .string()
    .max(200)
    .regex(/^[a-zA-Z0-9._-]+\/[a-zA-Z0-9._:-]+$/),
  name: z.string().trim().min(1).max(200),
  architecture: z
    .object({
      input_modalities: z.array(z.string()).max(32).optional(),
      output_modalities: z.array(z.string()).max(32).optional(),
    })
    .optional(),
  context_length: z.number().int().positive().nullish(),
  pricing: z.record(z.string(), z.unknown()).optional(),
  expiration_date: z.string().nullish(),
});

export interface ProviderCatalogAdapter<Catalog = AiCatalog> {
  readonly providerId: string;
  discover(signal?: AbortSignal): Promise<Catalog>;
}

function modalities(values: string[] = []): AiModality[] {
  const result: AiModality[] = [];
  for (const value of values) {
    const parsed = aiModalitySchema.safeParse(value);
    if (parsed.success && !result.includes(parsed.data)) {
      result.push(parsed.data);
    }
  }
  return result;
}

// Exact decimal strings only. Never coerce blanks, negative sentinel values,
// scientific notation, nested pricing overrides or unknown units into zero.
function priceStatus(value: unknown) {
  if (typeof value !== 'string' || !/^\d+(?:\.\d+)?$/.test(value)) {
    return 'unknown';
  }
  return /^0+(?:\.0+)?$/.test(value) ? 'zero' : 'positive';
}

function classifyPricing(pricing: Record<string, unknown> = {}) {
  const values = Object.values(pricing).map(priceStatus);
  if (values.includes('positive')) return 'paid';
  if (
    priceStatus(pricing.prompt) === 'zero' &&
    priceStatus(pricing.completion) === 'zero' &&
    values.every((value) => value === 'zero')
  )
    return 'zero';
  return 'unknown';
}

export function normalizeOpenRouterCatalog(
  payload: unknown,
  now = new Date(),
): AiCatalog {
  const envelope = z
    .object({ data: z.array(z.unknown()).max(MAX_MODELS) })
    .parse(payload);
  const models: AiModel[] = [];
  const seen = new Set<string>();
  const duplicates = new Set<string>();
  const discoveredAt = now.toISOString();

  for (const item of envelope.data) {
    const parsed = upstreamModelSchema.safeParse(item);
    if (!parsed.success) continue;
    const model = parsed.data;
    if (seen.has(model.id)) {
      duplicates.add(model.id);
      continue;
    }
    seen.add(model.id);
    const price = classifyPricing(model.pricing);
    const inputModalities = modalities(model.architecture?.input_modalities);
    const outputModalities = modalities(model.architecture?.output_modalities);
    const expiry = model.expiration_date
      ? Date.parse(model.expiration_date)
      : null;
    const active =
      expiry === null || (Number.isFinite(expiry) && expiry > now.getTime());
    // Candidate, not an entitlement: even a zero-price free variant can be
    // unavailable or subject to account, policy and quota restrictions.
    const candidate =
      model.id.endsWith(':free') &&
      price === 'zero' &&
      active &&
      inputModalities.includes('text') &&
      outputModalities.includes('text');
    models.push({
      providerId: 'openrouter',
      providerModelId: model.id,
      displayName: model.name,
      inputModalities,
      outputModalities,
      contextWindow: model.context_length ?? null,
      accessClass: price === 'paid' ? 'paid' : 'unknown',
      catalogZeroPriceCandidate: candidate,
      discoveredAt,
      evidenceUrl: OPENROUTER_CATALOG,
      verificationStatus: 'unknown',
      freeEligible: false,
      commercialUse: 'unknown',
      paymentMethodRequired: 'unknown',
    });
  }

  // Conflicting duplicate IDs must not become candidates.
  const unique = models.filter(
    (model) => !duplicates.has(model.providerModelId),
  );
  unique.sort((left, right) =>
    left.providerModelId.localeCompare(right.providerModelId),
  );
  return aiCatalogSchema.parse({
    discoveredAt,
    totalDiscovered: unique.length,
    zeroPriceCandidates: unique.filter(
      (model) => model.catalogZeroPriceCandidate,
    ).length,
    verifiedHostedFree: 0,
    models: unique,
  });
}

export async function boundedJson(response: Response): Promise<unknown> {
  const reader = response.body?.getReader();
  if (!reader) throw new Error('Catalog response body missing');
  const decoder = new TextDecoder();
  let bytes = 0;
  let text = '';
  try {
    while (true) {
      const chunk = await reader.read();
      if (chunk.done) break;
      bytes += chunk.value.byteLength;
      if (bytes > MAX_BODY_BYTES) {
        await reader.cancel();
        throw new Error('Catalog response too large');
      }
      text += decoder.decode(chunk.value, { stream: true });
    }
    text += decoder.decode();
    checkJsonFields(text);
    return JSON.parse(text) as unknown;
  } finally {
    reader.releaseLock();
  }
}

export function createOpenRouterCatalogAdapter(
  transport: typeof fetch = fetch,
): ProviderCatalogAdapter {
  return {
    providerId: 'openrouter',
    async discover(signal) {
      const timeout = AbortSignal.timeout(8000);
      const response = await transport(OPENROUTER_CATALOG, {
        method: 'GET',
        headers: { Accept: 'application/json' },
        redirect: 'error',
        cache: 'no-store',
        signal: signal ? AbortSignal.any([signal, timeout]) : timeout,
      });
      if (!response.ok) {
        await response.body?.cancel();
        throw new Error('Provider catalog unavailable');
      }
      return normalizeOpenRouterCatalog(await boundedJson(response));
    },
  };
}

// The private core accepts only the operator credential, never a user token.
export function createPythonOpenRouterCatalogAdapter(
  origin: string,
  operatorSecret: string | undefined,
  transport: typeof fetch = fetch,
): ProviderCatalogAdapter {
  return {
    providerId: 'openrouter',
    async discover(signal) {
      if (
        !operatorSecret ||
        operatorSecret.length < 32 ||
        operatorSecret.length > 1017 ||
        !/^[!-~]+$/.test(operatorSecret)
      ) {
        throw new Error('Provider catalog unavailable');
      }
      const timeout = AbortSignal.timeout(10_000);
      const response = await transport(
        new URL('/v1/internal/catalog/openrouter', privateCoreOrigin(origin)),
        {
          method: 'GET',
          headers: { Authorization: 'Bearer ' + operatorSecret },
          redirect: 'error',
          cache: 'no-store',
          signal: signal ? AbortSignal.any([signal, timeout]) : timeout,
        },
      );
      if (!response.ok) {
        await response.body?.cancel();
        throw new Error('Provider catalog unavailable');
      }
      const catalog = aiCatalogSchema.parse(await boundedJson(response));
      if (
        catalog.models.length > MAX_MODELS ||
        catalog.totalDiscovered !== catalog.models.length ||
        new Set(catalog.models.map((model) => model.providerModelId)).size !==
          catalog.totalDiscovered ||
        catalog.zeroPriceCandidates !==
          catalog.models.filter((model) => model.catalogZeroPriceCandidate)
            .length ||
        catalog.models.some(
          (model) =>
            model.evidenceUrl !== OPENROUTER_CATALOG ||
            model.discoveredAt !== catalog.discoveredAt ||
            (model.catalogZeroPriceCandidate &&
              (model.accessClass !== 'unknown' ||
                !model.providerModelId.endsWith(':free') ||
                !model.inputModalities.includes('text') ||
                !model.outputModalities.includes('text'))),
        )
      ) {
        throw new Error('Provider catalog unavailable');
      }
      // Match the legacy API ordering before pagination.
      catalog.models.sort((a, b) =>
        a.providerModelId.localeCompare(b.providerModelId),
      );
      return catalog;
    },
  };
}

// Global public metadata only; do not cache per-user data or failed refreshes.
// No stale fallback, no credentials, no inference transport.
export function createCatalogService(adapter: ProviderCatalogAdapter) {
  let cache: { catalog: AiCatalog; expiresAt: number } | undefined;
  let pending: Promise<AiCatalog> | undefined;
  return {
    async discover(): Promise<AiCatalog> {
      if (cache && cache.expiresAt > Date.now()) return cache.catalog;
      if (pending) return pending;
      pending = adapter
        .discover()
        .then((catalog) => {
          cache = { catalog, expiresAt: Date.now() + CACHE_MS };
          return catalog;
        })
        .finally(() => {
          pending = undefined;
        });
      return pending;
    },
  };
}

const legacyProviderCatalog = createCatalogService(
  createOpenRouterCatalogAdapter(),
);
const pythonProviderCatalog = createCatalogService({
  providerId: 'openrouter',
  discover(signal) {
    return createPythonOpenRouterCatalogAdapter(
      process.env.PYTHON_CORE_URL ?? '',
      process.env.AI_CATALOG_REFRESH_SECRET,
    ).discover(signal);
  },
});

// A failing enabled Python route must never fall back to an external request.
export const providerCatalog = {
  discover() {
    return (
      process.env.PYTHON_OPENROUTER_DISCOVERY_ENABLED === 'true'
        ? pythonProviderCatalog
        : legacyProviderCatalog
    ).discover();
  },
};
