import {
  agentCommandSchema,
  agentResponseSchema,
} from '@ai-platform/contracts';
import { privateCoreOrigin } from '@/server/python-core';
import { configuredSameOrigin } from '@/server/request-origin';
import {
  boundedText,
  offlineError,
  offlineUiEnabled,
  sessionToken,
} from '@/server/ai/python-offline';

export async function POST(request: Request) {
  if (!offlineUiEnabled()) return offlineError(404);
  if (!configuredSameOrigin(request, process.env.NEXT_PUBLIC_APP_URL))
    return offlineError(403);
  if (
    request.headers.get('content-type')?.split(';', 1)[0] !== 'application/json'
  )
    return offlineError(400);
  try {
    const token = await sessionToken();
    if (!token) return offlineError(401);
    let input;
    try {
      const parsed = agentCommandSchema.safeParse(
        JSON.parse(await boundedText(request, 32000)),
      );
      if (!parsed.success) return offlineError(400);
      input = parsed.data;
    } catch {
      return offlineError(400);
    }
    const upstream = await fetch(
      new URL(
        '/v1/agents',
        privateCoreOrigin(process.env.PYTHON_CORE_URL ?? ''),
      ),
      {
        method: 'POST',
        headers: {
          Authorization: 'Bearer ' + token,
          'Content-Type': 'application/json',
        },
        body: JSON.stringify(input),
        cache: 'no-store',
        redirect: 'error',
        signal: AbortSignal.timeout(12000),
      },
    );
    if (upstream.status !== 200) return offlineError(upstream.status);
    const parsed = agentResponseSchema.safeParse(
      JSON.parse(await boundedText(upstream, 2 * 1024 * 1024)),
    );
    if (!parsed.success || parsed.data.operation !== input.operation)
      return offlineError(502);
    if (parsed.data.operation !== 'cancel') {
      const rows = Array.isArray(parsed.data.data)
        ? parsed.data.data
        : [parsed.data.data];
      if (rows.some((r) => r.workspace_id !== input.workspace_id))
        return offlineError(502);
      if ('id' in input && (rows.length !== 1 || rows[0].id !== input.id))
        return offlineError(502);
    }
    return Response.json(parsed.data, {
      headers: { 'Cache-Control': 'no-store' },
    });
  } catch {
    return offlineError(503);
  }
}
