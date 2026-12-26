import {
  directAiCatalogSchema,
  type DirectAiCatalog,
  type DirectAiModel,
  type DirectProviderId,
} from '@ai-platform/contracts';
import { z } from 'zod';
import { boundedJson, type ProviderCatalogAdapter } from './catalog';

const GEMINI_MODELS = 'https://generativelanguage.googleapis.com/v1beta/models';
const GROQ_MODELS = 'https://api.groq.com/openai/v1/models';
const DEEPSEEK_MODELS = 'https://api.deepseek.com/models';
const directEvidenceUrls = {
  gemini: GEMINI_MODELS,
  groq: GROQ_MODELS,
  deepseek: DEEPSEEK_MODELS,
} as const;
const MAX_MODELS = 2000;
const MAX_PAGES = 10;

const tokenLimit = z.number().int().positive().nullish();
const geminiModel = z.object({
  name: z
    .string()
    .max(200)
    .regex(/^models\/[a-zA-Z0-9._-]+$/),
  displayName: z.string().trim().min(1).max(200).optional(),
  inputTokenLimit: tokenLimit,
  outputTokenLimit: tokenLimit,
  supportedGenerationMethods: z
    .array(z.string().min(1).max(80))
    .max(32)
    .optional(),
});
const groqModel = z.object({
  id: z
    .string()
    .min(1)
    .max(200)
    .regex(/^[a-zA-Z0-9._:/-]+$/),
  active: z.boolean().optional(),
  context_window: tokenLimit,
  max_completion_tokens: tokenLimit,
});

const geminiPage = z.object({
  models: z.array(z.unknown()).max(MAX_MODELS).default([]),
  nextPageToken: z.string().min(1).max(2048).optional(),
});
const groqPage = z.object({
  data: z.array(z.unknown()).max(MAX_MODELS),
});

export class DirectCatalogError extends Error {
  constructor(
    public readonly code:
      | 'CREDENTIAL_MISSING'
      | 'PROVIDER_AUTH_FAILED'
      | 'PROVIDER_RATE_LIMITED'
      | 'PROVIDER_UNAVAILABLE',
  ) {
    super(code);
    this.name = 'DirectCatalogError';
  }
}

function metadata(
  providerId: DirectProviderId,
  providerModelId: string,
  displayName: string,
  discoveredAt: string,
): DirectAiModel {
  return {
    providerId,
    providerModelId,
    displayName,
    inputModalities: [],
    outputModalities: [],
    contextWindow: null,
    inputTokenLimit: null,
    outputTokenLimit: null,
    reportedMethods: [],
    accessClass: 'unknown',
    catalogZeroPriceCandidate: false,
    discoveredAt,
    evidenceUrl: directEvidenceUrls[providerId],
    verificationStatus: 'unknown',
    freeEligible: false,
    commercialUse: 'unknown',
    paymentMethodRequired: 'unknown',
  };
}

function deduplicate(models: DirectAiModel[]) {
  const unique = new Map<string, DirectAiModel>();
  const duplicates = new Set<string>();
  for (const model of models) {
    if (unique.has(model.providerModelId)) {
      duplicates.add(model.providerModelId);
    }
    unique.set(model.providerModelId, model);
  }
  const filtered = [...unique.values()].filter(
    (model) => !duplicates.has(model.providerModelId),
  );
  filtered.sort((a, b) => a.providerModelId.localeCompare(b.providerModelId));
  return filtered;
}

async function listPage(
  transport: typeof fetch,
  url: URL,
  headers: Record<string, string>,
  signal: AbortSignal,
) {
  const response = await transport(url, {
    method: 'GET',
    headers: { Accept: 'application/json', ...headers },
    signal,
    redirect: 'error',
    cache: 'no-store',
  });
  if (!response.ok) {
    await response.body?.cancel();
    if (response.status === 401 || response.status === 403) {
      throw new DirectCatalogError('PROVIDER_AUTH_FAILED');
    }
    if (response.status === 429) {
      throw new DirectCatalogError('PROVIDER_RATE_LIMITED');
    }
    throw new DirectCatalogError('PROVIDER_UNAVAILABLE');
  }
  return boundedJson(response);
}

async function discoverGemini(
  transport: typeof fetch,
  key: string,
  signal: AbortSignal,
  discoveredAt: string,
) {
  const models: DirectAiModel[] = [];
  const tokens = new Set<string>();
  let token: string | undefined;
  let total = 0;
  for (let page = 0; page < MAX_PAGES; page += 1) {
    const url = new URL(GEMINI_MODELS);
    url.searchParams.set('pageSize', '200');
    if (token) url.searchParams.set('pageToken', token);
    const payload = await listPage(
      transport,
      url,
      { 'x-goog-api-key': key },
      signal,
    );
    const parsed = geminiPage.parse(payload);
    total += parsed.models.length;
    if (total > MAX_MODELS) {
      throw new DirectCatalogError('PROVIDER_UNAVAILABLE');
    }
    for (const item of parsed.models) {
      const model = geminiModel.safeParse(item);
      if (!model.success) continue;
      const value = model.data;
      const entry = metadata(
        'gemini',
        value.name,
        value.displayName ?? value.name,
        discoveredAt,
      );
      // Methods are reported, not translated into unverified modalities.
      const methods = value.supportedGenerationMethods ?? [];
      entry.reportedMethods = [...new Set(methods)];
      entry.inputTokenLimit = value.inputTokenLimit ?? null;
      entry.outputTokenLimit = value.outputTokenLimit ?? null;
      models.push(entry);
    }
    token = parsed.nextPageToken;
    if (!token) return models;
    if (tokens.has(token)) {
      throw new DirectCatalogError('PROVIDER_UNAVAILABLE');
    }
    tokens.add(token);
  }
  throw new DirectCatalogError('PROVIDER_UNAVAILABLE');
}

