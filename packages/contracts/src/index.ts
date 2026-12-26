import { z } from 'zod';
export const apiErrorSchema = z.object({
  error: z.object({
    code: z.string(),
    message: z.string(),
    requestId: z.string().optional(),
  }),
});
export const apiSuccessSchema = z.object({
  data: z.unknown(),
  requestId: z.string().optional(),
});
export const paginationSchema = z.object({
  cursor: z.string().nullable().optional(),
  limit: z.number().int().positive().max(100).default(25),
});
export const userIdentitySchema = z.object({
  id: z.string().uuid(),
  email: z.string().email().optional(),
});
export const workspaceIdentitySchema = z.object({
  id: z.string().uuid(),
  name: z.string().min(1),
});
export const providerMetadataSchema = z.object({
  id: z.string(),
  displayName: z.string(),
  enabled: z.boolean().default(false),
  credentialType: z.enum(['api-key', 'oauth', 'none']),
});
export const modelCapabilitySchema = z.object({
  text: z.boolean().default(true),
  vision: z.boolean().default(false),
  tools: z.boolean().default(false),
  streaming: z.boolean().default(false),
  audio: z.boolean().default(false),
  video: z.boolean().default(false),
});
export const executionStatusSchema = z.enum([
  'queued',
  'running',
  'waiting_approval',
  'completed',
  'failed',
  'cancelled',
]);
export const requestIdSchema = z
  .string()
  .min(1)
  .max(128)
  .regex(/^[a-zA-Z0-9._-]+$/);
export type ApiError = z.infer<typeof apiErrorSchema>;
export type Pagination = z.infer<typeof paginationSchema>;
export type UserIdentity = z.infer<typeof userIdentitySchema>;
export type WorkspaceIdentity = z.infer<typeof workspaceIdentitySchema>;
export type ProviderMetadata = z.infer<typeof providerMetadataSchema>;
export type ModelCapability = z.infer<typeof modelCapabilitySchema>;
export type ExecutionStatus = z.infer<typeof executionStatusSchema>;

export * from './ai-provider';
export * from './usage';
export * from './model-hub';
export * from './offline';
export * from './knowledge';
export * from './agents';
