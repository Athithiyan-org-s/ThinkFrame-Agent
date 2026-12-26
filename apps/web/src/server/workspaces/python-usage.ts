import { usageSummarySchema, usageTimestamp } from '@ai-platform/contracts';
import { z } from 'zod';
import { privateReadOrigin } from '../python-core';

const uuid = z.string().uuid();
const filters = z
  .object({
    workspaceId: uuid,
    organizationId: uuid.optional(),
    from: usageTimestamp,
    to: usageTimestamp,
    limit: z
      .string()
      .regex(/^\d{1,3}$/)
      .default('25'),
    beforeReservedAt: usageTimestamp.optional(),
    beforeId: uuid.optional(),
  })
  .strict();

// Database keysets preserve microseconds; Date.parse alone does not.
function timeKey(value: string): bigint | null {
  if (!usageTimestamp.safeParse(value).success) return null;
  const ms = Date.parse(value);
  if (!Number.isFinite(ms)) return null;
  const fraction = /\.(\d{1,6})(?:Z|[+-]\d{2}:\d{2})$/.exec(value)?.[1];
  const micros = (fraction ?? '').padEnd(6, '0').slice(3);
  return BigInt(ms) * BigInt(1000) + BigInt(micros || '0');
}

async function boundedJson(response: Response): Promise<unknown> {
  const reader = response.body?.getReader();
  if (!reader) throw new Error('Missing usage body');
  const decoder = new TextDecoder('utf-8', { fatal: true });
  let body = '';
  let bytes = 0;
  try {
    while (true) {
      const { done, value } = await reader.read();
      if (done) break;
      bytes += value.byteLength;
      if (bytes > 256 * 1024) throw new Error('Usage body too large');
      body += decoder.decode(value, { stream: true });
    }
    return JSON.parse(body + decoder.decode()) as unknown;
  } finally {
    await reader.cancel().catch(() => undefined);
    reader.releaseLock();
  }
}

export async function readPythonUsage(
  origin: string,
  token: string,
  query: URLSearchParams,
) {
  const keys = [...query.keys()];
  const parsed = filters.safeParse(Object.fromEntries(query));
  if (new Set(keys).size !== keys.length || !parsed.success)
    return { status: 400 as const };
  const q = parsed.data;
  const start = timeKey(q.from);
  const end = timeKey(q.to);
  const limit = Number(q.limit);
  const before = q.beforeReservedAt ? timeKey(q.beforeReservedAt) : null;
  if (
    start === null ||
    end === null ||
    end <= start ||
    end - start > BigInt(31 * 86400000) * BigInt(1000) ||
    limit < 1 ||
    limit > 100 ||
    (q.beforeReservedAt === undefined) !== (q.beforeId === undefined) ||
    (q.beforeReservedAt !== undefined &&
      (before === null || before < start || before >= end))
  )
    return { status: 400 as const };

  try {
    const url = new URL(
      '/v1/workspaces/' + q.workspaceId + '/usage',
      privateReadOrigin(origin),
    );
    url.searchParams.set('from_reserved_at', q.from);
    url.searchParams.set('to_reserved_at', q.to);
    url.searchParams.set('limit', q.limit);
    if (q.organizationId)
      url.searchParams.set('organization_id', q.organizationId);
    if (q.beforeReservedAt && q.beforeId) {
      url.searchParams.set('before_reserved_at', q.beforeReservedAt);
      url.searchParams.set('before_id', q.beforeId);
    }
    const response = await fetch(url, {
      headers: { Authorization: 'Bearer ' + token },
      cache: 'no-store',
      redirect: 'error',
      signal: AbortSignal.timeout(12000),
    });
    if (response.status === 401) return { status: 401 as const };
    if (response.status === 403) return { status: 403 as const };
    if (response.status === 400 || response.status === 422)
      return { status: 400 as const };
    if (response.status !== 200) return { status: 503 as const };
    const result = usageSummarySchema.safeParse(await boundedJson(response));
    if (!result.success) return { status: 502 as const };
    const data = result.data;
    if (
      data.workspace_id !== q.workspaceId.toLowerCase() ||
      data.organization_id !== (q.organizationId?.toLowerCase() ?? null) ||
      timeKey(data.from_reserved_at) !== start ||
      timeKey(data.to_reserved_at) !== end ||
      data.history.length > limit ||
      (before === null &&
        data.history.length !== Math.min(limit, data.counts.total))
    )
      return { status: 502 as const };
    let previousTime = before;
    let previousId = q.beforeId?.toLowerCase();
    for (const row of data.history) {
      const time = timeKey(row.reserved_at);
      const id = row.request_id.toLowerCase();
      const updated = row.lifecycle_updated_at
        ? timeKey(row.lifecycle_updated_at)
        : null;
      if (
        time === null ||
        time < start ||
        time >= end ||
        (updated === null && row.execution_state !== 'legacy_reserved') ||
        (updated !== null && updated < time) ||
        (previousTime !== null &&
          (time > previousTime ||
            (time === previousTime &&
              (previousId === undefined || id >= previousId))))
      )
        return { status: 502 as const };
      previousTime = time;
      previousId = id;
    }
    if (
      (data.next_cursor !== null &&
        (data.history.length !== limit ||
          data.counts.total <= data.history.length ||
          timeKey(data.next_cursor.reserved_at) !== previousTime ||
          data.next_cursor.id.toLowerCase() !== previousId)) ||
      (before === null &&
        data.counts.total > data.history.length &&
        data.next_cursor === null)
    )
      return { status: 502 as const };
    return { status: 200 as const, data };
  } catch {
    return { status: 503 as const };
  }
}
