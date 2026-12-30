import { readTransportJson } from '@/server/python-json';
// Server-only dashboard compatibility. Cookies/session selection stay in Next.js.
import { z } from 'zod';
import { privateReadOrigin } from '../python-core';
import type { createSupabaseServerClient } from '../supabase/server';
import { activityPageSchema } from './python-activity';
import { pythonActiveWorkspace } from './python-active-workspace';

const uuid = z.string().uuid();
const count = z.number().int().nonnegative().max(Number.MAX_SAFE_INTEGER);
const schema = z
  .object({
    visible_workspace_count: count.max(1000),
    workspace: z
      .object({
        id: uuid,
        name: z.string(),
        kind: z.enum(['personal', 'organization']),
        role: z.enum(['owner', 'admin', 'manager', 'member', 'viewer']),
      })
      .strict()
      .nullable(),
    organization: z
      .object({ id: uuid, name: z.string(), slug: z.string() })
      .strict()
      .nullable(),
    active_member_count: count.nullable(),
    recent_activity: activityPageSchema.nullable(),
  })
  .strict();

export type DashboardSummary = z.infer<typeof schema>;

function unavailable(): never {
  throw new Error('Dashboard unavailable');
}

function valid(data: DashboardSummary, workspaceId: string | null) {
  const { workspace, organization, active_member_count, recent_activity } =
    data;
  if (!workspaceId)
    return (
      workspace === null &&
      organization === null &&
      active_member_count === null &&
      recent_activity === null
    );
  if (
    !workspace ||
    workspace.id !== workspaceId.toLowerCase() ||
    data.visible_workspace_count === 0 ||
    (workspace.kind === 'organization') !== (organization !== null)
  )
    return false;
  const admin = workspace.role === 'owner' || workspace.role === 'admin';
  if (!admin) return active_member_count === null && recent_activity === null;
  if (
    active_member_count === null ||
    active_member_count < 1 ||
    !recent_activity
  )
    return false;
  const { events, next_cursor } = recent_activity;
  const last = events.at(-1);
  return (
    events.length <= 10 &&
    new Set(events.map((event) => event.id)).size === events.length &&
    events.every((event) => event.workspace_id === workspace.id) &&
    (next_cursor === null ||
      (events.length === 10 &&
        last !== undefined &&
        next_cursor.id === last.id &&
        next_cursor.created_at === last.created_at))
  );
}

export async function readPythonDashboard(
  origin: string,
  token: string,
  workspaceId: string | null,
): Promise<DashboardSummary> {
  try {
    if (workspaceId !== null && !uuid.safeParse(workspaceId).success)
      return unavailable();
    const url = new URL('/v1/dashboard/summary', privateReadOrigin(origin));
    if (workspaceId) url.searchParams.set('workspace_id', workspaceId);
    const response = await fetch(url, {
      headers: { Authorization: 'Bearer ' + token },
      redirect: 'error',
      cache: 'no-store',
      signal: AbortSignal.timeout(12_000),
    });
    if (response.status !== 200) return unavailable();
    const parsed = schema.safeParse(
      await readTransportJson(response, 2 * 1024 * 1024),
    );
    if (!parsed.success || !valid(parsed.data, workspaceId))
      return unavailable();
    return parsed.data;
  } catch {
    return unavailable();
  }
}

type ServerClient = Awaited<ReturnType<typeof createSupabaseServerClient>>;

export async function loadPythonDashboard(
  client: ServerClient,
  userId: string,
  requested: string | undefined,
): Promise<DashboardSummary> {
  const origin = process.env.PYTHON_CORE_URL;
  if (!origin) return unavailable();
  const {
    data: { session },
    error: sessionError,
  } = await client.auth.getSession();
  if (sessionError || !session || session.user.id !== userId)
    return unavailable();

  const python = await pythonActiveWorkspace(
    client,
    userId,
    requested ?? null,
    'resolve',
  );
  if (python) {
    if (python.status !== 200) return unavailable();
    return readPythonDashboard(
      origin,
      session.access_token,
      python.activeWorkspaceId,
    );
  }

  // Preserve the active cookie only if the caller still has membership.
  // This selects an identity, not dashboard statistics.
  let selected: string | null = null;
  if (requested && uuid.safeParse(requested).success) {
    const { data, error } = await client
      .from('workspace_members')
      .select('workspace_id')
      .eq('user_id', userId)
      .eq('workspace_id', requested)
      .eq('status', 'active')
      .maybeSingle();
    if (error || (data && data.workspace_id !== requested.toLowerCase()))
      return unavailable();
    selected = data?.workspace_id ?? null;
  }
  if (!selected) {
    const { data, error } = await client
      .from('workspace_members')
      .select('workspace_id')
      .eq('user_id', userId)
      .eq('status', 'active')
      .order('joined_at', { ascending: true })
      .order('workspace_id', { ascending: true })
      .limit(1)
      .maybeSingle();
    if (error) return unavailable();
    selected = data?.workspace_id ?? null;
  }
  return readPythonDashboard(origin, session.access_token, selected);
}
