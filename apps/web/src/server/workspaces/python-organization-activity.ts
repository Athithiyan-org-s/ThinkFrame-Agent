import { readTransportJson } from '@/server/python-json';
import { NextResponse } from 'next/server';
import { z } from 'zod';
import { privateReadOrigin } from '../python-core';
import { activityError, activityPageSchema } from './python-activity';

const uuid = z.string().uuid();
const timestamp = z
  .string()
  .max(40)
  .regex(
    /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{1,6})?(?:Z|[+-]\d{2}:\d{2})$/,
  )
  .datetime({ offset: true });
const filters = z
  .object({
    workspace_id: uuid,
    from_created_at: timestamp,
    to_created_at: timestamp,
    category: z
      .string()
      .regex(/^[a-z][a-z0-9]{0,31}$/)
      .optional(),
    limit: z
      .string()
      .regex(/^\d{1,3}$/)
      .default('25'),
    before_created_at: timestamp.optional(),
    before_id: uuid.optional(),
  })
  .strict();

// Date.parse retains milliseconds only; preserve the remaining microseconds
// used by the database keyset. Reject invalid or non-finite timestamps.
function timeKey(value: string): bigint | null {
  if (!timestamp.safeParse(value).success) return null;
  const ms = Date.parse(value);
  if (!Number.isFinite(ms)) return null;
  const fraction = /\.(\d{1,6})(?:Z|[+-]\d{2}:\d{2})$/.exec(value)?.[1];
  const micros = (fraction ?? '').padEnd(6, '0').slice(3);
  return BigInt(ms) * BigInt(1000) + BigInt(micros || '0');
}

export async function readPythonOrganizationActivity(
  origin: string,
  token: string,
  organizationId: string,
  query: URLSearchParams,
) {
  if (!uuid.safeParse(organizationId).success)
    return activityError('Forbidden', 403);
  const keys = [...query.keys()];
  const parsed = filters.safeParse(Object.fromEntries(query));
  if (new Set(keys).size !== keys.length || !parsed.success)
    return activityError('Invalid organization activity filters', 400);
  const q = parsed.data;
  const limit = Number(q.limit);
  const start = timeKey(q.from_created_at);
  const end = timeKey(q.to_created_at);
  const before =
    q.before_created_at === undefined ? null : timeKey(q.before_created_at);
  if (
    limit < 1 ||
    limit > 100 ||
    start === null ||
    end === null ||
    end <= start ||
    end - start > BigInt(31 * 86400000) * BigInt(1000) ||
    (q.before_created_at === undefined) !== (q.before_id === undefined) ||
    (q.before_created_at !== undefined &&
      (before === null || before < start || before >= end))
  )
    return activityError('Invalid organization activity filters', 400);

  try {
    const url = new URL(
      '/v1/organizations/' + organizationId + '/activity',
      privateReadOrigin(origin),
    );
    for (const [key, value] of Object.entries(q))
      if (value !== undefined) url.searchParams.set(key, value);
    const response = await fetch(url, {
      headers: { Authorization: 'Bearer ' + token },
      cache: 'no-store',
      redirect: 'error',
      signal: AbortSignal.timeout(12_000),
    });
    if (response.status === 401) return activityError('Unauthorized', 401);
    if (response.status === 403) return activityError('Forbidden', 403);
    if (response.status === 400 || response.status === 422)
      return activityError('Invalid organization activity filters', 400);
    if (response.status !== 200)
      return activityError('Activity unavailable', 503);
    const result = activityPageSchema.safeParse(
      await readTransportJson(response, 2 * 1024 * 1024),
    );
    if (!result.success) return activityError('Activity unavailable', 502);
    const { events, next_cursor } = result.data;
    const last = events.at(-1);
    let previousTime = before;
    let previousId = q.before_id?.toLowerCase();
    for (const event of events) {
      const eventTime = timeKey(event.created_at);
      const eventId = event.id.toLowerCase();
      if (
        eventTime === null ||
        eventTime < start ||
        eventTime >= end ||
        (previousTime !== null &&
          (eventTime > previousTime ||
            (eventTime === previousTime &&
              (previousId === undefined || eventId >= previousId))))
      )
        return activityError('Activity unavailable', 502);
      previousTime = eventTime;
      previousId = eventId;
    }
    if (
      events.length > limit ||
      new Set(events.map((event) => event.id)).size !== events.length ||
      events.some(
        (event) =>
          event.workspace_id !== q.workspace_id.toLowerCase() ||
          (q.category !== undefined &&
            !event.event_type.startsWith(q.category + '.')),
      ) ||
      (next_cursor !== null &&
        (events.length !== limit ||
          !last ||
          last.id !== next_cursor.id ||
          last.created_at !== next_cursor.created_at))
    )
      return activityError('Activity unavailable', 502);
    return NextResponse.json(result.data, {
      headers: { 'Cache-Control': 'no-store' },
    });
  } catch {
    return activityError('Activity unavailable', 503);
  }
}
