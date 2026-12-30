// @vitest-environment node
import fixture from '../../../../../packages/contracts/fixtures/activity-reads.json';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';

const { auth, from } = vi.hoisted(() => ({
  auth: { getUser: vi.fn(), getSession: vi.fn() },
  from: vi.fn(),
}));

vi.mock('@/server/supabase/server', () => ({
  createSupabaseServerClient: () => ({ auth, from }),
}));

import { GET } from '@/app/api/workspaces/[workspaceId]/activity/route';

const workspaceId = fixture.workspace_id;
const origin = 'https://core.example';
const context = { params: Promise.resolve({ workspaceId }) };
const request = (query = '') =>
  new Request(
    'https://app.example.test/api/workspaces/' +
      workspaceId +
      '/activity' +
      query,
  );
const page = {
  events: fixture.events.slice(0, 2),
  next_cursor: {
    id: fixture.events[1].id,
    created_at: fixture.events[1].created_at,
  },
};

beforeEach(() => {
  vi.resetAllMocks();
  vi.stubEnv('PYTHON_ACTIVITY_READS_ENABLED', 'true');
  vi.stubEnv('PYTHON_CORE_URL', origin);
  auth.getUser.mockResolvedValue({ data: { user: { id: fixture.user_id } } });
  auth.getSession.mockResolvedValue({
    data: {
      session: {
        user: { id: fixture.user_id },
        access_token: 'synthetic-user-token',
      },
    },
  });
});

afterEach(() => {
  vi.unstubAllEnvs();
  vi.unstubAllGlobals();
});

describe('activity bridge', () => {
  it('forwards bounded caller-scoped pages without using an admin client', async () => {
    const transport = vi.fn().mockResolvedValueOnce(Response.json(page));
    vi.stubGlobal('fetch', transport);
    const response = await GET(request('?limit=2'), context);
    expect(response.status).toBe(200);
    expect(await response.json()).toEqual(page);
    expect(response.headers.get('Cache-Control')).toBe('no-store');
    expect(transport).toHaveBeenCalledWith(
      new URL('/v1/workspaces/' + workspaceId + '/activity?limit=2', origin),
      expect.objectContaining({
        headers: { Authorization: 'Bearer synthetic-user-token' },
        redirect: 'error',
        cache: 'no-store',
      }),
    );
    expect(from).not.toHaveBeenCalled();
  });

  it('fails closed on disabled, missing or mismatched sessions', async () => {
    const transport = vi.fn();
    vi.stubGlobal('fetch', transport);
    vi.stubEnv('PYTHON_ACTIVITY_READS_ENABLED', 'false');
    expect((await GET(request(), context)).status).toBe(404);
    vi.stubEnv('PYTHON_ACTIVITY_READS_ENABLED', 'true');
    auth.getUser.mockResolvedValueOnce({ data: { user: null } });
    expect((await GET(request(), context)).status).toBe(401);
    auth.getSession.mockResolvedValueOnce({
      data: {
        session: {
          user: { id: fixture.foreign_id },
          access_token: 'synthetic-user-token',
        },
      },
    });
    expect((await GET(request(), context)).status).toBe(401);
    expect(transport).not.toHaveBeenCalled();
  });

  it.each([
    '?limit=0',
    '?limit=101',
    '?limit=1&limit=2',
    '?before_id=invalid',
    '?user_id=foreign',
  ])('rejects invalid pagination %s', async (query) => {
    const transport = vi.fn();
    vi.stubGlobal('fetch', transport);
    expect((await GET(request(query), context)).status).toBe(400);
    expect(transport).not.toHaveBeenCalled();
  });

  it.each([
    {
      ...page,
      events: [{ ...fixture.events[0], workspace_id: fixture.foreign_id }],
    },
    { ...page, events: [fixture.events[0], fixture.events[0]] },
    {
      ...page,
      events: [
        { ...fixture.events[0], metadata: { email: 'private@example.test' } },
      ],
    },
    {
      ...page,
      next_cursor: { ...page.next_cursor, id: fixture.events[0].id },
    },
  ])('rejects inconsistent or private upstream data', async (badPage) => {
    vi.stubGlobal(
      'fetch',
      vi.fn().mockResolvedValueOnce(Response.json(badPage)),
    );
    const response = await GET(request('?limit=2'), context);
    expect(response.status).toBe(502);
    expect(await response.json()).toEqual({ error: 'Activity unavailable' });
  });

  it('preserves forbidden and empty states, with no fallback on failure', async () => {
    const transport = vi
      .fn()
      .mockResolvedValueOnce(
        Response.json({ detail: 'Forbidden' }, { status: 403 }),
      )
      .mockResolvedValueOnce(Response.json({ events: [], next_cursor: null }))
      .mockRejectedValueOnce(new Error('synthetic failure'));
    vi.stubGlobal('fetch', transport);
    expect((await GET(request(), context)).status).toBe(403);
    expect(await (await GET(request(), context)).json()).toEqual({
      events: [],
      next_cursor: null,
    });
    expect((await GET(request(), context)).status).toBe(503);
    expect(from).not.toHaveBeenCalled();
  });
});
