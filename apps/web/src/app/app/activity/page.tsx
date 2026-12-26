import Link from 'next/link';
import { cookies } from 'next/headers';
import { redirect } from 'next/navigation';
import { z } from 'zod';
import { createSupabaseServerClient } from '@/server/supabase/server';
import { pythonModuleMembership } from '@/server/workspaces/python-active-workspace';
import {
  activityPageSchema,
  readPythonWorkspaceActivity,
} from '@/server/workspaces/python-activity';

type Params = Record<string, string | string[] | undefined>;

export default async function ActivityPage({
  searchParams,
}: {
  searchParams: Promise<Params>;
}) {
  const params = await searchParams;
  const frame = (content: React.ReactNode) => (
    <section aria-label="Workspace activity">
      <h2>Workspace activity</h2>
      <p>Review the current workspace&apos;s authorized audit events.</p>
      {content}
    </section>
  );
  if (process.env.PYTHON_ACTIVITY_READS_ENABLED !== 'true')
    return frame(
      <p role="status">Activity is not enabled in this environment.</p>,
    );
  const keys = Object.keys(params);
  if (
    keys.some(
      (key) =>
        !['workspace_id', 'before_created_at', 'before_id', 'category'].includes(key) ||
        typeof params[key] !== 'string',
    )
  )
    return frame(
      <p role="alert">
        Invalid activity pagination.{' '}
        <Link href="/app/activity">Start again</Link>
      </p>,
    );
  const category = (params.category as string | undefined) || '';
  if (category && !/^[a-z][a-z0-9]{0,31}$/.test(category))
    return frame(<p role="alert">Invalid activity category. <Link href="/app/activity">Start again</Link></p>);
  const requested = params.workspace_id as string | undefined;
  if (
    requested !== undefined &&
    !z.string().uuid().safeParse(requested).success
  )
    return frame(<p role="alert">Invalid workspace selection.</p>);

  const supabase = await createSupabaseServerClient();
  const {
    data: { user },
    error: userError,
  } = await supabase.auth.getUser();
  if (userError || !user?.email_confirmed_at) redirect('/login');
  const store = await cookies();
  const selected = await pythonModuleMembership(
    supabase,
    user.id,
    requested ?? store.get('active-workspace')?.value,
  );
  if (!selected || selected.error)
    return frame(
      <p role="alert">Python workspace selection is unavailable.</p>,
    );
  if (!selected.member)
    return frame(
      <p>
        No accessible workspace.{' '}
        <Link href="/app/workspaces">Manage workspaces</Link>
      </p>,
    );
  const workspace = selected.member.workspace_id;
  // Cursor links stay bound to their workspace even if another tab changes
  // the active cookie. Never use another workspace's cursor on fallback.
  if (requested && workspace !== requested.toLowerCase())
    return frame(
      <p role="alert">
        This workspace is no longer available.{' '}
        <Link href="/app/activity">Return to activity</Link>
      </p>,
    );
  const {
    data: { session },
    error: sessionError,
  } = await supabase.auth.getSession();
  if (sessionError || !session || session.user.id !== user.id)
    redirect('/login');
  const query = new URLSearchParams({ limit: '25' });
  if (category) query.set('category', category);
  for (const key of ['before_created_at', 'before_id']) {
    const value = params[key];
    if (typeof value === 'string') query.set(key, value);
  }
  const response = await readPythonWorkspaceActivity(
    process.env.PYTHON_CORE_URL ?? '',
    session.access_token,
    workspace,
    query,
  );
  if (response.status === 403)
    return frame(
      <p role="alert">
        Workspace activity requires an owner or administrator.
      </p>,
    );
  if (response.status === 401) redirect('/login');
  if (!response.ok)
    return frame(
      <p role="alert">
        Activity could not be loaded.{' '}
        <Link href="/app/activity">Refresh activity</Link>
      </p>,
    );
  const parsed = activityPageSchema.safeParse(await response.json());
  if (!parsed.success)
    return frame(<p role="alert">Activity could not be loaded.</p>);
  const { events, next_cursor } = parsed.data;
  return frame(
    <>
      <form action="/app/activity" method="get">
        <input type="hidden" name="workspace_id" value={workspace} />
        <label htmlFor="activity-category">Event category prefix (optional)</label>
        <input id="activity-category" name="category" defaultValue={category} maxLength={32} pattern="[a-z][a-z0-9]{0,31}" placeholder="workspace or graph" />
        <button type="submit">Filter activity</button>
      </form>
      {events.length === 0 ? (
        <p>No activity on this page.</p>
      ) : (
        <ol>
          {events.map((event) => (
            <li key={event.id}>
              {event.event_type.replaceAll('.', ' ')}{' '}
              <time dateTime={event.created_at}>
                {new Date(event.created_at)
                  .toISOString()
                  .slice(0, 16)
                  .replace('T', ' ')}{' '}
                UTC
              </time>
            </li>
          ))}
        </ol>
      )}
      <p>
        <Link href={{ pathname: '/app/activity', query: { workspace_id: workspace, ...(category ? { category } : {}) } }}>Latest activity</Link>
      </p>
      {next_cursor && (
        <Link
          className="button-secondary"
          href={{
            pathname: '/app/activity',
            query: {
              workspace_id: workspace,
              ...(category ? { category } : {}),
              before_created_at: next_cursor.created_at,
              before_id: next_cursor.id,
            },
          }}
        >
          Older events
        </Link>
      )}
    </>,
  );
}
