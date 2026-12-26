import { z } from 'zod';
import {
  aiModalitySchema,
  aiModelSchema,
  directAiModelSchema,
} from './ai-provider';

export const hubProviderSchema = z.enum([
  'openrouter',
  'gemini',
  'groq',
  'deepseek',
]);
export const hubModelIdSchema = z
  .string()
  .min(1)
  .max(200)
  .regex(/^[a-zA-Z0-9._:/-]+$/)
  .refine((id) => !id.includes('://'));

const evidence = {
  openrouter: 'https://openrouter.ai/api/v1/models',
  gemini: 'https://generativelanguage.googleapis.com/v1beta/models',
  groq: 'https://api.groq.com/openai/v1/models',
  deepseek: 'https://api.deepseek.com/models',
};

export const hubModelSchema = z
  .union([aiModelSchema.strict(), directAiModelSchema.strict()])
  .refine((model) => {
    if (
      !hubModelIdSchema.safeParse(model.providerModelId).success ||
      model.evidenceUrl !== evidence[model.providerId] ||
      model.inputModalities.length > 32 ||
      model.outputModalities.length > 32 ||
      (model.contextWindow !== null &&
        !Number.isSafeInteger(model.contextWindow))
    )
      return false;
    if (model.providerId === 'openrouter')
      return (
        ['paid', 'unknown'].includes(model.accessClass) &&
        (!model.catalogZeroPriceCandidate ||
          (model.accessClass === 'unknown' &&
            model.providerModelId.endsWith(':free') &&
            model.inputModalities.includes('text') &&
            model.outputModalities.includes('text')))
      );
    return (
      model.inputModalities.length === 0 &&
      model.outputModalities.length === 0 &&
      model.reportedMethods.length <= 32 &&
      (model.inputTokenLimit === null ||
        Number.isSafeInteger(model.inputTokenLimit)) &&
      (model.outputTokenLimit === null ||
        Number.isSafeInteger(model.outputTokenLimit))
    );
  });

const count = z.number().int().min(0).max(2000);
export const hubPageSchema = z
  .object({
    provider: hubProviderSchema,
    discoveredAt: z.string().datetime({ offset: true }),
    totalDiscovered: count,
    zeroPriceCandidates: count,
    matching: count,
    offset: count,
    limit: z.number().int().min(1).max(100),
    verifiedHostedFree: z.literal(0),
    inferenceEnabled: z.literal(false),
    catalogSource: z.literal('registry'),
    availability: z.literal('unknown'),
    modelHub: z.literal(true),
    models: z.array(hubModelSchema).max(100),
    nextOffset: count.nullable(),
  })
  .strict()
  .refine((page) => {
    const seen = new Set<string>();
    let previous = '';
    if (
      page.matching > page.totalDiscovered ||
      page.zeroPriceCandidates > page.totalDiscovered ||
      page.models.length !==
        Math.max(0, Math.min(page.limit, page.matching - page.offset)) ||
      page.nextOffset !==
        (page.offset + page.limit < page.matching
          ? page.offset + page.limit
          : null)
    )
      return false;
    for (const model of page.models) {
      if (
        model.providerId !== page.provider ||
        Date.parse(model.discoveredAt) !== Date.parse(page.discoveredAt) ||
        seen.has(model.providerModelId) ||
        model.providerModelId <= previous
      )
        return false;
      previous = model.providerModelId;
      seen.add(previous);
    }
    return true;
  });

export const hubDetailSchema = z
  .object({
    metadata: hubModelSchema,
    availability: z.literal('unknown'),
    executable: z.literal(false),
  })
  .strict();

const digits = z
  .string()
  .regex(/^\d{1,4}$/)
  .transform(Number);
export const hubListQuerySchema = z
  .object({
    provider: hubProviderSchema.default('openrouter'),
    search: z.string().max(160).default(''),
    inputModality: aiModalitySchema.optional(),
    outputModality: aiModalitySchema.optional(),
    candidatesOnly: z.enum(['true', 'false']).default('true'),
    offset: digits.pipe(count).default(0),
    limit: digits.pipe(z.number().int().min(1).max(100)).default(25),
  })
  .strict();
export const hubDetailQuerySchema = z
  .object({ provider: hubProviderSchema, modelId: hubModelIdSchema })
  .strict();

export type HubPage = z.infer<typeof hubPageSchema>;
export type HubDetail = z.infer<typeof hubDetailSchema>;
export type HubModel = z.infer<typeof hubModelSchema>;
export type HubProvider = z.infer<typeof hubProviderSchema>;

export const hubPreferenceIdentitySchema = z
  .object({ providerId: hubProviderSchema, modelId: hubModelIdSchema })
  .strict();

export const hubPreferenceCommandSchema = z.discriminatedUnion('action', [
  hubPreferenceIdentitySchema.extend({
    action: z.literal('favorite'),
    favorite: z.boolean(),
  }),
  hubPreferenceIdentitySchema.extend({ action: z.literal('view') }),
]);

export const hubPreferencesSchema = z
  .object({
    favorites: z.array(hubPreferenceIdentitySchema).max(100),
    recent: z
      .array(
        hubPreferenceIdentitySchema.extend({
          viewedAt: z.string().datetime({ offset: true }),
        }),
      )
      .max(50),
  })
  .strict()
  .refine((data) =>
    [data.favorites, data.recent].every(
      (items) =>
        new Set(items.map((item) => item.providerId + ':' + item.modelId))
          .size === items.length,
    ),
  );

export type HubPreferenceIdentity = z.infer<typeof hubPreferenceIdentitySchema>;
export type HubPreferenceCommand = z.infer<typeof hubPreferenceCommandSchema>;
export type HubPreferences = z.infer<typeof hubPreferencesSchema>;
