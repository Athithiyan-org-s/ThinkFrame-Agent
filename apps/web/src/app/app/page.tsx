import { pythonPrimary } from '@/server/python-primary';
import Link from 'next/link';
import { cookies } from 'next/headers';
import { OrganizationActivity } from '@/components/app-shell/organization-activity';
import { WorkspaceUsage } from '@/components/app-shell/workspace-usage';
import { createSupabaseServerClient } from '@/server/supabase/server';
import { readPythonProfile } from '@/server/python-core';
import { z } from 'zod';
import {
  loadPythonDashboard,
  type DashboardSummary,
} from '@/server/workspaces/python-dashboard';

export default async function Dashboard() {
  const supabase = await createSupabaseServerClient();
  const {
    data: { user },
  } = await supabase.auth.getUser();
  if (!user) return null;

  const cookieStore = await cookies();
  const selectedWorkspace = cookieStore.get('active-workspace')?.value;
  const primary = pythonPrimary();
  const pythonEnabled =
    primary || process.env.PYTHON_DASHBOARD_READS_ENABLED === 'true';
  async function loadProfile() {
    const origin = process.env.PYTHON_CORE_URL;
    if (primary || origin) {
      try {
        const {
          data: { session },
          error,
        } = await supabase.auth.getSession();
        if (!origin || error || !session || session.user.id !== user!.id)
          return { data: null, error: true };
        const response = await readPythonProfile(
          origin,
          user!.id,
          session.access_token,
        );
        if (response.status !== 200) return { data: null, error: true };
        const parsed = z
          .object({
            profile: z
              .object({ display_name: z.string().nullable() })
              .nullable(),
          })
          .safeParse(await response.json());
        return parsed.success
          ? { data: parsed.data.profile, error: false }
          : { data: null, error: true };
      } catch {
        return { data: null, error: true };
      }
    }
    return Promise.resolve(
      supabase
        .from('profiles')
        .select('display_name')
        .eq('user_id', user!.id)
        .maybeSingle(),
    ).catch(() => ({ data: null, error: true }));
  }
  const { data: profile, error: profileError } = await loadProfile();
  let summary: DashboardSummary | null = null;
  let workspace: { id: string; name: string; kind: string } | null | undefined;
  let role: string | undefined;
  let workspaceReadFailed = false;
  if (pythonEnabled) {
    try {
      summary = await loadPythonDashboard(supabase, user.id, selectedWorkspace);
      workspace = summary.workspace;
      role = summary.workspace?.role;
    } catch {
      workspaceReadFailed = true;
    }
  } else {
    const { data: memberships, error: membershipError } = await Promise.resolve(
      supabase
        .from('workspace_members')
        .select('workspace_id,role')
        .eq('user_id', user.id)
        .eq('status', 'active'),
    ).catch(() => ({ data: null, error: true }));
    const workspaceIds = (memberships || []).map(
      (member) => member.workspace_id,
    );
    const { data: workspaces, error: workspaceError } = workspaceIds.length
      ? await Promise.resolve(
          supabase
            .from('workspaces')
            .select('id,name,kind')
            .in('id', workspaceIds),
        ).catch(() => ({ data: null, error: true }))
      : { data: [], error: null };
    const current =
      (memberships || []).find(
        (member) => member.workspace_id === selectedWorkspace,
      ) || memberships?.[0];
    workspace = (workspaces || []).find(
      (item) => item.id === current?.workspace_id,
    );
    role = current?.role;
    workspaceReadFailed = Boolean(membershipError || workspaceError);
  }
  const dashboardReadFailed = Boolean(profileError || workspaceReadFailed);
  const displayName =
    profile?.display_name || user.email?.split('@')[0] || 'there';

  return (
    <section className="dashboard-content">
      {dashboardReadFailed && (
        <div className="feedback feedback-error" role="alert">
          <strong>Some dashboard details could not be loaded.</strong>
          <p>
            Your account is still available. Refresh the page to retry the
            workspace and profile summary.
          </p>
          <Link href="/app">Refresh dashboard</Link>
        </div>
      )}
      <div className="dashboard-welcome">
        <p className="muted">Your workspace overview</p>
        <h2>Welcome back, {displayName}</h2>
        <p>
          Start with the account and workspace tools that are available today.
          AI features will be introduced as they are implemented and verified.
        </p>
      </div>

      <section
        aria-labelledby="dashboard-available-heading"
        className="dashboard-section"
      >
        <div className="dashboard-section-heading">
          <div>
            <p className="page-eyebrow">Available now</p>
            <h2 id="dashboard-available-heading">Your workspace foundation</h2>
          </div>
        </div>
        <div className="dashboard-grid">
          <article className="dashboard-card">
            <div className="card-icon" aria-hidden="true">
              <span>⌂</span>
            </div>
            <h3>Workspace</h3>
            <strong>{workspace?.name || 'No workspace selected'}</strong>
            <p className="muted">
              {role || 'Membership unavailable'}
              {workspace?.kind ? ' · ' + workspace.kind : ''}
            </p>
            <Link href="/app/workspaces">
              Manage workspaces <span aria-hidden>→</span>
            </Link>
          </article>
          <article className="dashboard-card">
            <div className="card-icon" aria-hidden="true">
              <span>◎</span>
            </div>
            <h3>Account profile</h3>
            <strong>{user.email || 'Account email unavailable'}</strong>
            <p className="muted">
              {user.email_confirmed_at
                ? 'Verified email account'
                : 'Verification pending'}
            </p>
            <Link href="/app/profile">
              Edit profile <span aria-hidden>→</span>
            </Link>
          </article>
          <article className="dashboard-card">
            <div className="card-icon" aria-hidden="true">
              <span>♧</span>
            </div>
            <h3>Team & access</h3>
            <p>Manage workspace members, roles, and invitations.</p>
            <Link
              href={
                workspace
                  ? `/app/workspaces/${workspace.id}/team`
                  : '/app/workspaces'
              }
            >
              {workspace ? 'Manage team' : 'Choose a workspace'}{' '}
              <span aria-hidden>→</span>
            </Link>
          </article>
        </div>
      </section>

      {summary && (
        <section
          aria-labelledby="dashboard-summary-heading"
          className="dashboard-section"
        >
          <h2 id="dashboard-summary-heading">Workspace summary</h2>
          <div className="dashboard-grid">
            <article className="dashboard-card">
              <h3>Visible workspaces</h3>
              <strong>{summary.visible_workspace_count}</strong>
              <p>{summary.workspace?.name ?? 'No workspace selected'}</p>
            </article>
            <article className="dashboard-card">
              <h3>Organization</h3>
              <p>{summary.organization?.name ?? 'No organization selected'}</p>
            </article>
            <article className="dashboard-card">
              <h3>Active members</h3>
              <strong>{summary.active_member_count ?? 'Unavailable'}</strong>
              {summary.active_member_count === null && (
                <p>Member counts require an owner or administrator.</p>
              )}
            </article>
            <article className="dashboard-card">
              <h3>Model availability and usage</h3>
              <Link href="/app/models">Browse models</Link>
              <p>
                {process.env.PYTHON_USAGE_READS_ENABLED === 'true'
                  ? 'Usage is reported separately below. Model availability remains unverified.'
                  : 'Verified catalog and usage summaries are not available yet.'}
              </p>
            </article>
          </div>
          {process.env.PYTHON_ORG_ACTIVITY_READS_ENABLED === 'true' &&
            summary.organization &&
            summary.workspace &&
            summary.recent_activity !== null && (
              <OrganizationActivity
                key={summary.workspace.id}
                organizationId={summary.organization.id}
                workspaceId={summary.workspace.id}
                initialFrom={new Date(Date.now() - 7 * 86400000)
                  .toISOString()
                  .slice(0, 10)}
                initialTo={new Date(Date.now() + 86400000)
                  .toISOString()
                  .slice(0, 10)}
              />
            )}
          <article className="dashboard-card">
            <h3>Recent activity</h3>
            {summary.recent_activity === null ? (
              <p>Activity requires an owner or administrator.</p>
            ) : summary.recent_activity.events.length === 0 ? (
              <p>No recent activity.</p>
            ) : (
              <ul>
                {summary.recent_activity.events.map((event) => (
                  <li key={event.id}>
                    <span>{event.event_type.replaceAll('.', ' ')}</span>{' '}
                    <time dateTime={event.created_at}>
                      {new Date(event.created_at).toISOString().slice(0, 10)}
                    </time>
                  </li>
                ))}
              </ul>
            )}
          </article>
        </section>
      )}

      {process.env.PYTHON_USAGE_READS_ENABLED === 'true' && workspace && (
        <section className="dashboard-section" aria-label="Usage reporting">
          {role === 'owner' || role === 'admin' ? (
            <WorkspaceUsage
              key={workspace.id}
              workspaceId={workspace.id}
              organizationId={summary?.organization?.id}
              initialFrom={new Date(Date.now() - 7 * 86400000)
                .toISOString()
                .slice(0, 10)}
              initialTo={new Date(Date.now() + 86400000)
                .toISOString()
                .slice(0, 10)}
            />
          ) : (
            <p>Usage requires an owner or administrator.</p>
          )}
        </section>
      )}

      <section
        aria-labelledby="dashboard-next-heading"
        className="dashboard-next"
      >
        <div>
          <p className="page-eyebrow">In development</p>
          <h2 id="dashboard-next-heading">
            AI capabilities are planned—not active yet
          </h2>
          <p>
            Chat, model selection, agent runtime, workflows, knowledge and
            integrations will be enabled as their roadmap phases ship. These
            links currently open informational placeholders, not working AI
            tools.
          </p>
        </div>
        <Link className="button-secondary" href="/app/agents">
          View planned capabilities
        </Link>
      </section>
    </section>
  );
}
