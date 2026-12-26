// @vitest-environment node
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import fixture from '../../../../../../../packages/contracts/fixtures/usage-summary.json';
import { GET } from './route';

const { getUser, getSession, authClient } = vi.hoisted(() => ({
  getUser: vi.fn(),
  getSession: vi.fn(),
  authClient: vi.fn(),
}));
vi.mock('@/server/supabase/server', () => ({
  createSupabaseServerClient: authClient,
}));

const base = fixture.summary;
const query = new URLSearchParams({
  workspaceId: base.workspace_id,
  organizationId: base.organization_id,
  from: base.from_reserved_at,
  to: base.to_reserved_at,
});
const fetcher = vi.fn();
function request(params = query) {
  return new Request('https://app.example.test/api/ai/usage?' + params);
}
function json(value: unknown, status = 200) {
  return Response.json(value, { status });
}

describe('caller-scoped usage route', () => {
  beforeEach(() => {
    vi.resetAllMocks();
    vi.stubEnv('PYTHON_USAGE_READS_ENABLED', 'true');
    vi.stubEnv('PYTHON_CORE_URL', 'http://127.0.0.1:8000');
    vi.stubGlobal('fetch', fetcher);
    getUser.mockResolvedValue({
      data: {
        user: {
          id: fixture.user_id,
          email_confirmed_at: base.from_reserved_at,
        },
      },
      error: null,
    });
    getSession.mockResolvedValue({
      data: {
        session: {
          user: { id: fixture.user_id },
          access_token: 'synthetic-caller-token',
        },
      },
      error: null,
    });
    authClient.mockResolvedValue({ auth: { getUser, getSession } });
    fetcher.mockImplementation(async () => json(base));
  });

  afterEach(() => {
    vi.unstubAllEnvs();
    vi.unstubAllGlobals();
  });

  it('preserves the shared contract and sends only the verified caller token', async () => {
    const response = await GET(request());
    expect(response.status).toBe(200);
    expect(response.headers.get('cache-control')).toBe('no-store');
    expect((await response.json()).data).toEqual(base);
    const [url, options] = fetcher.mock.calls[0];
    expect(url.pathname).toBe('/v1/workspaces/' + base.workspace_id + '/usage');
    expect(url.searchParams.get('organization_id')).toBe(base.organization_id);
    expect(url.searchParams.get('from_reserved_at')).toBe(
      base.from_reserved_at,
    );
    expect(options.headers).toEqual({
      Authorization: 'Bearer synthetic-caller-token',
    });
    expect(options.redirect).toBe('error');
    expect(options.cache).toBe('no-store');
  });

  it('rejects disabled, unverified and mismatched sessions before forwarding', async () => {
    vi.stubEnv('PYTHON_USAGE_READS_ENABLED', 'false');
    expect((await GET(request())).status).toBe(404);
    vi.stubEnv('PYTHON_USAGE_READS_ENABLED', 'true');
    getUser.mockResolvedValueOnce({ data: { user: null }, error: null });
    expect((await GET(request())).status).toBe(401);
    getSession.mockResolvedValueOnce({
      data: { session: { user: { id: fixture.foreign_id } } },
      error: null,
    });
    expect((await GET(request())).status).toBe(401);
    expect(fetcher).not.toHaveBeenCalled();
  });

  it('rejects duplicate parameters and forged actors before forwarding', async () => {
    const forged = new URLSearchParams(query);
    forged.set('userId', fixture.foreign_id);
    expect((await GET(request(forged))).status).toBe(400);
    forged.delete('userId');
    forged.append('workspaceId', fixture.foreign_id);
    expect((await GET(request(forged))).status).toBe(400);
    expect(fetcher).not.toHaveBeenCalled();
  });

  it('preserves denial and never returns upstream diagnostic details', async () => {
    fetcher.mockResolvedValueOnce(json({ detail: 'private detail' }, 403));
    const response = await GET(request());
    expect(response.status).toBe(403);
    expect(JSON.stringify(await response.json())).not.toContain(
      'private detail',
    );
    fetcher.mockResolvedValueOnce(json({ detail: 'private detail' }, 500));
    expect((await GET(request())).status).toBe(503);
  });

  it('rejects a mismatched tenant, quota disclosure and private response fields', async () => {
    for (const report of [
      { ...base, workspace_id: fixture.foreign_id },
      { ...base, quota_limit: 100 },
      {
        ...base,
        history: [{ ...base.history[0], credential_id: fixture.foreign_id }],
      },
    ]) {
      fetcher.mockResolvedValueOnce(json(report));
      expect((await GET(request())).status).toBe(502);
    }
  });

  it('preserves aggregate decimal tokens beyond the JS safe integer range', async () => {
    const report = {
      ...base,
      settled_usage: {
        input_tokens: '9007199254740993',
        output_tokens: '2',
        total_tokens: '9007199254740995',
        cost_status: 'zero_reported',
      },
    };
    fetcher.mockResolvedValueOnce(json(report));
    const response = await GET(request());
    expect(response.status).toBe(200);
    expect((await response.json()).data.settled_usage.total_tokens).toBe(
      '9007199254740995',
    );
  });

  it('rejects a cursor that does not match the last reservation', async () => {
    const one = new URLSearchParams(query);
    one.set('limit', '1');
    fetcher.mockResolvedValueOnce(
      json({
        ...base,
        history: [base.history[0]],
        next_cursor: {
          reserved_at: base.history[0].reserved_at,
          id: fixture.foreign_id,
        },
      }),
    );
    expect((await GET(request(one))).status).toBe(502);
  });
});
