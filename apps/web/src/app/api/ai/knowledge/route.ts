import {
  knowledgeCommandSchema,
  knowledgeResponseSchema,
} from '@ai-platform/contracts';
import {
  boundedText,
  offlineError,
  sessionToken,
} from '@/server/ai/python-offline';
import { privateCoreOrigin } from '@/server/python-core';
import { configuredSameOrigin } from '@/server/request-origin';
import { knowledgeMode } from '@/server/ai/python-knowledge';

export async function POST(request: Request) {
  const mode = knowledgeMode();
  if (!mode) return offlineError(404);
  // Keep the established disposable route behavior. For real local
  // knowledge, require the configured origin for cookie-authenticated requests.
  if (
    mode === 'semantic' &&
    !configuredSameOrigin(request, process.env.NEXT_PUBLIC_APP_URL)
  )
    return offlineError(403);
  if (
    mode === 'semantic' &&
    request.headers.get('content-type')?.split(';', 1)[0] !== 'application/json'
  )
    return offlineError(400);
  try {
    const actor = request.headers.get('X-ThinkFrame-Actor');
    const token = await sessionToken(actor ?? undefined);
    if (!token) return offlineError(401);
    const parsed = knowledgeCommandSchema.safeParse(
      JSON.parse(await boundedText(request, 240000)),
    );
    if (!parsed.success) return offlineError(400);
    const command = parsed.data;
    if (['reindex', 'consolidate', 'invalidate_index'].includes(command.operation)) {
      if (mode !== 'semantic') return offlineError(404);
      if (!actor) return offlineError(403);
    }
    if (
      command.operation === 'ingest' &&
      new TextEncoder().encode(command.content).byteLength > 32768
    )
      return offlineError(413);
    const response = await fetch(
      new URL(
        '/v1/knowledge',
        privateCoreOrigin(process.env.PYTHON_CORE_URL ?? ''),
      ),
      {
        method: 'POST',
        headers: {
          Authorization: 'Bearer ' + token,
          'Content-Type': 'application/json',
        },
        body: JSON.stringify(command),
        cache: 'no-store',
        redirect: 'error',
        signal: AbortSignal.any([
          request.signal,
          AbortSignal.timeout(
            command.operation === 'search' && command.method !== 'text'
              ? 80000
              : 12000,
          ),
        ]),
      },
    );
    if (!response.ok) return offlineError(response.status);
    const result = knowledgeResponseSchema.safeParse(
      JSON.parse(await boundedText(response, 2 * 1024 * 1024)),
    );
    if (
      !result.success ||
      result.data.operation !== command.operation ||
      ((result.data.operation === 'consolidate' || result.data.operation === 'invalidate_index') &&
        (result.data.data.workspace_id !== command.workspace_id || result.data.data.actor_id !== actor)) ||
      (command.operation === 'consolidate' && result.data.operation === 'consolidate' &&
        (result.data.data.matches.length > (command.max_results ?? 50) ||
          result.data.data.matches.some((item) => item.similarity + 1e-7 < (command.similarity_threshold ?? 0.85)))) ||
      (command.operation === 'invalidate_index' && result.data.operation === 'invalidate_index' &&
        (result.data.data.document_id !== command.document_id ||
          result.data.data.revision !== command.revision ||
          result.data.data.publication_id !== command.publication_id)) ||
      (command.operation === 'ingest' &&
        result.data.operation === 'ingest' &&
        result.data.data.id !== command.id) ||
      (command.operation === 'reindex' &&
        result.data.operation === 'reindex' &&
        (result.data.data.id !== command.id ||
          result.data.data.document_id !== command.document_id))
    )
      return offlineError(502);
    return Response.json(result.data, {
      headers: { 'Cache-Control': 'no-store' },
    });
  } catch {
    return offlineError(503);
  }
}
