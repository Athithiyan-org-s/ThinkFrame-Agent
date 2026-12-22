// @vitest-environment node
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { DELETE, GET, PUT } from './route';

const { getUser, getSession, createClient } = vi.hoisted(() => ({
  getUser: vi.fn(),
  getSession: vi.fn(),
  createClient: vi.fn(),
}));
vi.mock('@/server/supabase/server', () => ({
  createSupabaseServerClient: createClient,
}));

const workspace = 'a1111111-1111-4111-8111-111111111111';
const user = 'b2222222-2222-4222-8222-222222222222';
const key = 'synthetic-user-gemini-key';
const url =
  'https://app.example.test/api/ai/gemini-connection?workspaceId=' + workspace;
const empty = {
  state: 'disconnected',
  revision: 0,
  model_id: null,
  updated_at: null,
  verified_until: null,
  inference_enabled: false,
};
const pending = {
  ...empty,
  state: 'pending_verification',
  revision: 1,
  model_id: 'models/fixture',
  updated_at: '2026-12-06T00:00:00Z',
};
const fetcher = vi.fn();

function request(
  method = 'GET',
  body?: unknown,
  origin = 'https://app.example.test',
) {
  return new Request(url, {
    method,
    headers: { Origin: origin, 'X-ThinkFrame-Actor': user, 'Content-Type': 'application/json' },
    ...(body === undefined ? {} : { body: JSON.stringify(body) }),
  });
}

describe('Gemini BYOK settings route', () => {
  beforeEach(() => {
    vi.resetAllMocks();
    vi.stubEnv('PYTHON_GEMINI_BYOK_ENABLED', 'true');
    vi.stubEnv('PYTHON_CORE_URL', 'http://127.0.0.1:8000');
    vi.stubEnv('NEXT_PUBLIC_APP_URL', 'https://app.example.test');
    vi.stubGlobal('fetch', fetcher);
    getUser.mockResolvedValue({
      data: { user: { id: user, email_confirmed_at: 'verified' } },
      error: null,
    });
    getSession.mockResolvedValue({
      data: { session: { user: { id: user }, access_token: 'fixture-token' } },
      error: null,
    });
    createClient.mockResolvedValue({ auth: { getUser, getSession } });
    fetcher.mockImplementation(async () => Response.json(empty));
  });

  afterEach(() => {
    vi.unstubAllEnvs();
    vi.unstubAllGlobals();
  });

  it('reads status without a key and saves only the provided key', async () => {
    const read = await GET(request());
    expect(read.status).toBe(200);
    expect((await read.json()).data).toEqual(empty);
    fetcher.mockResolvedValueOnce(Response.json(pending));
    const saved = await PUT(request('PUT', { revision: 0, api_key: key }));
    expect(saved.status).toBe(200);
    expect(saved.headers.get('cache-control')).toBe('no-store');
    const body = await saved.json();
    expect(body.data).toEqual(pending);
    expect(JSON.stringify(body)).not.toContain(key);
    const [target, options] = fetcher.mock.calls[1];
    expect(target.pathname).toBe(
      '/v1/workspaces/' + workspace + '/gemini-connection',
    );
    expect(options.headers.Authorization).toBe('Bearer fixture-token');
    expect(JSON.parse(options.body)).toEqual({ revision: 0, api_key: key });
    expect(options.redirect).toBe('error');
  });

  it('rejects missing or changed actors before a credential mutation', async () => {
    const write = request('PUT', { revision: 0, api_key: key });
    write.headers.delete('X-ThinkFrame-Actor');
    expect((await PUT(write)).status).toBe(409);
    write.headers.set('X-ThinkFrame-Actor', workspace);
    expect((await PUT(write)).status).toBe(409);
    expect(fetcher).not.toHaveBeenCalled();
  });

  it('denies cross-origin writes and missing authorization', async () => {
    expect(
      (
        await PUT(
          request('PUT', { revision: 0, api_key: key }, 'https://evil.test'),
        )
      ).status,
    ).toBe(403);
    getUser.mockResolvedValueOnce({ data: { user: null }, error: null });
    expect((await GET(request())).status).toBe(401);
    expect(fetcher).not.toHaveBeenCalled();
  });

  it('checks configured public origin despite internal URL normalization', async () => {
    fetcher.mockResolvedValueOnce(Response.json(pending));
    const normalized = new Request(
      url.replace('https://app.example.test', 'http://localhost:3000'),
      {
        method: 'PUT',
        headers: {
          Origin: 'https://app.example.test',
          'X-ThinkFrame-Actor': user,
          'Content-Type': 'application/json',
        },
        body: JSON.stringify({ revision: 0, api_key: key }),
      },
    );
    expect((await PUT(normalized)).status).toBe(200);
    vi.stubEnv('NEXT_PUBLIC_APP_URL', '');
    expect(
      (await PUT(request('PUT', { revision: 0, api_key: key }))).status,
    ).toBe(403);
    expect(fetcher).toHaveBeenCalledTimes(1);
  });

  it('rejects extra actor fields and disabled configuration', async () => {
    const forged = { revision: 0, api_key: key, user_id: user };
    expect((await PUT(request('PUT', forged))).status).toBe(400);
    vi.stubEnv('PYTHON_GEMINI_BYOK_ENABLED', 'false');
    expect((await PUT(request('PUT', { revision: 0, api_key: key }))).status).toBe(404);
    expect(fetcher).not.toHaveBeenCalled();
  });

  it('rejects unexpected fields or enabled inference in a response', async () => {
    for (const invalid of [
      { ...pending, secret: key },
      { ...pending, inference_enabled: true },
      { ...pending, revision: 2 },
    ]) {
      fetcher.mockResolvedValueOnce(Response.json(invalid));
      const response = await PUT(request('PUT', { revision: 0, api_key: key }));
      expect(response.status).toBe(503);
      expect(await response.text()).not.toContain(key);
    }
  });

  it('disconnects without sending a key and does not replay failures', async () => {
    fetcher.mockResolvedValueOnce(
      Response.json({ detail: key }, { status: 409 }),
    );
    const response = await DELETE(request('DELETE', { revision: 1 }));
    expect(response.status).toBe(409);
    expect(await response.text()).not.toContain(key);
    expect(fetcher).toHaveBeenCalledTimes(1);
    expect(JSON.parse(fetcher.mock.calls[0][1].body)).toEqual({ revision: 1 });
  });
});
