// Bounded browser/core JSON transport. Domain normalization belongs to Python.
import 'server-only';
import { checkJsonFields } from '@/lib/json-fields';
import { NextResponse } from 'next/server';

export class JsonTransportError extends Error {
  constructor(readonly status: 400 | 413) {
    super(status === 413 ? 'Request body too large' : 'Invalid body');
  }
}

export async function readTransportJson(
  message: Request | Response,
  limit: number,
): Promise<unknown> {
  const reader = message.body?.getReader();
  if (!reader) throw new JsonTransportError(400);
  const decoder = new TextDecoder('utf-8', { fatal: true });
  let size = 0;
  let value = '';
  try {
    while (true) {
      const part = await reader.read();
      if (part.done) break;
      size += part.value.byteLength;
      if (size > limit) throw new JsonTransportError(413);
      value += decoder.decode(part.value, { stream: true });
    }
    value += decoder.decode();
    checkJsonFields(value);
    return JSON.parse(value) as unknown;
  } catch (error) {
    if (error instanceof JsonTransportError) throw error;
    throw new JsonTransportError(400);
  } finally {
    await reader.cancel().catch(() => undefined);
    reader.releaseLock();
  }
}

export async function readMutationBody(
  request: Request,
): Promise<
  | { ok: true; body: Record<string, unknown> }
  | { ok: false; response: NextResponse }
> {
  try {
    const body = await readTransportJson(request, 65_536);
    if (body === null || typeof body !== 'object' || Array.isArray(body))
      throw new JsonTransportError(400);
    return { ok: true, body: body as Record<string, unknown> };
  } catch (error) {
    const status = error instanceof JsonTransportError ? error.status : 400;
    return {
      ok: false,
      response: NextResponse.json(
        { error: status === 413 ? 'Request body too large' : 'Invalid body' },
        { status, headers: { 'Cache-Control': 'no-store' } },
      ),
    };
  }
}