async function discoverGroq(
  transport: typeof fetch,
  key: string,
  signal: AbortSignal,
  discoveredAt: string,
) {
  const payload = await listPage(
    transport,
    new URL(GROQ_MODELS),
    { Authorization: 'Bearer ' + key },
    signal,
  );
  const models: DirectAiModel[] = [];
  for (const item of groqPage.parse(payload).data) {
    const model = groqModel.safeParse(item);
    if (!model.success || model.data.active === false) continue;
    const value = model.data;
    const entry = metadata('groq', value.id, value.id, discoveredAt);
    entry.contextWindow = value.context_window ?? null;
    entry.outputTokenLimit = value.max_completion_tokens ?? null;
    models.push(entry);
  }
  return models;
}

// Direct account metadata is never mixed into the OpenRouter registry.
// The operator can discover only, not reserve quota or execute generation.
export function createDirectCatalogAdapter(
  providerId: DirectProviderId,
  key: string | undefined,
  transport: typeof fetch = fetch,
): ProviderCatalogAdapter<DirectAiCatalog> {
  return {
    providerId,
    async discover(signal) {
      // DeepSeek must use the private Python adapter and Vault boundary.
      if (providerId === 'deepseek') {
        throw new DirectCatalogError('PROVIDER_UNAVAILABLE');
      }
      if (!key || !key.trim() || /[\r\n]/.test(key)) {
        throw new DirectCatalogError('CREDENTIAL_MISSING');
      }
      const timeout = AbortSignal.timeout(8000);
      const bounded = signal ? AbortSignal.any([signal, timeout]) : timeout;
      const discoveredAt = new Date().toISOString();
      try {
        const records =
          providerId === 'gemini'
            ? await discoverGemini(transport, key, bounded, discoveredAt)
            : await discoverGroq(transport, key, bounded, discoveredAt);
        const models = deduplicate(records);
        return directAiCatalogSchema.parse({
          providerId,
          discoveredAt,
          totalDiscovered: models.length,
          zeroPriceCandidates: 0,
          verifiedHostedFree: 0,
          models,
        });
      } catch (error) {
        if (error instanceof DirectCatalogError) throw error;
        throw new DirectCatalogError('PROVIDER_UNAVAILABLE');
      }
    },
  };
}

async function readPythonDirect(
  providerId: DirectProviderId,
  origin: URL,
  operatorAuthorization: string,
  signal: AbortSignal,
): Promise<DirectAiCatalog> {
  const url = new URL('/v1/internal/catalog/' + providerId, origin);
  const response = await fetch(url, {
    headers: { Authorization: operatorAuthorization },
    redirect: 'error',
    cache: 'no-store',
    signal: AbortSignal.any([signal, AbortSignal.timeout(10_000)]),
  });
  const payload = await boundedJson(response);
  if (!response.ok) {
    const known = z
      .object({
        detail: z.enum([
          'CREDENTIAL_MISSING',
          'PROVIDER_AUTH_FAILED',
          'PROVIDER_RATE_LIMITED',
          'PROVIDER_UNAVAILABLE',
        ]),
      })
      .safeParse(payload);
    throw new DirectCatalogError(
      known.success ? known.data.detail : 'PROVIDER_UNAVAILABLE',
    );
  }
  const catalog = directAiCatalogSchema.parse(payload);
  const evidenceUrl = directEvidenceUrls[providerId];
  if (
    catalog.providerId !== providerId ||
    catalog.models.some(
      (model) =>
        model.providerId !== providerId ||
        model.discoveredAt !== catalog.discoveredAt ||
        model.evidenceUrl !== evidenceUrl,
    ) ||
    catalog.totalDiscovered !== catalog.models.length ||
    new Set(catalog.models.map((model) => model.providerModelId)).size !==
      catalog.totalDiscovered
  ) {
    throw new DirectCatalogError('PROVIDER_UNAVAILABLE');
  }
  catalog.models.sort((a, b) =>
    a.providerModelId.localeCompare(b.providerModelId),
  );
  return catalog;
}

export function readPythonGroqCatalog(
  origin: URL,
  operatorAuthorization: string,
  signal: AbortSignal,
): Promise<DirectAiCatalog> {
  return readPythonDirect('groq', origin, operatorAuthorization, signal);
}

export function readPythonGeminiCatalog(
  origin: URL,
  operatorAuthorization: string,
  signal: AbortSignal,
): Promise<DirectAiCatalog> {
  return readPythonDirect('gemini', origin, operatorAuthorization, signal);
}

export function readPythonDeepSeekCatalog(
  origin: URL,
  operatorAuthorization: string,
  signal: AbortSignal,
): Promise<DirectAiCatalog> {
  return readPythonDirect('deepseek', origin, operatorAuthorization, signal);
}
