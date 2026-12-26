import { z } from 'zod';
import { privateCoreOrigin } from '../python-core';

import { connectionStatus } from '@/lib/gemini-connection';
export { connectionStatus, type GeminiConnectionStatus } from '@/lib/gemini-connection';

const revision = z.number().int().min(0).max(2147483647);

const saveSchema = z
  .object({
    revision,
    api_key: z
      .string()
      .min(16)
      .max(4096)
      .regex(/^[!-~]+$/),
  })
  .strict();
const disconnectSchema = z.object({ revision }).strict();
const verifySchema = z.object({ revision }).strict();

type Mutation =
  | { method: 'PUT'; body: z.infer<typeof saveSchema> }
  | { method: 'DELETE'; body: z.infer<typeof disconnectSchema> }
  | { method: 'POST'; body: z.infer<typeof verifySchema> };

export async function boundedJson(message: Request | Response) {
  const reader = message.body?.getReader();
  if (!reader) throw new Error('Missing JSON');
  const decoder = new TextDecoder('utf-8', { fatal: true });
  let body = '';
  let size = 0;
  try {
    while (true) {
      const { done, value } = await reader.read();
      if (done) break;
      size += value.byteLength;
      if (size > 8192) throw new Error('JSON too large');
      body += decoder.decode(value, { stream: true });
    }
    return JSON.parse(body + decoder.decode()) as unknown;
  } finally {
    await reader.cancel().catch(() => undefined);
    reader.releaseLock();
  }
}

export async function readConnectionMutation(
  request: Request,
  method: 'PUT' | 'DELETE' | 'POST',
): Promise<Mutation | null> {
  if (
    request.headers.get('content-type')?.split(';')[0].trim().toLowerCase() !==
    'application/json'
  )
    return null;
  try {
    const body = await boundedJson(request);
    if (method === 'PUT') {
      const parsed = saveSchema.safeParse(body);
      return parsed.success ? { method, body: parsed.data } : null;
    }
    if (method === 'POST') {
      const parsed = verifySchema.safeParse(body);
      return parsed.success ? { method, body: parsed.data } : null;
    }
    const parsed = disconnectSchema.safeParse(body);
    return parsed.success ? { method, body: parsed.data } : null;
  } catch {
    return null;
  }
}

export async function requestGeminiConnection(
  origin: string,
  token: string,
  workspaceId: string,
  mutation?: Mutation,
) {
  try {
    const url = new URL(
      '/v1/workspaces/' + workspaceId + '/gemini-connection',
      privateCoreOrigin(origin),
    );
    const response = await fetch(url, {
      method: mutation?.method ?? 'GET',
      headers: {
        Authorization: 'Bearer ' + token,
        ...(mutation ? { 'Content-Type': 'application/json' } : {}),
      },
      ...(mutation ? { body: JSON.stringify(mutation.body) } : {}),
      redirect: 'error',
      cache: 'no-store',
      signal: AbortSignal.timeout(24000),
    });
    if (response.status !== 200) {
      await response.body?.cancel().catch(() => undefined);
      const status = [400, 401, 403, 404, 409, 422, 424, 429].includes(response.status)
        ? response.status
        : 503;
      return { status };
    }
    const result = connectionStatus.safeParse(await boundedJson(response));
    if (
      !result.success ||
      (mutation?.method === 'PUT' &&
        (result.data.state !== 'pending_verification' ||
          result.data.revision !== mutation.body.revision + 1)) ||
      (mutation?.method === 'DELETE' && result.data.state !== 'disconnected') ||
      (mutation?.method === 'POST' &&
        (result.data.state !== 'credential_verified' ||
          result.data.revision !== mutation.body.revision ||
          result.data.verified_until === null))
    )
      return { status: 503 };
    return { status: 200, data: result.data };
  } catch {
    return { status: 503 };
  }
}
