import { readTransportJson } from '@/server/python-json';
// Server-side read compatibility; no database service credentials are used.
import { NextResponse } from 'next/server';
import { z } from 'zod';
import { privateCoreOrigin } from '../python-core';

const detailSchema = z.object({
  workspace: z.object({
    id: z.string().uuid(),
    name: z.string(),
    kind: z.enum(['personal', 'organization']),
    organization_id: z.string().uuid().nullable(),
    created_by: z.string().uuid(),
    updated_at: z.string(),
  }),
  organization: z
    .object({ id: z.string().uuid(), name: z.string(), slug: z.string() })
    .nullable(),
});

const membersSchema = z.object({
  members: z
    .array(
      z.object({
        id: z.string().uuid(),
        user_id: z.string().uuid(),
        role: z.enum(['owner', 'admin', 'manager', 'member', 'viewer']),
        status: z.enum(['active', 'pending', 'suspended', 'revoked']),
        joined_at: z.string().nullable(),
      }),
    )
    .max(1000),
});

function errorResponse(error: string, status: number) {
  return NextResponse.json(
    { error },
    { status, headers: { 'Cache-Control': 'no-store' } },
  );
}

async function read<T>(
  origin: string,
  token: string,
  workspaceId: string,
  members: boolean,
  schema: z.ZodType<T>,
  validate: (data: T) => boolean,
) {
  const unavailable = members
    ? 'Unavailable'
    : 'Workspace settings unavailable';
  if (!z.string().uuid().safeParse(workspaceId).success) {
    return members
      ? errorResponse('Forbidden', 403)
      : errorResponse('Workspace not found', 404);
  }
  try {
    const path = '/v1/workspaces/' + workspaceId + (members ? '/members' : '');
    const response = await fetch(new URL(path, privateCoreOrigin(origin)), {
      headers: { Authorization: 'Bearer ' + token },
      cache: 'no-store',
      redirect: 'error',
      signal: AbortSignal.timeout(12_000),
    });
    if (!response.ok) {
      if (response.status === 401) {
        return errorResponse('Unauthorized', 401);
      }
      const body = z
        .object({ detail: z.string() })
        .safeParse(await readTransportJson(response, 2 * 1024 * 1024));
      if (body.success) {
        const detail = body.data.detail;
        if (members && response.status === 403 && detail === 'Forbidden') {
          return errorResponse('Forbidden', 403);
        }
        if (
          !members &&
          response.status === 404 &&
          (detail === 'Workspace not found' ||
            detail === 'Organization not found')
        ) {
          return errorResponse(detail, 404);
        }
        if (
          response.status === 500 &&
          (members
            ? detail === 'Unavailable'
            : detail === 'Organization settings unavailable')
        ) {
          return errorResponse(detail, 500);
        }
      }
      return errorResponse(unavailable, 503);
    }
    if (response.status !== 200) return errorResponse(unavailable, 502);
    const data = schema.safeParse(
      await readTransportJson(response, 2 * 1024 * 1024),
    );
    if (!data.success || !validate(data.data)) {
      return errorResponse(unavailable, 502);
    }
    return NextResponse.json(data.data, {
      headers: { 'Cache-Control': 'no-store' },
    });
  } catch {
    return errorResponse(unavailable, 503);
  }
}

export function readPythonWorkspaceDetail(
  origin: string,
  token: string,
  workspaceId: string,
) {
  return read(origin, token, workspaceId, false, detailSchema, (data) => {
    const workspace = data.workspace;
    if (workspace.id !== workspaceId.toLowerCase()) return false;
    if (workspace.kind === 'personal') {
      return workspace.organization_id === null && data.organization === null;
    }
    return (
      data.organization !== null &&
      data.organization.id === workspace.organization_id
    );
  });
}

export function readPythonWorkspaceMembers(
  origin: string,
  token: string,
  workspaceId: string,
  userId: string,
) {
  return read(origin, token, workspaceId, true, membersSchema, (data) => {
    const ids = new Set(data.members.map((member) => member.id));
    const users = new Set(data.members.map((member) => member.user_id));
    return (
      ids.size === data.members.length &&
      users.size === data.members.length &&
      data.members.some(
        (member) =>
          member.user_id === userId &&
          member.status === 'active' &&
          (member.role === 'owner' || member.role === 'admin'),
      )
    );
  });
}
