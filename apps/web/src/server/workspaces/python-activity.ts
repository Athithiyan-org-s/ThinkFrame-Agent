import { readTransportJson } from '@/server/python-json';
// Private core remains responsible for caller-scoped activity authorization.
import { NextResponse } from 'next/server';
import { z } from 'zod';
import { privateReadOrigin } from '../python-core';

const timestamp = z.string().datetime({ offset: true });
const cursorSchema = z
  .object({
    created_at: timestamp,
    id: z.string().uuid(),
  })
  .strict();
const pageSchema = z
  .object({
    events: z
      .array(
        z
          .object({
            id: z.string().uuid(),
            actor_user_id: z.string().uuid().nullable(),
            workspace_id: z.string().uuid(),
            event_type: z.string().regex(/^[a-zA-Z0-9_.:-]{1,128}$/),
            created_at: timestamp,
          })
          .strict(),
      )
      .max(100),
    next_cursor: cursorSchema.nullable(),
  })
  .strict();

export function activityError(error: string, status: number) {
  return NextResponse.json(
    { error },
    { status, headers: { 'Cache-Control': 'no-store' } },
  );
}

export async function readPythonWorkspaceActivity(
  origin: string,
  token: string,
  workspaceId: string,
  query: URLSearchParams,
) {
  if (!z.string().uuid().safeParse(workspaceId).success)
    return activityError('Forbidden', 403);
  const keys = [...query.keys()];
  if (
    new Set(keys).size !== keys.length ||
    keys.some(
      (key) =>
        !['limit', 'before_created_at', 'before_id', 'category'].includes(key),
    )
  )
    return activityError('Invalid activity pagination', 400);
  const rawLimit = query.get('limit') ?? '25';
  const limit = Number(rawLimit);
  const beforeTime = query.get('before_created_at');
  const beforeId = query.get('before_id');
  const category = query.get('category');
  if (
    (category !== null && !/^[a-z][a-z0-9]{0,31}$/.test(category)) ||
    !/^\d{1,3}$/.test(rawLimit) ||
    !Number.isInteger(limit) ||
    limit < 1 ||
    limit > 100 ||
    (beforeTime === null) !== (beforeId === null) ||
    (beforeTime !== null &&
      (beforeTime.length > 40 ||
        !timestamp.safeParse(beforeTime).success ||
        !z.string().uuid().safeParse(beforeId).success))
  )
    return activityError('Invalid activity pagination', 400);
  try {
    const url = new URL(
      '/v1/workspaces/' + workspaceId + '/activity',
      privateReadOrigin(origin),
    );
    url.searchParams.set('limit', String(limit));
    if (category !== null) url.searchParams.set('category', category);
    if (beforeTime !== null && beforeId !== null) {
      url.searchParams.set('before_created_at', beforeTime);
      url.searchParams.set('before_id', beforeId);
    }
    const response = await fetch(url, {
      headers: { Authorization: 'Bearer ' + token },
      redirect: 'error',
      cache: 'no-store',
      signal: AbortSignal.timeout(12_000),
    });
    if (response.status === 401) return activityError('Unauthorized', 401);
    if (response.status === 403) return activityError('Forbidden', 403);
    if (response.status === 400 || response.status === 422)
      return activityError('Invalid activity pagination', 400);
    if (response.status !== 200)
      return activityError('Activity unavailable', 503);
    const parsed = pageSchema.safeParse(
      await readTransportJson(response, 2 * 1024 * 1024),
    );
    if (!parsed.success) return activityError('Activity unavailable', 502);
    const { events, next_cursor } = parsed.data;
    const last = events.at(-1);
    if (
      events.length > limit ||
      new Set(events.map((event) => event.id)).size !== events.length ||
      events.some(
        (event) =>
          event.workspace_id !== workspaceId.toLowerCase() ||
          (category !== null && !event.event_type.startsWith(category + '.')),
      ) ||
      (next_cursor !== null &&
        (events.length !== limit ||
          !last ||
          next_cursor.id !== last.id ||
          next_cursor.created_at !== last.created_at))
    )
      return activityError('Activity unavailable', 502);
    return NextResponse.json(parsed.data, {
      headers: { 'Cache-Control': 'no-store' },
    });
  } catch {
    return activityError('Activity unavailable', 503);
  }
}

export { pageSchema as activityPageSchema };
