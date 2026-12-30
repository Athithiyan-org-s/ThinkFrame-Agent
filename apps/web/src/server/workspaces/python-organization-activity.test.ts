// @vitest-environment node
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import fixture from '../../../../../packages/contracts/fixtures/organization-activity.json';

const { auth, from } = vi.hoisted(() => ({
  auth: { getUser: vi.fn(), getSession: vi.fn() },
  from: vi.fn(),
}));
vi.mock('@/server/supabase/server', () => ({
  createSupabaseServerClient: () => ({ auth, from }),
}));

import { GET } from '@/app/api/organizations/[organizationId]/activity/route';

const organizationId = fixture.organization_id;
const workspaceId = fixture.admin_workspaces[1];
const context = { params: Promise.resolve({ organizationId }) };
const origin = 'https://core.example.test';
const first = fixture.events[0];
const last = fixture.events[2];
const query = new URLSearchParams({
  workspace_id: workspaceId,
  from_created_at: fixture.from_created_at,
  to_created_at: fixture.to_created_at,
  category: 'workspace',
  limit: '1',
});
const cursor = { id: first.id, created_at: first.created_at };
const request = (params = query.toString()) =>
  new Request(
    'https://app.example.test/api/organizations/' +
      organizationId +
      '/activity?' +
      params,
  );
const page = { events: [first], next_cursor: cursor };

beforeEach(() => {
  vi.resetAllMocks();
  vi.stubEnv('PYTHON_ORG_ACTIVITY_READS_ENABLED', 'true');
  vi.stubEnv('PYTHON_CORE_URL', origin);
  auth.getUser.mockResolvedValue({
    data: { user: { id: fixture.user_id, email_confirmed_at: '2026-12-06' } },
    error: null,
  });
  auth.getSession.mockResolvedValue({
    data: {
      session: {
        user: { id: fixture.user_id },
        access_token: 'synthetic-organization-token',
      },
    },
    error: null,
  });
});

afterEach(() => {
  vi.unstubAllEnvs();
  vi.unstubAllGlobals();
});

