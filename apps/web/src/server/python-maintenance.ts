// Server-only compatibility transport. Never pass a browser token or retry
// a selected maintenance operation through the old implementation.
import 'server-only';
import { NextResponse } from 'next/server';
import { z } from 'zod';
import { jsonError, jsonSuccess } from '@ai-platform/shared';
import { privateCoreOrigin } from './python-core';

const count = z.number().int().min(0).max(100);
const cleanup = z
  .object({
    claimed: count.max(20),
    completed: count.max(20),
    pending: count.max(20),
  })
  .strict()
  .refine((value) => value.completed + value.pending === value.claimed);
const recovery = z
  .object({
    expired: count,
    ambiguous: count,
    skipped: count,
    replayed: z.literal(0),
    inferenceEnabled: z.literal(false),
  })
  .strict()
  .refine((value) => value.expired + value.ambiguous + value.skipped <= 100);

export async function boundedMaintenanceResponse(
  response: Response,
  maximum = 16384,
): Promise<unknown> {
  const reader = response.body?.getReader();
  if (!reader) throw new Error('Maintenance response unavailable');
  const decoder = new TextDecoder('utf-8', { fatal: true });
  let length = 0;
  let text = '';
  try {
    while (true) {
      const result = await reader.read();
      if (result.done) break;
      length += result.value.byteLength;
      if (length > maximum) {
        await reader.cancel();
        throw new Error('Maintenance response too large');
      }
      text += decoder.decode(result.value, { stream: true });
    }
    return JSON.parse(text + decoder.decode()) as unknown;
  } finally {
    reader.releaseLock();
  }
}

async function callMaintenance(
  request: Request,
  path: '/internal/avatar-cleanup' | '/internal/ai/recovery',
  requestId?: string,
) {
  const url = new URL(
    path,
    privateCoreOrigin(process.env.PYTHON_MAINTENANCE_URL ?? ''),
  );
  const authorization = request.headers.get('authorization');
  if (!authorization) throw new Error('Missing maintenance authorization');
  const response = await fetch(url, {
    method: 'POST',
    headers: {
      Authorization: authorization,
      ...(requestId ? { 'x-request-id': requestId } : {}),
    },
    cache: 'no-store',
    redirect: 'error',
    signal: AbortSignal.any([request.signal, AbortSignal.timeout(50_000)]),
  });
  if (response.status !== 200) {
    await response.body?.cancel();
    throw new Error('Maintenance unavailable');
  }
  return boundedMaintenanceResponse(response);
}

export async function runPythonAvatarCleanup(request: Request) {
  try {
    const data = cleanup.parse(
      await callMaintenance(request, '/internal/avatar-cleanup'),
    );
    return NextResponse.json(data, {
      headers: { 'Cache-Control': 'no-store' },
    });
  } catch {
    return NextResponse.json(
      { error: 'Cleanup unavailable' },
      { status: 503, headers: { 'Cache-Control': 'no-store' } },
    );
  }
}

export async function runPythonRecovery(request: Request, requestId: string) {
  let response: Response;
  try {
    const value = z
      .object({ data: recovery, requestId: z.literal(requestId) })
      .strict()
      .parse(
        await callMaintenance(request, '/internal/ai/recovery', requestId),
      );
    response = jsonSuccess(value.data, { requestId });
  } catch {
    // No automatic replay after a possibly committed operation.
    response = jsonError('UNAVAILABLE', 'Recovery unavailable.', 503, {
      requestId,
    });
  }
  response.headers.set('Cache-Control', 'no-store');
  return response;
}
