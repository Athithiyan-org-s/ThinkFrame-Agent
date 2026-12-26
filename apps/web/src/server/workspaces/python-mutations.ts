// Server-only mutation transport. Never retry through legacy routes.
import { NextResponse } from 'next/server';
import { z } from 'zod';
import { privateCoreOrigin } from '../python-core';
import { readTransportJson } from '../python-json';

const identifier = z.string().uuid();
const outcomeUnknown = 'Mutation outcome unknown. Reload before retrying.';
const memberSchema = z.object({
  id: identifier,
  workspace_id: identifier,
  user_id: identifier,
  role: z.enum(['admin', 'manager', 'member', 'viewer']),
  status: z.enum(['active', 'pending', 'suspended', 'revoked']),
  joined_at: z.string().nullable(),
  created_at: z.string(),
  updated_at: z.string(),
});

const errors = {
  settings: {
    400: [
      'Workspace name required',
      'Organization name and slug are required.',
      'Personal workspaces have no organization settings.',
      'Invalid body',
    ],
    403: [
      'Organization slug already exists.',
      'Workspace settings update denied.',
    ],
    404: ['Workspace not found'],
  },
  role: {
    400: ['Invalid role change', 'Invalid body'],
    403: ['Role change denied by policy'],
  },
  remove: {
    400: ['Member id required', 'Invalid body'],
    403: ['Removal denied by policy'],
  },
};

type Operation = keyof typeof errors;

function failure(message: string, status: number) {
  return NextResponse.json(
    { error: message },
    { status, headers: { 'Cache-Control': 'no-store' } },
  );
}

async function mutate<T>(
  origin: string,
  token: string,
  workspaceId: string,
  operation: Operation,
  body: object,
  schema: z.ZodType<T>,
  validate: (data: T) => boolean,
) {
  if (!identifier.safeParse(workspaceId).success) {
    if (operation === 'settings') return failure('Workspace not found', 404);
    return failure(
      operation === 'role'
        ? 'Role change denied by policy'
        : 'Removal denied by policy',
      403,
    );
  }
  try {
    const path =
      '/v1/workspaces/' +
      workspaceId +
      (operation === 'settings' ? '' : '/members');
    const response = await fetch(new URL(path, privateCoreOrigin(origin)), {
      method: operation === 'remove' ? 'DELETE' : 'PATCH',
      headers: {
        Authorization: 'Bearer ' + token,
        'Content-Type': 'application/json',
      },
      body: JSON.stringify(body),
      cache: 'no-store',
      redirect: 'error',
      signal: AbortSignal.timeout(15_000),
    });
    if (!response.ok) {
      if (response.status === 401) return failure('Unauthorized', 401);
      if (response.status === 413)
        return failure('Request body too large', 413);
      const parsed = z
        .object({ detail: z.string() })
        .safeParse(await readTransportJson(response, 4096));
      const allowed = (
        errors[operation] as Record<number, readonly string[] | undefined>
      )[response.status];
      if (parsed.success && allowed?.includes(parsed.data.detail))
        return failure(parsed.data.detail, response.status);
      return failure(outcomeUnknown, 503);
    }
    if (response.status !== 200) return failure(outcomeUnknown, 503);
    const parsed = schema.safeParse(
      await readTransportJson(response, 128 * 1024),
    );
    if (!parsed.success || !validate(parsed.data))
      return failure(outcomeUnknown, 503);
    return NextResponse.json(parsed.data, {
      headers: { 'Cache-Control': 'no-store' },
    });
  } catch {
    return failure(outcomeUnknown, 503);
  }
}

export function updatePythonWorkspaceSettings(
  origin: string,
  token: string,
  workspaceId: string,
  body: object,
) {
  return mutate(
    origin,
    token,
    workspaceId,
    'settings',
    body,
    z.object({ workspaceId: identifier }),
    (data) => data.workspaceId === workspaceId.toLowerCase(),
  );
}

export function changePythonWorkspaceMember(
  origin: string,
  token: string,
  workspaceId: string,
  body: Record<string, unknown>,
) {
  return mutate(
    origin,
    token,
    workspaceId,
    'role',
    body,
    z.object({ member: memberSchema }),
    (data) =>
      data.member.workspace_id === workspaceId.toLowerCase() &&
      typeof body.userId === 'string' &&
      data.member.user_id === body.userId.toLowerCase() &&
      data.member.role === body.role,
  );
}

export function removePythonWorkspaceMember(
  origin: string,
  token: string,
  workspaceId: string,
  input: string | Record<string, unknown>,
) {
  return mutate(
    origin,
    token,
    workspaceId,
    'remove',
    typeof input === 'string' ? { userId: input } : input,
    z.object({ ok: z.literal(true) }),
    () => true,
  );
}
