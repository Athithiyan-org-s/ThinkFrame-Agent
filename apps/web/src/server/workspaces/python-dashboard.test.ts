// @vitest-environment node
import { afterEach, describe, expect, it, vi } from 'vitest';
import fixture from '../../../../../packages/contracts/fixtures/dashboard-summary.json';
import { loadPythonDashboard, readPythonDashboard } from './python-dashboard';

const origin = 'https://core.example.test';
const token = 'synthetic-dashboard';

afterEach(() => {
  vi.unstubAllGlobals();
  vi.unstubAllEnvs();
});

describe('Python dashboard bridge', () => {
  it.each([fixture.owner, fixture.member])(
    'preserves the shared selected workspace contract',
    async (summary) => {
      const transport = vi.fn().mockResolvedValue(Response.json(summary));
      vi.stubGlobal('fetch', transport);
      expect(
        await readPythonDashboard(origin, token, fixture.workspace_id),
      ).toEqual(summary);
      expect(transport).toHaveBeenCalledWith(
        new URL(
          '/v1/dashboard/summary?workspace_id=' + fixture.workspace_id,
          origin,
        ),
        expect.objectContaining({
          headers: { Authorization: 'Bearer ' + token },
          redirect: 'error',
          cache: 'no-store',
        }),
      );
    },
  );

  it('preserves known empty selection without inventing a workspace', async () => {
    const transport = vi.fn().mockResolvedValue(Response.json(fixture.empty));
    vi.stubGlobal('fetch', transport);
    expect(await readPythonDashboard(origin, token, null)).toEqual(
      fixture.empty,
    );
    expect(transport).toHaveBeenCalledWith(
      new URL('/v1/dashboard/summary', origin),
      expect.anything(),
    );
  });

  it.each([
    {
      ...fixture.owner,
      workspace: { ...fixture.owner.workspace, id: fixture.foreign_id },
    },
    { ...fixture.owner, active_member_count: null },
    { ...fixture.owner, organization: null },
    { ...fixture.member, active_member_count: 0 },
    { ...fixture.member, recent_activity: { events: [], next_cursor: null } },
    {
      ...fixture.owner,
      recent_activity: {
        events: [
          {
            id: fixture.foreign_id,
            workspace_id: fixture.foreign_id,
            actor_user_id: null,
            event_type: 'workspace.settings.updated',
            created_at: '2026-12-06T00:00:00Z',
          },
        ],
        next_cursor: null,
      },
    },
  ])(
    'rejects inconsistent or unauthorized upstream summaries',
    async (body) => {
      vi.stubGlobal('fetch', vi.fn().mockResolvedValue(Response.json(body)));
      await expect(
        readPythonDashboard(origin, token, fixture.workspace_id),
      ).rejects.toThrow('Dashboard unavailable');
    },
  );

  it('rejects upstream errors without retry or fallback', async () => {
    const transport = vi
      .fn()
      .mockResolvedValue(
        Response.json({ detail: 'Unavailable' }, { status: 503 }),
      );
    vi.stubGlobal('fetch', transport);
    await expect(
      readPythonDashboard(origin, token, fixture.workspace_id),
    ).rejects.toThrow('Dashboard unavailable');
    expect(transport).toHaveBeenCalledTimes(1);
  });

  it('rejects mismatched sessions before selection or network access', async () => {
    vi.stubEnv('PYTHON_CORE_URL', origin);
    const from = vi.fn();
    const transport = vi.fn();
    vi.stubGlobal('fetch', transport);
    const client = {
      auth: {
        getSession: vi.fn().mockResolvedValue({
          data: {
            session: { user: { id: fixture.foreign_id }, access_token: token },
          },
        }),
      },
      from,
    };
    await expect(
      loadPythonDashboard(
        client as never,
        fixture.user_id,
        fixture.workspace_id,
      ),
    ).rejects.toThrow('Dashboard unavailable');
    expect(from).not.toHaveBeenCalled();
    expect(transport).not.toHaveBeenCalled();
  });

  it('uses a caller-bound cookie selection and forwards only that identity', async () => {
    vi.stubEnv('PYTHON_CORE_URL', origin);
    const transport = vi.fn().mockResolvedValue(Response.json(fixture.owner));
    vi.stubGlobal('fetch', transport);
    const query = {
      select: vi.fn().mockReturnThis(),
      eq: vi.fn().mockReturnThis(),
      maybeSingle: vi.fn().mockResolvedValue({
        data: { workspace_id: fixture.workspace_id },
        error: null,
      }),
    };
    const client = {
      auth: {
        getSession: vi.fn().mockResolvedValue({
          data: {
            session: { user: { id: fixture.user_id }, access_token: token },
          },
          error: null,
        }),
      },
      from: vi.fn().mockReturnValue(query),
    };
    expect(
      await loadPythonDashboard(
        client as never,
        fixture.user_id,
        fixture.workspace_id,
      ),
    ).toEqual(fixture.owner);
    expect(query.eq).toHaveBeenCalledWith('user_id', fixture.user_id);
    expect(query.eq).toHaveBeenCalledWith('workspace_id', fixture.workspace_id);
    expect(query.eq).toHaveBeenCalledWith('status', 'active');
    expect(transport).toHaveBeenCalledTimes(1);
  });
});
