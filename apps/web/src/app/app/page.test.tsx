import { afterEach, describe, expect, it, vi } from 'vitest';
import fixture from '../../../../../packages/contracts/fixtures/dashboard-summary.json';
import { loadPythonDashboard } from '@/server/workspaces/python-dashboard';
import { render, screen } from '@testing-library/react';
import Dashboard from './page';
import { createSupabaseServerClient } from '@/server/supabase/server';
import { cookies } from 'next/headers';

vi.mock('@/server/supabase/server', () => ({
  createSupabaseServerClient: vi.fn(),
}));
vi.mock('next/headers', () => ({ cookies: vi.fn() }));
vi.mock('@/server/workspaces/python-dashboard', () => ({
  loadPythonDashboard: vi.fn(),
}));

afterEach(() => {
  vi.unstubAllEnvs();
});

describe('dashboard read resilience', () => {
  it('shows a partial-data alert when profile or workspace reads fail', async () => {
    vi.stubEnv('PYTHON_DASHBOARD_READS_ENABLED', 'false');
    const profileQuery = {
      select: vi.fn(),
      eq: vi.fn(),
      maybeSingle: vi.fn().mockRejectedValue(new Error('profile query failed')),
    };
    profileQuery.select.mockReturnValue(profileQuery);
    profileQuery.eq.mockReturnValue(profileQuery);
    const membershipQuery = {
      select: vi.fn(),
      eq: vi.fn(),
      data: [{ workspace_id: 'ws-1', role: 'member' }],
      error: null,
    };
    membershipQuery.select.mockReturnValue(membershipQuery);
    membershipQuery.eq
      .mockImplementationOnce(() => membershipQuery)
      .mockImplementationOnce(() =>
        Promise.resolve({
          data: membershipQuery.data,
          error: membershipQuery.error,
        }),
      );
    const workspaceQuery = {
      select: vi.fn(),
      in: vi.fn().mockResolvedValue({
        data: null,
        error: new Error('workspace query failed'),
      }),
    };
    workspaceQuery.select.mockReturnValue(workspaceQuery);
    const supabase = {
      auth: {
        getUser: vi.fn().mockResolvedValue({
          data: {
            user: {
              id: 'user-1',
              email: 'person@example.com',
              email_confirmed_at: '2026-01-01',
            },
          },
        }),
      },
      from: vi.fn((table: string) =>
        table === 'profiles'
          ? profileQuery
          : table === 'workspace_members'
            ? membershipQuery
            : workspaceQuery,
      ),
    };
    vi.mocked(createSupabaseServerClient).mockResolvedValue(supabase as never);
    vi.mocked(cookies).mockResolvedValue({
      get: vi.fn(() => ({ value: 'ws-1' })),
    } as never);

    render(await Dashboard());
    expect(screen.getByRole('alert')).toHaveTextContent(
      'Some dashboard details could not be loaded.',
    );
    expect(
      screen.getByRole('link', { name: 'Refresh dashboard' }),
    ).toHaveAttribute('href', '/app');
    expect(
      screen.getByRole('heading', { name: 'Welcome back, person' }),
    ).toBeTruthy();
  });
});

