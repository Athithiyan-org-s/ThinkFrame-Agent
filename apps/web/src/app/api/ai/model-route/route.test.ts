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

const id = '11111111-1111-4111-8111-111111111111';
const workspace = '22222222-2222-4222-8222-222222222222';
const origin = 'https://app.example.test';
const fetcher = vi.fn();
const attempt = { attempt: 1, published: null, expired: true };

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

function read(history: unknown) {
  fetcher.mockResolvedValueOnce(Response.json(history));
  return POST(new Request(origin + '/api/ai/model-route', {
    method: 'POST', headers: { Origin: origin, 'Content-Type': 'application/json' },
    body: JSON.stringify({ operation: 'history', workspace_id: workspace, objective_id: id, id }),
  }));
}

it('returns only the current run handoff status', async () => {
  const response = await read({ run_id: id, context_bound: false, attempts: [attempt] });
  expect(response.status).toBe(200);
  expect(await response.json()).toEqual({ bound: false, attempts: [{ ...attempt, published: false }] });
  expect(fetcher).toHaveBeenCalledTimes(1);
  const [target, init] = fetcher.mock.calls[0]!;
  expect(target.pathname).toBe('/v1/autonomous/model-history');
  expect(JSON.parse(init.body)).toEqual({ workspace_id: workspace, id });
});

it.each([
  { run_id: workspace, attempts: [] },
  { run_id: id, attempts: [attempt, attempt] },
  { run_id: id, attempts: [{ ...attempt, attempt: true }] },
  { run_id: id, attempts: [{ ...attempt, published: 'invalid' }] },
])('rejects mismatched or malformed switch evidence', async (data) => {
  const result = await read({ context_bound: true, ...data });
  expect(result.status).toBeGreaterThanOrEqual(500);
  expect(fetcher).toHaveBeenCalledTimes(1);
});
