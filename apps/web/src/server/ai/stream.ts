import { checkJsonFields } from '@/lib/json-fields';
export type ProviderStreamEvent =
  | { type: 'text_delta'; text: string }
  | {
      type: 'finish';
      reason: 'stop' | 'length' | 'content_filter';
      usage: StreamUsage | null;
    };

type StreamUsage = {
  inputTokens: number | null;
  outputTokens: number | null;
  totalTokens: number | null;
};

type StreamErrorCode =
  | 'PROVIDER_STREAM_INVALID'
  | 'PROVIDER_STREAM_TRUNCATED'
  | 'PROVIDER_STREAM_FAILED'
  | 'PROVIDER_STREAM_CANCELLED'
  | 'PROVIDER_STREAM_TIMEOUT'
  | 'PROVIDER_STREAM_LIMIT'
  | 'PROVIDER_STREAM_UNSUPPORTED'
  | 'PROVIDER_COST_UNSAFE';

export class ProviderStreamError extends Error {
  constructor(public readonly code: StreamErrorCode) {
    super(code);
    this.name = 'ProviderStreamError';
  }
}

const MAX_BYTES = 4 * 1024 * 1024;
const MAX_FRAME = 128 * 1024;
const MAX_EVENTS = 10_000;

function record(value: unknown): Record<string, unknown> {
  if (!value || typeof value !== 'object' || Array.isArray(value)) {
    throw new ProviderStreamError('PROVIDER_STREAM_INVALID');
  }
  return value as Record<string, unknown>;
}

function tokenCount(value: unknown): number | null {
  if (value === null || value === undefined) return null;
  if (typeof value !== 'number' || !Number.isSafeInteger(value) || value < 0) {
    throw new ProviderStreamError('PROVIDER_STREAM_INVALID');
  }
  return value;
}

function parseUsage(value: unknown): StreamUsage {
  const data = record(value);
  // Missing cost is unknown, never evidence of free access. Reject reported
  // nonzero or malformed cost; this cannot undo a provider charge.
  if (data.cost !== undefined && data.cost !== null) {
    const zero =
      data.cost === 0 ||
      (typeof data.cost === 'string' && /^0+(?:\.0+)?$/.test(data.cost));
    if (!zero) throw new ProviderStreamError('PROVIDER_COST_UNSAFE');
  }
  return {
    inputTokens: tokenCount(data.prompt_tokens),
    outputTokens: tokenCount(data.completion_tokens),
    totalTokens: tokenCount(data.total_tokens),
  };
}

