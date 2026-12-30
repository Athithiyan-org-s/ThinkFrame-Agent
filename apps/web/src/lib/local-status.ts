import { z } from 'zod';
export const localStatus = z
  .object({
    registry: z
      .array(
        z
          .object({
            name: z.string().max(96),
            revision: z.string().max(80),
            engine: z.enum(['llama.cpp', 'transformers']),
            digest: z.string().regex(/^[0-9a-f]{64}$/),
            devices: z
              .array(z.enum(['cpu', 'cuda']))
              .min(1)
              .max(2),
            max_output: z.number().int().min(1).max(512),
          })
          .strict(),
      )
      .max(32)
      .nullish(),
    deployment: z
      .object({
        engine: z.enum(['llama.cpp', 'transformers']),
        device: z.enum(['cpu', 'cuda']),
        digest: z.string().regex(/^[0-9a-f]{64}$/),
        slots: z.number().int().min(1).max(2),
        context_tokens: z.literal(4096),
        maximum_output: z.literal(512),
      })
      .strict()
      .nullish(),
    workspace_id: z.string().uuid(),
    model: z.literal('thinkframe-local'),
    state: z.enum(['disabled', 'ready', 'unavailable']),
    observed_at_ms: z.number().int().nonnegative().max(Number.MAX_SAFE_INTEGER),
    cached: z.boolean(),
    durable_configured: z.boolean(),
    semantic_configured: z.boolean(),
    privacy: z.literal('local_only'),
  })
  .strict();
export type LocalStatus = z.infer<typeof localStatus>;
