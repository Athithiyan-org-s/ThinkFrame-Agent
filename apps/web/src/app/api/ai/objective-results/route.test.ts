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

const scope = { workspace_id: workspace, objective_id: id, version: 3 };
const row = { ...scope, actor_id: 'owner', version: 1, content_digest: 'a'.repeat(64), plan_id: 'plan',
  status: 'draft', title: 'Synthesis', id: 'item', steps_total: 3, steps_succeeded: 2, internal: 'private' };
const publish = { operation: 'publish', artifact_id: row.id, artifact_version: row.version, content_digest: row.content_digest };

function send(command: object = { operation: 'read' }) {
  return POST(new Request(origin + '/api/ai/objective-results', {
    method: 'POST', headers: { Origin: origin, 'Content-Type': 'application/json' },
    body: JSON.stringify({ ...scope, ...command }),
  }));
}

it('preserves the reviewed revision, plan and step evidence without internal fields', async () => {
  fetcher.mockResolvedValueOnce(Response.json([row]));
  const response = await send();
  const [item] = await response.json();
  expect(item).toMatchObject({ plan_id: 'plan', steps_succeeded: 2, steps_total: 3, version: 1 });
  expect(item.internal).toBeUndefined();
  expect(JSON.parse(fetcher.mock.calls[0][1].body)).toEqual({ ...scope, operation: 'read', limit: 50 });
});

it('rejects results belonging to a different user', async () => {
  fetcher.mockResolvedValueOnce(Response.json([{ ...row, actor_id: 'another' }]));
  expect((await send()).status).toBe(502);
});

it('sends only the reviewed publication once and rejects a different receipt identity', async () => {
  fetcher.mockResolvedValueOnce(Response.json({ outcome: 'ALREADY_PUBLISHED', artifact_id: 'other', receipt_digest: 'd'.repeat(64) }));
  expect((await send({ ...publish, extra: 'ignored' })).status).toBe(409);
  expect(fetcher).toHaveBeenCalledTimes(1);
  expect(JSON.parse(fetcher.mock.calls[0][1].body)).toEqual({ ...scope, ...publish });
});

it('requires reviewed content and version before contacting Core', async () => {
  expect((await send({ ...publish, content_digest: undefined })).status).toBe(400);
  expect((await send({ ...publish, version: true })).status).toBe(400);
  expect(fetcher).not.toHaveBeenCalled();
});
