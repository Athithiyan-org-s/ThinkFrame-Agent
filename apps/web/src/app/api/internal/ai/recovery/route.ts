import { pythonPrimary } from '@/server/python-primary';
import { z } from 'zod';
import { runPythonRecovery } from '@/server/python-maintenance';
import { jsonError, jsonSuccess } from '@ai-platform/shared';
import { getServerEnv } from '@/server/env.server';
import { isCatalogRefreshAuthorized } from '@/server/ai/refresh-auth';
import { requestIdFor } from '@/server/http';
import { createSupabaseAdminClient } from '@/server/supabase/admin';

export const runtime = 'nodejs';
export const dynamic = 'force-dynamic';

const BATCH_LIMIT = 100;
const count = z.number().int().min(0).max(BATCH_LIMIT);
const reportSchema = z
  .object({
    expired: count,
    ambiguous: count,
    skipped: count,
    replayed: z.literal(0),
  })
  .strict()
  .refine(
    (value) => value.expired + value.ambiguous + value.skipped <= BATCH_LIMIT,
  );

// A scheduler may invoke one bounded batch. No caller-supplied provider,
// request ID, account, credential, URL, transition, or reconciliation data.
export async function POST(request: Request) {
  const requestId = requestIdFor(request);
  const error = (code: string, message: string, status: number) => {
    const response = jsonError(code, message, status, { requestId });
    response.headers.set('Cache-Control', 'no-store');
    return response;
  };
  try {
    const env = getServerEnv();
    const secret = env.AI_GATEWAY_RECOVERY_SECRET;
    if (
      !env.AI_GATEWAY_RECOVERY_ENABLED ||
      !secret ||
      secret.length < 32 ||
      secret.length > 1017
    ) {
      return error('NOT_FOUND', 'Not found.', 404);
    }
    if (
      !isCatalogRefreshAuthorized(request.headers.get('authorization'), secret)
    ) {
      return error('UNAUTHORIZED', 'Unauthorized.', 401);
    }
    if (process.env.PYTHON_AI_RECOVERY_ENABLED === 'true') {
      return runPythonRecovery(request, requestId);
    }

    if (pythonPrimary()) return error('NOT_FOUND', 'Not found.', 404);
    const { data, error: rpcError } = await createSupabaseAdminClient()
      .rpc('expire_due_ai_free_executions', { p_limit: BATCH_LIMIT })
      .abortSignal(
        AbortSignal.any([request.signal, AbortSignal.timeout(8000)]),
      );
    if (rpcError) {
      return error('UNAVAILABLE', 'Recovery unavailable.', 503);
    }
    const report = reportSchema.safeParse(data);
    if (!report.success) {
      return error('UNAVAILABLE', 'Recovery unavailable.', 503);
    }
    const response = jsonSuccess(
      { ...report.data, inferenceEnabled: false },
      { requestId },
    );
    response.headers.set('Cache-Control', 'no-store');
    return response;
  } catch {
    // A timeout may have committed. Do not replay the batch here.
    return error('UNAVAILABLE', 'Recovery unavailable.', 503);
  }
}
