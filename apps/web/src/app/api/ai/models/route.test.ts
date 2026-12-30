// @vitest-environment node
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';

const { createClient, discover, getUser, membership, getSession } = vi.hoisted(
  () => ({
    createClient: vi.fn(),
    discover: vi.fn(),
    getUser: vi.fn(),
    membership: vi.fn(),
    getSession: vi.fn(),
  }),
);

vi.mock('@/server/supabase/server', () => ({
  createSupabaseServerClient: createClient,
}));
vi.mock('@/server/ai/catalog', () => ({
  providerCatalog: { discover },
}));

const { readRegistry, readDirectRegistry } = vi.hoisted(() => ({
  readRegistry: vi.fn(),
  readDirectRegistry: vi.fn(),
}));
vi.mock('@/server/ai/registry', () => ({ readRegistry, readDirectRegistry }));
vi.mock('@/server/env.server', () => ({
  getServerEnv: () => ({
    AI_PERSISTENT_CATALOG_ENABLED:
      process.env.AI_PERSISTENT_CATALOG_ENABLED === 'true',
    AI_DIRECT_DISCOVERY_ENABLED:
      process.env.AI_DIRECT_DISCOVERY_ENABLED === 'true',
  }),
}));

import { GET } from './route';

function request(query = '') {
  return new Request('https://app.example.test/api/ai/models' + query);
}

describe('authenticated provider discovery', () => {
  beforeEach(() => {
    vi.resetAllMocks();
    vi.stubEnv('PYTHON_MODEL_HUB_ENABLED', 'false');
    vi.stubEnv('AI_PERSISTENT_CATALOG_ENABLED', 'false');
    vi.stubEnv('AI_DIRECT_DISCOVERY_ENABLED', 'false');
    getUser.mockResolvedValue({
      data: {
        user: { id: 'test-user', email_confirmed_at: '2026-12-05' },
      },
    });
    membership.mockResolvedValue({
      data: { workspace_id: 'test-workspace' },
      error: null,
    });
    createClient.mockResolvedValue({
      auth: { getUser, getSession },
      from: () => ({
        select: () => ({
          eq: () => ({
            eq: () => ({ limit: () => ({ maybeSingle: membership }) }),
          }),
        }),
      }),
    });
    discover.mockResolvedValue({
      discoveredAt: '2026-12-05T00:00:00.000Z',
      totalDiscovered: 2,
      zeroPriceCandidates: 1,
      verifiedHostedFree: 0,
      models: [
        {
          providerModelId: 'example/chat:free',
          catalogZeroPriceCandidate: true,
          freeEligible: false,
        },
        {
          providerModelId: 'example/paid',
          catalogZeroPriceCandidate: false,
          freeEligible: false,
        },
      ],
    });
  });

  afterEach(() => {
    vi.unstubAllEnvs();
  });

  it('fails closed without a matching caller session when Python Hub is enabled', async () => {
    vi.stubEnv('PYTHON_MODEL_HUB_ENABLED', 'true');
    getSession.mockResolvedValue({
      data: { session: { user: { id: 'foreign' } } },
      error: null,
    });
    expect((await GET(request())).status).toBe(401);
    expect(discover).not.toHaveBeenCalled();
    expect(readRegistry).not.toHaveBeenCalled();
  });

  it('uses persistent storage without live fallback when enabled', async () => {
    vi.stubEnv('AI_PERSISTENT_CATALOG_ENABLED', 'true');
    readRegistry.mockResolvedValueOnce(await discover());
    discover.mockClear();
    const response = await GET(request());
    expect(response.status).toBe(200);
    expect((await response.json()).data.catalogSource).toBe('registry');
    expect(readRegistry).toHaveBeenCalledTimes(1);
    expect(discover).not.toHaveBeenCalled();
    readRegistry.mockRejectedValueOnce(new Error('stale'));
    expect((await GET(request())).status).toBe(503);
    expect(discover).not.toHaveBeenCalled();
  });

  it('reads direct catalogs only from the opted-in registry', async () => {
    const query = '?provider=groq&candidatesOnly=false';
    expect((await GET(request(query))).status).toBe(404);
    vi.stubEnv('AI_PERSISTENT_CATALOG_ENABLED', 'true');
    vi.stubEnv('AI_DIRECT_DISCOVERY_ENABLED', 'true');
    readDirectRegistry.mockResolvedValueOnce({
      discoveredAt: '2026-12-05T00:00:00.000Z',
      totalDiscovered: 1,
      zeroPriceCandidates: 0,
      verifiedHostedFree: 0,
      models: [{ providerModelId: 'fixture/model', freeEligible: false }],
    });
    const response = await GET(request(query));
    expect(response.status).toBe(200);
    expect((await response.json()).data.inferenceEnabled).toBe(false);
    expect(readDirectRegistry).toHaveBeenCalledWith('groq');
    expect(discover).not.toHaveBeenCalled();
    expect(readRegistry).not.toHaveBeenCalled();
    readDirectRegistry.mockRejectedValueOnce(new Error('missing'));
    expect((await GET(request(query))).status).toBe(503);
    expect(discover).not.toHaveBeenCalled();
  });

  it('blocks unauthenticated and unverified accounts before discovery', async () => {
    getUser.mockResolvedValueOnce({ data: { user: null } });
    expect((await GET(request())).status).toBe(401);
    getUser.mockResolvedValueOnce({ data: { user: { id: 'test-user' } } });
    expect((await GET(request())).status).toBe(401);
    expect(membership).not.toHaveBeenCalled();
    expect(discover).not.toHaveBeenCalled();
  });

  it('requires active membership before contacting the provider', async () => {
    membership.mockResolvedValueOnce({ data: null, error: null });
    expect((await GET(request())).status).toBe(403);
    expect(discover).not.toHaveBeenCalled();
  });

  it('validates pagination before discovery', async () => {
    expect((await GET(request('?limit=101'))).status).toBe(400);
    expect(discover).not.toHaveBeenCalled();
  });

  it('does not misrepresent candidates as verified free models', async () => {
    const response = await GET(request());
    expect(response.status).toBe(200);
    expect(response.headers.get('cache-control')).toBe('no-store');
    const body = await response.json();
    expect(body.data).toMatchObject({
      totalDiscovered: 2,
      zeroPriceCandidates: 1,
      verifiedHostedFree: 0,
      inferenceEnabled: false,
      models: [{ providerModelId: 'example/chat:free', freeEligible: false }],
    });
  });

  it('supports bounded browsing of the full catalog', async () => {
    const response = await GET(request('?candidatesOnly=false&limit=1'));
    const body = await response.json();
    expect(body.data.models).toHaveLength(1);
    expect(body.data.nextOffset).toBe(1);
  });

  it('returns a sanitized error when the provider fails', async () => {
    discover.mockRejectedValueOnce(new Error('private upstream content'));
    const response = await GET(request());
    expect(response.status).toBe(503);
    const body = await response.json();
    expect(body.error.code).toBe('CATALOG_UNAVAILABLE');
    expect(JSON.stringify(body)).not.toContain('private upstream content');
  });
});
