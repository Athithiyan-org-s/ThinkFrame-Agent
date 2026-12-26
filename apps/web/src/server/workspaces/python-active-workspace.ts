import { pythonPrimary } from '@/server/python-primary';
// Session cookies stay with the retained client. Membership resolution
// belongs to the private Python core when this migration switch is enabled.
import 'server-only';
import type { createSupabaseServerClient } from '../supabase/server';
import { z } from 'zod';
import { privateCoreOrigin } from '../python-core';

type Client = Awaited<ReturnType<typeof createSupabaseServerClient>>;
type Result =
  | { status: 200; activeWorkspaceId: string | null }
  | { status: 400 | 401 | 403 | 503 };

const schema = z.object({ activeWorkspaceId: z.string().uuid().nullable() });

export async function pythonActiveWorkspace(
  client: Client,
  userId: string,
  workspaceId: string | null,
  action: 'resolve' | 'select',
): Promise<Result | null> {
  if (process.env.PYTHON_ACTIVE_WORKSPACE_ENABLED !== 'true')
    return pythonPrimary() ? { status: 503 } : null;
  const origin = process.env.PYTHON_CORE_URL;
  if (!origin || process.env.PYTHON_WORKSPACE_READS_ENABLED !== 'true')
    return { status: 503 };
  if (action === 'select' && !z.string().uuid().safeParse(workspaceId).success)
    return { status: 403 };
  try {
    const {
      data: { session },
      error,
    } = await client.auth.getSession();
    if (error || !session || session.user.id !== userId) return { status: 401 };
    const response = await fetch(
      new URL('/internal/workspaces/active', privateCoreOrigin(origin)),
      {
        method: 'POST',
        headers: {
          Authorization: 'Bearer ' + session.access_token,
          'Content-Type': 'application/json',
        },
        body: JSON.stringify({
          action,
          workspaceId:
            action === 'resolve' &&
            !z.string().uuid().safeParse(workspaceId).success
              ? null
              : workspaceId,
        }),
        cache: 'no-store',
        redirect: 'error',
        signal: AbortSignal.timeout(15_000),
      },
    );
    if (response.status !== 200) {
      await response.body?.cancel();
      const status = response.status;
      if (status === 400 || status === 401 || status === 403) return { status };
      return { status: 503 };
    }
    const raw = await response.text();
    if (raw.length > 512) return { status: 503 };
    const parsed = schema.strict().safeParse(JSON.parse(raw));
    if (
      !parsed.success ||
      (action === 'select' &&
        parsed.data.activeWorkspaceId !== workspaceId?.toLowerCase())
    )
      return { status: 503 };
    return { status: 200, activeWorkspaceId: parsed.data.activeWorkspaceId };
  } catch {
    return { status: 503 };
  }
}

const moduleMembershipSchema = z
  .object({
    membership: z
      .object({
        workspace_id: z.string().uuid(),
        role: z.enum(['owner', 'admin', 'manager', 'member', 'viewer']),
      })
      .strict()
      .nullable(),
  })
  .strict();

export async function pythonModuleMembership(
  client: Client,
  userId: string,
  requested: string | undefined,
) {
  const unavailable = { member: null, error: true } as const;
  if (process.env.PYTHON_ACTIVE_WORKSPACE_ENABLED !== 'true')
    return pythonPrimary() ? unavailable : null;
  try {
    if (process.env.PYTHON_WORKSPACE_READS_ENABLED !== 'true')
      return unavailable;
    const origin = process.env.PYTHON_CORE_URL;
    if (!origin) return unavailable;
    const {
      data: { session },
      error,
    } = await client.auth.getSession();
    if (error || !session || session.user.id !== userId) return unavailable;
    const response = await fetch(
      new URL(
        '/internal/workspaces/module-membership',
        privateCoreOrigin(origin),
      ),
      {
        method: 'POST',
        headers: {
          Authorization: 'Bearer ' + session.access_token,
          'Content-Type': 'application/json',
        },
        body: JSON.stringify({
          workspaceId: z.string().uuid().safeParse(requested).success
            ? requested
            : null,
        }),
        cache: 'no-store',
        redirect: 'error',
        signal: AbortSignal.timeout(12_000),
      },
    );
    if (response.status !== 200) {
      await response.body?.cancel();
      return unavailable;
    }
    const raw = await response.text();
    if (raw.length > 1024) return unavailable;
    const parsed = moduleMembershipSchema.safeParse(JSON.parse(raw));
    return parsed.success
      ? { member: parsed.data.membership, error: false }
      : unavailable;
  } catch {
    return unavailable;
  }
}
