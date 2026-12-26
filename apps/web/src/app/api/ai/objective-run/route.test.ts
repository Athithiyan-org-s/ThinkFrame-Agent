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

const query = { workspace_id: workspace, objective_id: id, id, objective_version: 4, operation: 'submit' };
const receipt = { ...query, status: 'pending', actor_id: 'owner', summary: 'Autonomous run · revision 4 · pending' };

function send(values: object = {}) {
  return POST(new Request(origin + '/api/ai/objective-run', {
    method: 'POST', headers: { Origin: origin, 'Content-Type': 'application/json' },
    body: JSON.stringify({ ...query, ...values }),
  }));
}

it('pins only the reviewed revision, ignoring supplied permissions or config', async () => {
  fetcher.mockResolvedValueOnce(Response.json({ ...receipt, config: { private: 'data' } }));
  const response = await send({ actor_id: 'other', config: { authorized: true } });
  expect(await response.json()).toEqual({ status: 'pending', summary: receipt.summary });
  expect(JSON.parse(fetcher.mock.calls[0][1].body)).toEqual(query);
  expect(response.headers.get('cache-control')).toBe('no-store');
});

it('rejects stale acknowledgements without replaying the mutation', async () => {
  fetcher.mockResolvedValueOnce(Response.json({ ...receipt, objective_version: 3 }));
  expect((await send()).status).toBe(409);
  expect(fetcher).toHaveBeenCalledTimes(1);
});

it('requires the saved objective key and a bounded integer on submit', async () => {
  for (const objective_version of [undefined, false, 0, 1.5, 17])
    expect((await send({ objective_version })).status).toBe(400);
  expect((await send({ operation: 'cancel', id: workspace })).status).toBe(400);
  expect(fetcher).not.toHaveBeenCalled();
});

it('retains the actual submitted revision when looking up an older job', async () => {
  fetcher.mockResolvedValueOnce(Response.json(receipt));
  const result = await send({ operation: 'read', objective_version: 5 });
  expect((await result.json()).summary).toBe(receipt.summary);
  expect(JSON.parse(fetcher.mock.calls[0][1].body)).not.toHaveProperty('objective_version');
});
