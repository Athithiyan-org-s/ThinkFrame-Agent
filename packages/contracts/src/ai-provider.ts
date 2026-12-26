import { z } from 'zod';

export const aiAccessClassSchema = z.enum([
  'permanent_free',
  'limited_free',
  'trial',
  'local',
  'paid',
  'unknown',
]);

export const aiModalitySchema = z.enum([
  'text',
  'image',
  'audio',
  'video',
  'file',
  'embeddings',
  'rerank',
  'speech',
  'transcription',
  'decisions',
]);

export const aiModelSchema = z.object({
  providerId: z.literal('openrouter'),
  providerModelId: z.string().min(1).max(200),
  displayName: z.string().min(1).max(200),
  inputModalities: z.array(aiModalitySchema),
  outputModalities: z.array(aiModalitySchema),
  contextWindow: z.number().int().positive().nullable(),
  accessClass: aiAccessClassSchema,
  catalogZeroPriceCandidate: z.boolean(),
  discoveredAt: z.string().datetime({ offset: true }),
  evidenceUrl: z.string().url(),
  verificationStatus: z.literal('unknown'),
  freeEligible: z.literal(false),
  commercialUse: z.literal('unknown'),
  paymentMethodRequired: z.literal('unknown'),
});

export const aiCatalogSchema = z.object({
  discoveredAt: z.string().datetime({ offset: true }),
  totalDiscovered: z.number().int().nonnegative(),
  zeroPriceCandidates: z.number().int().nonnegative(),
  verifiedHostedFree: z.literal(0),
  models: z.array(aiModelSchema),
});

export type AiAccessClass = z.infer<typeof aiAccessClassSchema>;
export type AiModality = z.infer<typeof aiModalitySchema>;
export type AiModel = z.infer<typeof aiModelSchema>;
export type AiCatalog = z.infer<typeof aiCatalogSchema>;

export const directProviderIdSchema = z.enum(['gemini', 'groq', 'deepseek']);

export const directAiModelSchema = aiModelSchema.extend({
  providerId: directProviderIdSchema,
  accessClass: z.literal('unknown'),
  catalogZeroPriceCandidate: z.literal(false),
  reportedMethods: z.array(z.string().min(1).max(80)).max(32),
  inputTokenLimit: z.number().int().positive().nullable(),
  outputTokenLimit: z.number().int().positive().nullable(),
});

export const directAiCatalogSchema = aiCatalogSchema.extend({
  providerId: directProviderIdSchema,
  zeroPriceCandidates: z.literal(0),
  models: z.array(directAiModelSchema).max(2000),
});

export type DirectProviderId = z.infer<typeof directProviderIdSchema>;
export type DirectAiModel = z.infer<typeof directAiModelSchema>;
export type DirectAiCatalog = z.infer<typeof directAiCatalogSchema>;
