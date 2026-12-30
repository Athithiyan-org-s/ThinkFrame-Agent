import { z } from 'zod';
import { directResult, localResult } from '@/lib/local-ai';

const scope = {
  workspace_id: z.string().uuid(),
  request_id: z.string().uuid(),
  sequence: z.number().int().min(1).max(2049),
};
const delta = z
  .object({ ...scope, text: z.string().min(1).max(32768) })
  .strict();
const complete = z.object({
  ...scope, result: localResult,
  documents: directResult.shape.documents.optional(),
  memory_ids: directResult.shape.memory_ids.optional(),
}).strict();

export async function streamLocalChat(
  input: {
    actor_id:string;
    route_id?:string;
    comparison?:boolean;
    workspace_id: string;
    request_id: string;
    prompt: string;
    history?: Array<{prompt:string;answer:string}>;
    max_output: number;
    image?: string;
    use_documents?: boolean;
    use_memories?: boolean;
    collection?: string;
  },
  signal: AbortSignal,
  onDelta: (text: string) => void,
) {
  const response = await fetch('/api/ai/local-stream', {
    method: 'POST',
    credentials: 'same-origin',
    cache: 'no-store',
    signal,
    headers: {
      'Content-Type': 'application/json',
      Accept: 'text/event-stream',
    },
    body: JSON.stringify(input),
  });
  if (
    !response.ok ||
    !response.body ||
    response.headers.get('content-type')?.split(';', 1)[0] !==
      'text/event-stream'
  )
    throw Error('Stream unavailable');
  const reader = response.body.getReader();
  const decoder = new TextDecoder('utf-8', { fatal: true });
  const encoder = new TextEncoder();
  let pending = '',
    text = '',
    bytes = 0,
    sequence = 0,
    textBytes = 0;
  function binding(row: z.infer<typeof delta> | z.infer<typeof complete>) {
    if (
      row.workspace_id !== input.workspace_id.toLowerCase() ||
      row.request_id !== input.request_id.toLowerCase() ||
      row.sequence !== ++sequence
    )
      throw Error('Invalid stream scope');
  }
  try {
    while (true) {
      const next = await reader.read();
      signal.throwIfAborted();
      if (next.done) break;
      bytes += next.value.byteLength;
      if (bytes > 1024 * 1024) throw Error('Stream byte limit');
      pending += decoder.decode(next.value, { stream: true });
      let boundary;
      while ((boundary = pending.indexOf('\n\n')) >= 0) {
        const event = pending.slice(0, boundary);
        pending = pending.slice(boundary + 2);
        if (encoder.encode(event).length > 256 * 1024)
          throw Error('Frame limit');
        if (event.startsWith('event: delta\ndata: ')) {
          const row = delta.parse(
            JSON.parse(event.slice('event: delta\ndata: '.length)),
          );
          binding(row);
          textBytes += encoder.encode(row.text).length;
          if (textBytes > 32768) throw Error('Text bound');
          text += row.text;
          onDelta(text);
        } else if (event.startsWith('event: complete\ndata: ')) {
          const row = complete.parse(
            JSON.parse(event.slice('event: complete\ndata: '.length)),
          );
          binding(row);
          if (
            row.result.text !== text ||
            !text.trim() ||
            row.result.completion_tokens > input.max_output ||
            row.result.prompt_tokens + row.result.completion_tokens > 4096
          )
            throw Error('Invalid terminal result');
          if ((!input.use_documents && row.documents?.length) ||
              (!input.use_memories && row.memory_ids?.length))
            throw Error('Unexpected context');
          return directResult.parse({
            result: row.result, documents: row.documents ?? [], memory_ids: row.memory_ids ?? [],
          });
        } else throw Error('Stream interrupted');
      }
      if (encoder.encode(pending).length > 256 * 1024)
        throw Error('Frame limit');
    }
    decoder.decode();
    throw Error('Stream ended before completion');
  } finally {
    await reader.cancel().catch(() => undefined);
    reader.releaseLock();
  }
}
