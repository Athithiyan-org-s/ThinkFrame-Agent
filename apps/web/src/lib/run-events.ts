// Read-only, bounded SSE transport. Python owns all domain and release policy.
export type RunFrame =
  | { kind: 'snapshot'; data: unknown }
  | { kind: 'heartbeat' | 'reconnect' | 'unavailable' };

export async function* runFrames(response: Response): AsyncGenerator<RunFrame> {
  if (
    !response.ok ||
    !response.body ||
    response.headers.get('content-type')?.split(';', 1)[0].trim() !==
      'text/event-stream'
  )
    throw new Error('Run stream unavailable');
  const reader = response.body.getReader();
  const decoder = new TextDecoder('utf-8', { fatal: true });
  let pending = '';
  let count = 0;
  let total = 0;
  try {
    while (true) {
      const next = await reader.read();
      if (next.done) {
        pending += decoder.decode();
        if (pending !== '') throw new Error('Incomplete run frame');
        return;
      }
      total += next.value.byteLength;
      if (total > 4 * 1024 * 1024 + 1024) throw new Error('Run stream bound');
      pending += decoder.decode(next.value, { stream: true });
      let split: number;
      while ((split = pending.indexOf('\n\n')) >= 0) {
        const frame = pending.slice(0, split);
        pending = pending.slice(split + 2);
        if (
          ++count > 64 ||
          new TextEncoder().encode(frame).byteLength > 256 * 1024
        )
          throw new Error('Invalid run frame');
        if (frame === ': heartbeat') yield { kind: 'heartbeat' };
        else if (frame === 'event: reconnect\ndata: {}') {
          yield { kind: 'reconnect' };
          return;
        } else if (frame === 'event: unavailable\ndata: {}') {
          yield { kind: 'unavailable' };
          return;
        } else if (frame.startsWith('data: ') && !frame.includes('\n')) {
          yield {
            kind: 'snapshot',
            data: JSON.parse(frame.slice(6)) as unknown,
          };
        } else throw new Error('Unexpected run frame');
      }
      if (pending.length > 256 * 1024) throw new Error('Run frame bound');
    }
  } finally {
    await reader.cancel().catch(() => undefined);
    reader.releaseLock();
  }
}

export async function watchRun<
  T extends { id: string; workspace_id: string; actor_id: string },
>(
  path: '/api/ai/gemini-chat' | '/api/ai/local',
  workspaceId: string,
  initial: T,
  parse: (raw: unknown) => T,
  update: (row: T) => void,
  signal: AbortSignal,
) {
  const query = new URLSearchParams({
    workspace_id: workspaceId,
    id: initial.id,
  });
  const response = await fetch(path + '?' + query, {
    credentials: 'same-origin',
    cache: 'no-store',
    redirect: 'error',
    headers: { Accept: 'text/event-stream' },
    signal,
  });
  let seen = false;
  for await (const frame of runFrames(response)) {
    if (signal.aborted) return;
    if (frame.kind === 'unavailable') throw new Error('Run access unavailable');
    if (frame.kind === 'snapshot') {
      const row = parse(frame.data);
      if (
        row.id !== initial.id ||
        row.workspace_id !== workspaceId.toLowerCase() ||
        row.actor_id !== initial.actor_id
      )
        throw new Error('Run scope changed');
      seen = true;
      update(row);
    }
  }
  if (!seen && !signal.aborted) throw new Error('Missing run snapshot');
}
