import { getActiveWorkspaceId } from '@/server/workspaces/active-workspace';
import { z } from 'zod';
import { boundedText, sessionToken } from '@/server/ai/python-offline';
import { configuredSameOrigin } from '@/server/request-origin';
import { privateCoreOrigin } from '@/server/python-core';
import { localMode } from '@/server/ai/python-local';

const input = z
  .object({
    comparison:z.boolean().optional(),
    route_id:z.string().regex(/^[a-f0-9]{64}$/).optional(),
    actor_id:z.string().uuid(),
    workspace_id: z.string().uuid(),
    request_id: z.string().uuid(),
    image: z.string().min(4).max(700000).regex(/^[A-Za-z0-9+/]+={0,2}$/).optional(),
    use_documents: z.boolean().optional(),
    use_memories: z.boolean().optional(),
    collection: z.string().trim().min(1).max(80).optional(),
    history: z.array(z.object({
      prompt: z.string().min(1).max(8000),
      answer: z.string().min(1).max(8000),
    }).strict()).max(7).optional(),
    prompt: z.string().min(1).max(8000),
    max_output: z.number().int().min(1).max(512),
  })
  .strict()
  .refine(
    (row) =>
      row.prompt.trim().length > 0 &&
      (!row.image || !row.history?.length) &&
      new TextEncoder().encode(row.prompt).length + (row.history??[]).reduce((sum,item)=>
        sum+new TextEncoder().encode(item.prompt+item.answer).length,0) <= 8000,
  );

function failure(status: number) {
  return Response.json(
    { error: 'Local stream unavailable. No automatic retry.' },
    {
      status: [400, 401, 403, 404, 413, 429, 502, 503].includes(status)
        ? status
        : 503,
      headers: { 'Cache-Control': 'no-store' },
    },
  );
}

export async function POST(request: Request) {
  if (!localMode()) return failure(404);
  if (!configuredSameOrigin(request, process.env.NEXT_PUBLIC_APP_URL))
    return failure(403);
  if (
    new URL(request.url).search ||
    request.headers
      .get('content-type')
      ?.split(';', 1)[0]
      .trim()
      .toLowerCase() !== 'application/json'
  )
    return failure(400);
  let command;
  try {
    command = input.parse(JSON.parse(await boundedText(request, process.env.THINKFRAME_LOCAL_VISION === 'true' ? 735000 : 32768)));
  } catch {
    return failure(400);
  }
  try {
    if ((command.use_documents || command.use_memories) && !localMode()?.semantic) return failure(403);
    if(command.image&&process.env.THINKFRAME_LOCAL_VISION!=='true')return failure(403);
    if(command.workspace_id!==await getActiveWorkspaceId())return failure(403);
    const token = await sessionToken(command.actor_id);
    if (!token) return failure(401);
    const response = await fetch(
      new URL(
        '/v1/local/chat-stream',
        privateCoreOrigin(process.env.PYTHON_CORE_URL ?? ''),
      ),
      {
        method: 'POST',
        redirect: 'error',
        cache: 'no-store',
        headers: {
          Authorization: 'Bearer ' + token,
          'Content-Type': 'application/json',
          Accept: 'text/event-stream',
          'Accept-Encoding': 'identity',
        },
        body: JSON.stringify({
          comparison: command.comparison,
          route_id: command.route_id,
          adaptive: !command.image,
          image: command.image,
          use_documents: command.use_documents,
          use_memories: command.use_memories,
          collection: command.collection,
          workspace_id: command.workspace_id,
          request_id: command.request_id,
          messages: [...(command.history??[]).flatMap(item=>[
            {role:'user',content:item.prompt},{role:'assistant',content:item.answer},
          ]),{role:'user',content:command.prompt}],
          max_output_tokens: command.max_output,
        }),
        signal: AbortSignal.any([request.signal, AbortSignal.timeout(85000)]),
      },
    );
    if (
      response.status !== 200 ||
      !response.body ||
      response.headers.get('content-type')?.split(';', 1)[0] !==
        'text/event-stream' ||
      ![null, 'identity'].includes(response.headers.get('content-encoding'))
    ) {
      await response.body?.cancel().catch(() => undefined);
      return failure(response.status === 200 ? 502 : response.status);
    }
    const reader = response.body.getReader();
    let bytes = 0;
    const stream = new ReadableStream<Uint8Array>({
      async pull(controller) {
        try {
          const next = await reader.read();
          if (next.done) {
            controller.close();
            return;
          }
          bytes += next.value.byteLength;
          if (bytes > 1024 * 1024) throw Error('Stream limit');
          controller.enqueue(next.value);
        } catch {
          await reader.cancel().catch(() => undefined);
          controller.error(Error('Local stream interrupted'));
        }
      },
      async cancel() {
        await reader.cancel().catch(() => undefined);
      },
    });
    return new Response(stream, {
      headers: {
        'Content-Type': 'text/event-stream',
        'Cache-Control': 'no-store, no-transform',
        'X-Accel-Buffering': 'no',
        'X-Content-Type-Options': 'nosniff',
      },
    });
  } catch {
    return failure(503);
  }
}