describe('organization activity bridge', () => {
  it('forwards the exact caller token and selected workspace without privileged queries', async () => {
    const fetcher = vi.fn().mockResolvedValue(Response.json(page));
    vi.stubGlobal('fetch', fetcher);
    const response = await GET(request(), context);
    expect(response.status).toBe(200);
    expect(await response.json()).toEqual(page);
    expect(response.headers.get('Cache-Control')).toBe('no-store');
    const [url, options] = fetcher.mock.calls[0];
    expect(url.origin).toBe(origin);
    expect(url.pathname).toBe(
      '/v1/organizations/' + organizationId + '/activity',
    );
    expect(Object.fromEntries(url.searchParams)).toEqual(
      Object.fromEntries(query),
    );
    expect(options).toMatchObject({
      headers: { Authorization: 'Bearer synthetic-organization-token' },
      redirect: 'error',
      cache: 'no-store',
    });
    expect(from).not.toHaveBeenCalled();
  });

  it('preserves empty and cursor pages', async () => {
    vi.stubGlobal(
      'fetch',
      vi
        .fn()
        .mockResolvedValueOnce(
          Response.json({ events: [last], next_cursor: null }),
        )
        .mockResolvedValueOnce(
          Response.json({ events: [], next_cursor: null }),
        ),
    );
    const next = new URLSearchParams(query);
    next.set('before_id', cursor.id);
    next.set('before_created_at', cursor.created_at);
    const response = await GET(request(next.toString()), context);
    expect(response.status).toBe(200);
    expect(await response.json()).toEqual({
      events: [last],
      next_cursor: null,
    });
    expect(await (await GET(request(), context)).json()).toEqual({
      events: [],
      next_cursor: null,
    });
  });

  it('rolls back to not found, and rejects absent or mismatched sessions', async () => {
    const fetcher = vi.fn();
    vi.stubGlobal('fetch', fetcher);
    vi.stubEnv('PYTHON_ORG_ACTIVITY_READS_ENABLED', 'false');
    expect((await GET(request(), context)).status).toBe(404);
    expect(auth.getUser).not.toHaveBeenCalled();
    vi.stubEnv('PYTHON_ORG_ACTIVITY_READS_ENABLED', 'true');
    auth.getUser.mockResolvedValueOnce({ data: { user: null }, error: null });
    expect((await GET(request(), context)).status).toBe(401);
    auth.getSession.mockResolvedValueOnce({
      data: {
        session: {
          user: { id: fixture.foreign_workspace },
          access_token: 'synthetic-other',
        },
      },
      error: null,
    });
    expect((await GET(request(), context)).status).toBe(401);
    expect(fetcher).not.toHaveBeenCalled();
  });

  it.each([
    ['limit', '101'],
    ['category', 'workspace,*'],
    ['workspace_id', 'invalid'],
    ['to_created_at', '2027-02-01T00:00:00Z'],
    ['before_id', cursor.id],
    ['user_id', fixture.user_id],
  ])('rejects invalid %s before network access', async (name, value) => {
    const fetcher = vi.fn();
    vi.stubGlobal('fetch', fetcher);
    const invalid = new URLSearchParams(query);
    invalid.set(name, value);
    expect((await GET(request(invalid.toString()), context)).status).toBe(400);
    expect(fetcher).not.toHaveBeenCalled();
  });

  it('rejects duplicate parameters and a cursor outside the date range', async () => {
    const fetcher = vi.fn();
    vi.stubGlobal('fetch', fetcher);
    expect((await GET(request(query + '&limit=2'), context)).status).toBe(400);
    const invalid = new URLSearchParams(query);
    invalid.set('before_id', cursor.id);
    invalid.set('before_created_at', fixture.to_created_at);
    expect((await GET(request(invalid.toString()), context)).status).toBe(400);
    expect(fetcher).not.toHaveBeenCalled();
  });

  it.each([
    {
      ...page,
      events: [{ ...first, workspace_id: fixture.foreign_workspace }],
    },
    { ...page, events: [{ ...first, metadata: { private: 'synthetic' } }] },
    { ...page, events: [{ ...first, created_at: fixture.to_created_at }] },
    {
      ...page,
      events: [{ ...first, event_type: 'organization.settings.updated' }],
    },
    { ...page, next_cursor: { ...cursor, id: last.id } },
    { ...page, events: [first, first] },
  ])('rejects inconsistent or private response data', async (body) => {
    vi.stubGlobal('fetch', vi.fn().mockResolvedValue(Response.json(body)));
    expect((await GET(request(), context)).status).toBe(502);
  });

  it('rejects replay at the cursor and preserves precise timestamp order', async () => {
    const next = new URLSearchParams(query);
    next.set('before_id', cursor.id);
    next.set('before_created_at', '2026-12-06T10:00:00.000002Z');
    vi.stubGlobal(
      'fetch',
      vi
        .fn()
        .mockResolvedValueOnce(
          Response.json({
            events: [{ ...first, created_at: '2026-12-06T10:00:00.000002Z' }],
            next_cursor: null,
          }),
        )
        .mockResolvedValueOnce(
          Response.json({
            events: [{ ...first, created_at: '2026-12-06T10:00:00.000001Z' }],
            next_cursor: null,
          }),
        ),
    );
    expect((await GET(request(next.toString()), context)).status).toBe(502);
    expect((await GET(request(next.toString()), context)).status).toBe(200);
  });

  it('preserves denied and unavailable outcomes without fallback', async () => {
    const fetcher = vi
      .fn()
      .mockResolvedValueOnce(
        Response.json({ detail: 'Forbidden' }, { status: 403 }),
      )
      .mockRejectedValueOnce(new Error('synthetic offline'));
    vi.stubGlobal('fetch', fetcher);
    expect((await GET(request(), context)).status).toBe(403);
    expect((await GET(request(), context)).status).toBe(503);
    expect(fetcher).toHaveBeenCalledTimes(2);
    expect(from).not.toHaveBeenCalled();
  });
});