describe('enabled Python dashboard rendering', () => {
  function setup() {
    vi.stubEnv('PYTHON_DASHBOARD_READS_ENABLED', 'true');
    const profile = {
      select: vi.fn().mockReturnThis(),
      eq: vi.fn().mockReturnThis(),
      maybeSingle: vi
        .fn()
        .mockResolvedValue({ data: { display_name: 'Tester' }, error: null }),
    };
    const from = vi.fn().mockReturnValue(profile);
    const client = {
      auth: {
        getUser: vi.fn().mockResolvedValue({
          data: { user: { id: fixture.user_id, email: 'tester@example.test' } },
        }),
      },
      from,
    };
    vi.mocked(createSupabaseServerClient).mockResolvedValue(client as never);
    vi.mocked(cookies).mockResolvedValue({
      get: vi.fn(() => ({ value: fixture.workspace_id })),
    } as never);
    return from;
  }

  it('renders real counts and known empty activity', async () => {
    const from = setup();
    vi.mocked(loadPythonDashboard).mockResolvedValue(fixture.owner as never);
    render(await Dashboard());
    expect(
      screen.getByRole('heading', { name: 'Workspace summary' }),
    ).toBeVisible();
    expect(screen.getByText('Test organization')).toBeVisible();
    expect(screen.getByText('No recent activity.')).toBeVisible();
    expect(from.mock.calls).toEqual([['profiles']]);
  });

  it('shows organization activity for an owner only when enabled', async () => {
    setup();
    vi.stubEnv('PYTHON_ORG_ACTIVITY_READS_ENABLED', 'true');
    vi.mocked(loadPythonDashboard).mockResolvedValue(fixture.owner as never);
    render(await Dashboard());
    expect(
      screen.getByRole('heading', { name: 'Organization activity' }),
    ).toBeVisible();
  });

  it('hides organization activity when rolled back', async () => {
    setup();
    vi.stubEnv('PYTHON_ORG_ACTIVITY_READS_ENABLED', 'false');
    vi.mocked(loadPythonDashboard).mockResolvedValue(fixture.owner as never);
    render(await Dashboard());
    expect(
      screen.queryByRole('heading', { name: 'Organization activity' }),
    ).toBeNull();
  });

  it('shows restricted statistics rather than zero', async () => {
    setup();
    vi.stubEnv('PYTHON_ORG_ACTIVITY_READS_ENABLED', 'true');
    vi.mocked(loadPythonDashboard).mockResolvedValue(fixture.member as never);
    render(await Dashboard());
    expect(
      screen.getByText('Member counts require an owner or administrator.'),
    ).toBeVisible();
    expect(
      screen.getByText('Activity requires an owner or administrator.'),
    ).toBeVisible();
    expect(
      screen.queryByRole('heading', { name: 'Organization activity' }),
    ).toBeNull();
  });

  it('shows the opt-in usage card for an owner', async () => {
    setup();
    vi.stubEnv('PYTHON_USAGE_READS_ENABLED', 'true');
    vi.mocked(loadPythonDashboard).mockResolvedValue(fixture.owner as never);
    render(await Dashboard());
    expect(
      screen.getByRole('heading', { name: 'Workspace usage' }),
    ).toBeVisible();
  });

  it('restricts usage for a member and hides it when rolled back', async () => {
    setup();
    vi.stubEnv('PYTHON_USAGE_READS_ENABLED', 'true');
    vi.mocked(loadPythonDashboard).mockResolvedValue(fixture.member as never);
    const { unmount } = render(await Dashboard());
    expect(
      screen.getByText('Usage requires an owner or administrator.'),
    ).toBeVisible();
    expect(
      screen.queryByRole('heading', { name: 'Workspace usage' }),
    ).toBeNull();
    unmount();
    vi.stubEnv('PYTHON_USAGE_READS_ENABLED', 'false');
    vi.mocked(loadPythonDashboard).mockResolvedValue(fixture.owner as never);
    render(await Dashboard());
    expect(
      screen.queryByRole('heading', { name: 'Workspace usage' }),
    ).toBeNull();
  });

  it('does not load legacy membership data after an enabled bridge failure', async () => {
    const from = setup();
    vi.mocked(loadPythonDashboard).mockRejectedValue(
      new Error('Dashboard unavailable'),
    );
    render(await Dashboard());
    expect(screen.getByRole('alert')).toHaveTextContent(
      'Some dashboard details could not be loaded.',
    );
    expect(
      screen.queryByRole('heading', { name: 'Workspace summary' }),
    ).toBeNull();
    expect(from.mock.calls).toEqual([['profiles']]);
  });
});
