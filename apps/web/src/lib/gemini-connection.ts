import { z } from 'zod';

const revision = z.number().int().min(0).max(2147483647);
const timestamp = z.string().datetime({ offset: true });
const model = z
  .string()
  .max(200)
  .regex(/^models\/[a-zA-Z0-9._-]+$/);

export const connectionStatus = z
  .object({
    state: z.enum([
      'disconnected',
      'pending_verification',
      'credential_verified',
      'verification_expired',
    ]),
    revision,
    model_id: model.nullable(),
    updated_at: timestamp.nullable(),
    verified_until: timestamp.nullable(),
    inference_enabled: z.literal(false),
  })
  .strict()
  .refine(
    (value) =>
      (value.revision === 0
        ? value.state === 'disconnected' &&
          value.model_id === null &&
          value.updated_at === null
        : value.model_id !== null && value.updated_at !== null) &&
      (value.state === 'credential_verified') ===
        (value.verified_until !== null),
  );

export type GeminiConnectionStatus = z.infer<typeof connectionStatus>;

