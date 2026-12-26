import 'server-only';
import {
  aiCatalogSchema,
  directAiCatalogSchema,
  type AiCatalog,
  type DirectAiCatalog,
  type DirectProviderId,
} from '@ai-platform/contracts';
import { createSupabaseAdminClient } from '@/server/supabase/admin';
import { providerCatalog } from './catalog';

export async function readRegistry(): Promise<AiCatalog> {
  const client = createSupabaseAdminClient();
  const { data, error } = await client
    .rpc('read_ai_catalog_snapshot')
    .abortSignal(AbortSignal.timeout(5000));
  if (error || !data) throw new Error('Catalog registry unavailable');

  // The catalog contract accepts ISO timestamps with explicit UTC offsets.
  const parsed = aiCatalogSchema.parse(data);
  return parsed;
}

export async function refreshRegistry() {
  const catalog = await providerCatalog.discover();
  const client = createSupabaseAdminClient();
  const { data, error } = await client
    .rpc('store_ai_catalog_snapshot', { p_catalog: catalog })
    .abortSignal(AbortSignal.timeout(8000));
  if (error?.code === 'PT429') return { status: 'cooldown' as const };
  if (error || !data) throw new Error('Catalog publication failed');
  return {
    status: 'published' as const,
    snapshotId: data,
    totalDiscovered: catalog.totalDiscovered,
    zeroPriceCandidates: catalog.zeroPriceCandidates,
    verifiedHostedFree: 0,
  };
}

function validateDirectCatalog(
  value: unknown,
  provider: DirectProviderId,
): DirectAiCatalog {
  const catalog = directAiCatalogSchema.parse(value);
  const seen = new Set<string>();
  const time = Date.parse(catalog.discoveredAt);
  const now = Date.now();
  const evidenceUrl = {
    gemini: 'https://generativelanguage.googleapis.com/v1beta/models',
    groq: 'https://api.groq.com/openai/v1/models',
    deepseek: 'https://api.deepseek.com/models',
  }[provider];
  if (
    catalog.providerId !== provider ||
    catalog.totalDiscovered !== catalog.models.length ||
    !Number.isFinite(time) ||
    time > now ||
    time < now - 15 * 60 * 1000
  ) {
    throw new Error('Direct catalog unavailable');
  }
  for (const model of catalog.models) {
    if (
      model.providerId !== provider ||
      model.evidenceUrl !== evidenceUrl ||
      model.discoveredAt !== catalog.discoveredAt ||
      model.inputModalities.length !== 0 ||
      model.outputModalities.length !== 0 ||
      model.providerModelId.includes('://') ||
      !/^[a-zA-Z0-9._:/-]+$/.test(model.providerModelId) ||
      (provider === 'gemini' &&
        (!/^models\/[a-zA-Z0-9._-]+$/.test(model.providerModelId) ||
          model.contextWindow !== null)) ||
      (provider !== 'gemini' &&
        (model.reportedMethods.length !== 0 ||
          model.inputTokenLimit !== null)) ||
      (provider === 'deepseek' &&
        !/^[a-zA-Z0-9._-]+$/.test(model.providerModelId)) ||
      seen.has(model.providerModelId)
    ) {
      throw new Error('Direct catalog unavailable');
    }
    seen.add(model.providerModelId);
  }
  return catalog;
}

export async function publishDirectRegistry(
  value: DirectAiCatalog,
  provider: DirectProviderId,
) {
  const catalog = validateDirectCatalog(value, provider);
  const { data, error } = await createSupabaseAdminClient()
    .rpc('store_ai_direct_catalog_snapshot', { p_catalog: catalog })
    .abortSignal(AbortSignal.timeout(8000));
  if (error?.code === 'PT429') return { status: 'cooldown' as const };
  if (error || !data) throw new Error('Direct catalog publication failed');
  return { status: 'published' as const };
}

export async function readDirectRegistry(provider: DirectProviderId) {
  const { data, error } = await createSupabaseAdminClient()
    .rpc('read_ai_direct_catalog_snapshot', { p_provider_id: provider })
    .abortSignal(AbortSignal.timeout(5000));
  if (error || !data) throw new Error('Direct catalog unavailable');
  return validateDirectCatalog(data, provider);
}
