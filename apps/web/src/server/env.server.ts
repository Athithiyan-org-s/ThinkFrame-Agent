import 'server-only';
import { z } from 'zod';
const schema = z.object({
  NODE_ENV: z
    .enum(['development', 'test', 'production'])
    .default('development'),
  SUPABASE_SERVICE_ROLE_KEY: z.string().optional(),
  LOG_LEVEL: z.enum(['debug', 'info', 'warn', 'error']).default('info'),
  WORKER_ENABLED: z
    .enum(['true', 'false'])
    .default('false')
    .transform((value) => value === 'true'),
  WORKER_SECRET: z.string().optional(),
  AVATAR_CLEANUP_SECRET: z.string().optional(),
  AI_PERSISTENT_CATALOG_ENABLED: z
    .enum(['true', 'false'])
    .default('false')
    .transform((value) => value === 'true'),
  AI_GATEWAY_RECOVERY_ENABLED: z
    .enum(['true', 'false'])
    .default('false')
    .transform((value) => value === 'true'),
  AI_GATEWAY_RECOVERY_SECRET: z.string().optional(),
  AI_CATALOG_REFRESH_SECRET: z.string().optional(),
  AI_DIRECT_DISCOVERY_ENABLED: z
    .enum(['true', 'false'])
    .default('false')
    .transform((value) => value === 'true'),
  GROQ_API_KEY: z.string().optional(),
  OPENAI_API_KEY: z.string().optional(),
  ANTHROPIC_API_KEY: z.string().optional(),
  GOOGLE_GENERATIVE_AI_API_KEY: z.string().optional(),
});
export function getServerEnv() {
  const parsed = schema.safeParse(process.env);
  if (!parsed.success)
    throw new Error(
      'Invalid server environment: ' +
        [
          ...new Set(parsed.error.issues.map((issue) => issue.path.join('.'))),
        ].join(', '),
    );
  return parsed.data;
}
