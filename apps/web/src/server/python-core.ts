// Called only by the server route; configuration and tokens are passed in.
import { NextResponse } from 'next/server';
import { z } from 'zod';
import { readTransportJson } from './python-json';

const profileSchema = z.object({
  profile: z
    .object({
      user_id: z.string().uuid(),
      display_name: z.string().nullable(),
      avatar_path: z.string().nullable(),
      preferences: z.custom<unknown>((value) => value !== undefined),
      updated_at: z.string(),
    })
    .nullable(),
});

const workspaceSchema = z.object({
  workspaces: z
    .array(
      z.object({
        workspace_id: z.string().uuid(),
        role: z.enum(['owner', 'admin', 'manager', 'member', 'viewer']),
        status: z.literal('active'),
        workspaces: z
          .object({
            id: z.string().uuid(),
            name: z.string(),
            kind: z.enum(['personal', 'organization']),
            organization_id: z.string().uuid().nullable(),
            created_at: z.string(),
          })
          .nullable(),
      }),
    )
    .max(1000),
});

export function privateCoreOrigin(origin: string) {
  const url = new URL(origin);
  if (
    url.username ||
    url.password ||
    url.pathname !== '/' ||
    url.search ||
    url.hash ||
    (url.protocol !== 'https:' &&
      !(
        url.protocol === 'http:' &&
        ['localhost', '127.0.0.1', '[::1]'].includes(url.hostname)
      ))
  )
    throw new Error('Invalid private API origin');

  return url;
}

// Only the workspace read routes explicitly allowlisted by the Go gateway
// use this transport. Internal BFF commands stay on the private core.
export function privateReadOrigin(origin: string) {
  const selected = process.env.THINKFRAME_WORKSPACE_READ_GATEWAY;
  if (selected === undefined) return privateCoreOrigin(origin);
  const url = privateCoreOrigin(selected);
  if (
    url.protocol !== 'http:' ||
    !['127.0.0.1', '[::1]'].includes(url.hostname) ||
    !url.port
  ) {
    throw new Error('Invalid loopback gateway address');
  }
  return url;
}

async function requestPython<T>(
  origin: string,
  token: string,
  path: '/v1/profile' | '/v1/workspaces',
  schema: z.ZodType<T>,
  valid: (data: T) => boolean,
  error: string,
  write?: { method: 'PATCH' | 'POST'; body: object },
) {
  const fail = (status: number) =>
    NextResponse.json(
      { error: status === 401 ? 'Unauthorized' : error },
      { status, headers: { 'Cache-Control': 'no-store' } },
    );
  try {
    const url = privateReadOrigin(origin);

    const headers: Record<string, string> = {
      Authorization: `Bearer ${token}`,
    };
    if (write) headers['Content-Type'] = 'application/json';
    const response = await fetch(new URL(path, url), {
      headers,
      ...(write
        ? { method: write.method, body: JSON.stringify(write.body) }
        : {}),
      cache: 'no-store',
      redirect: 'error',
      signal: AbortSignal.timeout(12000),
    });
    if (!response.ok) {
      if (write && response.status === 400) {
        const upstream = z
          .object({ detail: z.string() })
          .safeParse(await readTransportJson(response, 4096));
        const allowed =
          write.method === 'POST'
            ? ['Invalid input', 'Invalid body', 'Slug already exists.']
            : [
                'Invalid body',
                'Display name must be 1–120 characters.',
                'Preferences must be an object.',
                'No editable fields.',
              ];
        const message =
          upstream.success && allowed.includes(upstream.data.detail)
            ? upstream.data.detail
            : error;
        return NextResponse.json(
          { error: message },
          { status: 400, headers: { 'Cache-Control': 'no-store' } },
        );
      }
      if (write && response.status === 413) return fail(413);
      return fail(response.status === 401 ? 401 : 503);
    }
    if (write && response.status !== (write.method === 'POST' ? 201 : 200))
      return fail(502);
    const data = schema.safeParse(
      await readTransportJson(response, 2 * 1024 * 1024),
    );
    if (!data.success || !valid(data.data)) return fail(502);
    return NextResponse.json(data.data, {
      status: write?.method === 'POST' ? 201 : 200,
      headers: { 'Cache-Control': 'no-store' },
    });
  } catch {
    return fail(503);
  }
}

export function readPythonProfile(
  origin: string,
  userId: string,
  token: string,
) {
  return requestPython(
    origin,
    token,
    '/v1/profile',
    profileSchema,
    (data) => !data.profile || data.profile.user_id === userId,
    'Profile fetch failed',
  );
}

export function readPythonWorkspaces(origin: string, token: string) {
  return requestPython(
    origin,
    token,
    '/v1/workspaces',
    workspaceSchema,
    (data) => {
      const ids = new Set<string>();
      for (const row of data.workspaces) {
        if (
          ids.has(row.workspace_id) ||
          (row.workspaces && row.workspaces.id !== row.workspace_id)
        )
          return false;
        ids.add(row.workspace_id);
      }
      return true;
    },
    'Could not load workspaces',
  );
}

const updatedProfileSchema = z.object({
  profile: profileSchema.shape.profile.unwrap().extend({
    created_at: z.string(),
  }),
});

export function updatePythonProfile(
  origin: string,
  userId: string,
  token: string,
  body: object,
) {
  return requestPython(
    origin,
    token,
    '/v1/profile',
    updatedProfileSchema,
    (data) => data.profile.user_id === userId,
    'Profile update failed',
    { method: 'PATCH', body },
  );
}

export function createPythonOrganization(
  origin: string,
  token: string,
  body: object,
) {
  return requestPython(
    origin,
    token,
    '/v1/workspaces',
    z.object({ workspaceId: z.string().uuid() }),
    () => true,
    'Organization creation failed.',
    { method: 'POST', body },
  );
}