// Decode a supplied OpenAI-compatible SSE body. No transport or credentials
// are accepted here. Finish is emitted only after a valid [DONE] event.
export async function* decodeTextStream(
  body: ReadableStream<Uint8Array>,
  signal?: AbortSignal,
): AsyncGenerator<ProviderStreamEvent> {
  const reader = body.getReader();
  const timeout = AbortSignal.timeout(30_000);
  const bounded = signal ? AbortSignal.any([signal, timeout]) : timeout;
  const decoder = new TextDecoder('utf-8', { fatal: true });
  let buffer = '';
  let dataLines: string[] = [];
  let frameLength = 0;
  let eventName = '';
  let bytes = 0;
  let count = 0;
  let reason: 'stop' | 'length' | 'content_filter' | null = null;
  let usage: StreamUsage | null = null;
  let completed = false;

  function checkAbort() {
    if (!bounded.aborted) return;
    throw new ProviderStreamError(
      signal?.aborted ? 'PROVIDER_STREAM_CANCELLED' : 'PROVIDER_STREAM_TIMEOUT',
    );
  }

  function cancelRead() {
    void reader.cancel().catch(() => undefined);
  }

  function consumeFrame(): ProviderStreamEvent | undefined {
    const payload = dataLines.join('\n');
    const event = eventName;
    dataLines = [];
    frameLength = 0;
    eventName = '';
    if (event === 'error') {
      throw new ProviderStreamError('PROVIDER_STREAM_FAILED');
    }
    if (!payload) return undefined;
    count += 1;
    if (count > MAX_EVENTS) {
      throw new ProviderStreamError('PROVIDER_STREAM_LIMIT');
    }
    if (payload === '[DONE]') {
      if (!reason) {
        throw new ProviderStreamError('PROVIDER_STREAM_TRUNCATED');
      }
      completed = true;
      return { type: 'finish', reason, usage };
    }
    checkJsonFields(payload);
    const chunk = record(JSON.parse(payload) as unknown);
    if (chunk.error !== undefined && chunk.error !== null) {
      throw new ProviderStreamError('PROVIDER_STREAM_FAILED');
    }
    if (chunk.usage !== undefined && chunk.usage !== null) {
      if (usage) throw new ProviderStreamError('PROVIDER_STREAM_INVALID');
      usage = parseUsage(chunk.usage);
    }
    if (!Array.isArray(chunk.choices) || chunk.choices.length > 1) {
      throw new ProviderStreamError('PROVIDER_STREAM_INVALID');
    }
    if (chunk.choices.length === 0) {
      if (chunk.usage === undefined || chunk.usage === null) {
        throw new ProviderStreamError('PROVIDER_STREAM_INVALID');
      }
      return undefined;
    }
    if (reason) throw new ProviderStreamError('PROVIDER_STREAM_INVALID');
    const choice = record(chunk.choices[0]);
    if (choice.index !== undefined && choice.index !== 0) {
      throw new ProviderStreamError('PROVIDER_STREAM_UNSUPPORTED');
    }
    const delta = record(choice.delta ?? {});
    if (delta.tool_calls != null || delta.function_call != null) {
      throw new ProviderStreamError('PROVIDER_STREAM_UNSUPPORTED');
    }
    if (choice.finish_reason === 'error') {
      throw new ProviderStreamError('PROVIDER_STREAM_FAILED');
    }
    if (choice.finish_reason != null) {
      const finish = choice.finish_reason;
      if (
        finish !== 'stop' &&
        finish !== 'length' &&
        finish !== 'content_filter'
      ) {
        throw new ProviderStreamError('PROVIDER_STREAM_UNSUPPORTED');
      }
      reason = finish;
    }
    if (delta.content == null || delta.content === '') return undefined;
    if (typeof delta.content !== 'string') {
      throw new ProviderStreamError('PROVIDER_STREAM_UNSUPPORTED');
    }
    return { type: 'text_delta', text: delta.content };
  }

  function consumeLine(line: string): ProviderStreamEvent | undefined {
    if (line === '') return consumeFrame();
    frameLength += line.length + 1;
    if (frameLength > MAX_FRAME) {
      throw new ProviderStreamError('PROVIDER_STREAM_LIMIT');
    }
    if (line.startsWith(':')) return undefined;
    const colon = line.indexOf(':');
    const field = colon < 0 ? line : line.slice(0, colon);
    let value = colon < 0 ? '' : line.slice(colon + 1);
    if (value.startsWith(' ')) value = value.slice(1);
    if (field === 'data') dataLines.push(value);
    if (field === 'event') eventName = value;
    return undefined;
  }

  bounded.addEventListener('abort', cancelRead, { once: true });
  try {
    checkAbort();
    while (true) {
      const chunk = await reader.read();
      checkAbort();
      if (chunk.done) break;
      bytes += chunk.value.byteLength;
      if (bytes > MAX_BYTES) {
        throw new ProviderStreamError('PROVIDER_STREAM_LIMIT');
      }
      buffer += decoder.decode(chunk.value, { stream: true });
      // Support LF, CRLF and CR, including CRLF split across chunks.
      let boundary = buffer.search(/[\r\n]/);
      while (boundary >= 0) {
        if (buffer[boundary] === '\r' && boundary === buffer.length - 1) {
          break;
        }
        const width = buffer.slice(boundary, boundary + 2) === '\r\n' ? 2 : 1;
        const line = buffer.slice(0, boundary);
        buffer = buffer.slice(boundary + width);
        const event = consumeLine(line);
        if (event) yield event;
        if (completed) return;
        checkAbort();
        boundary = buffer.search(/[\r\n]/);
      }
      if (buffer.length + frameLength > MAX_FRAME) {
        throw new ProviderStreamError('PROVIDER_STREAM_LIMIT');
      }
    }
    buffer += decoder.decode();
    if (buffer.endsWith('\r')) {
      const event = consumeLine(buffer.slice(0, -1));
      if (event) yield event;
      if (completed) return;
    }
    throw new ProviderStreamError('PROVIDER_STREAM_TRUNCATED');
  } catch (error) {
    checkAbort();
    if (error instanceof ProviderStreamError) throw error;
    throw new ProviderStreamError('PROVIDER_STREAM_INVALID');
  } finally {
    bounded.removeEventListener('abort', cancelRead);
    cancelRead();
    reader.releaseLock();
  }
}
