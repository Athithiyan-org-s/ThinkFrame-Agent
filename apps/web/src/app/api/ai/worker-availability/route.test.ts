// @vitest-environment node
import { afterEach, beforeEach, expect, it, vi } from 'vitest';
import { POST } from './route';

vi.mock('@/server/supabase/server', () => ({
  createSupabaseServerClient: async () => ({
    auth: {
      getUser: async () => ({ data: { user: { id: 'owner', email_confirmed_at: 'verified' } } }),
      getSession: async () => ({ data: { session: { user: { id: 'owner' }, access_token: 'fixture' } } }),
    },
  }),
}));

const workspace = '22222222-2222-4222-8222-222222222222';
const origin = 'https://app.example.test';
const fetcher = vi.fn();
const counts = { ready_workers: 1, busy_workers: 2, observed_at: '2026-12-26T10:00:00Z' };

beforeEach(() => {
  vi.stubEnv('NEXT_PUBLIC_APP_URL', origin);
  vi.stubEnv('PYTHON_CORE_URL', 'http://127.0.0.1:8000');
  vi.stubGlobal('fetch', fetcher);
});

afterEach(() => {
  vi.unstubAllEnvs();
  vi.unstubAllGlobals();
  fetcher.mockReset();
});

function read(snapshot: unknown) {
  fetcher.mockResolvedValueOnce(Response.json(snapshot));
  return POST(new Request(origin + '/api/ai/worker-availability', {
    method: 'POST', headers: { Origin: origin, 'Content-Type': 'application/json' },
    body: JSON.stringify({ workspace_id: workspace }),
  }));
}

it('exposes only host counts for this actor and workspace', async () => {
  const response = await read({ ...counts, workspace_id: workspace, actor_id: 'owner', internal: 'private' });
  expect(response.headers.get('cache-control')).toBe('no-store');
  expect(await response.json()).toEqual(counts);
  const [target, init] = fetcher.mock.calls[0]!;
  expect(target.pathname).toBe('/v1/aai/availability');
  expect(JSON.parse(init.body)).toEqual({ workspace_id: workspace });
});

it.each([{ actor_id: 'someone' }, { workspace_id: 'different' }, { busy_workers: -1 }, { ready_workers: true }])(
  'rejects invalid status %j', async change => {
    const response = await read({ ...counts, workspace_id: workspace, actor_id: 'owner', ...change });
    expect(response.status).toBe(502);
  },
);
