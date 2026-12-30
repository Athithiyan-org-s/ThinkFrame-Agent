// @vitest-environment node
import fixture from '../../../../../packages/contracts/fixtures/provider-catalog.json';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';

const { user, membership } = vi.hoisted(() => ({
  user: vi.fn(),
  membership: vi.fn(),
}));

// Auth/RLS is exercised separately against disposable Supabase. This suite
// invokes the real Next.js handlers and the actual private API over HTTP.
vi.mock('@/server/supabase/server', () => ({
  createSupabaseServerClient: () => ({
    auth: { getUser: user },
    from: () => ({
      select: () => ({
        eq: () => ({
          eq: () => ({ limit: () => ({ maybeSingle: membership }) }),
        }),
      }),
    }),
  }),
}));
vi.mock('@/server/ai/registry', () => ({
  readRegistry: () => {
    throw new Error('Unexpected persistent registry access');
  },
}));
vi.mock('@/server/env.server', () => ({
  getServerEnv: () => ({
    AI_PERSISTENT_CATALOG_ENABLED: false,
    AI_DIRECT_DISCOVERY_ENABLED:
      process.env.AI_DIRECT_DISCOVERY_ENABLED === 'true',
    AI_CATALOG_REFRESH_SECRET: process.env.AI_CATALOG_REFRESH_SECRET,
    GOOGLE_GENERATIVE_AI_API_KEY: 'synthetic-gemini',
    GROQ_API_KEY: 'synthetic-groq',
  }),
}));

const secret = 'synthetic-catalog-operator-secret-only';
const origin = 'http://127.0.0.1:8001';
const originalFetch = globalThis.fetch;
const providers = ['openrouter', 'gemini', 'groq'] as const;
type Provider = (typeof providers)[number];
const cases = fixture.cases.filter(
  (entry) => entry.expected.totalDiscovered > 0,
);
const destinations: Record<string, Provider> = {
  'https://openrouter.ai': 'openrouter',
  'https://generativelanguage.googleapis.com': 'gemini',
  'https://api.groq.com': 'groq',
};

async function scenario(name: string) {
  const result = await originalFetch(origin + '/__test/scenario/' + name, {
    method: 'POST',
  });
  expect(result.status).toBe(200);
}

async function counts() {
  return (await (await originalFetch(origin + '/__test/counts')).json()) as {
    calls: Record<Provider, number>;
    cancelled: number;
  };
}

let rollback = false;
let legacyRequests = 0;
let blockedRequests = 0;
let coreRequests = 0;
const guardedFetch: typeof fetch = async (input, init) => {
  const url = new URL(input instanceof Request ? input.url : String(input));
  if (url.origin === origin) {
    coreRequests += 1;
    return originalFetch(input, init);
  }
  const provider = destinations[url.origin];
  if (!rollback || !provider) {
    blockedRequests += 1;
    throw new Error('External fetch blocked in test');
  }
  const entry = cases.find((item) => item.provider === provider)!;
  legacyRequests += 1;
  const page = url.searchParams.has('pageToken') ? 1 : 0;
  return Response.json(entry.pages[page]);
};

async function discover(provider: Provider, signal?: AbortSignal) {
  if (provider === 'openrouter') {
    const { GET } = await import('@/app/api/ai/models/route');
    const url = 'https://app.example.test/api/ai/models?candidatesOnly=false';
    return GET(new Request(url, { signal }));
  }
  const { POST } = await import('@/app/api/internal/ai/catalog/direct/route');
  const url = 'https://app.example.test/api/internal/ai/catalog/direct';
  return POST(
    new Request(url + '?provider=' + provider, {
      method: 'POST',
      headers: { Authorization: 'Bearer ' + secret },
      signal,
    }),
  );
}

describe.skipIf(process.env.CATALOG_HTTP_TEST !== 'true')(
  'real provider bridge HTTP acceptance',
  () => {
    beforeEach(async () => {
      vi.resetModules();
      rollback = false;
      legacyRequests = 0;
      blockedRequests = 0;
      coreRequests = 0;
      vi.stubGlobal('fetch', guardedFetch);
      vi.stubEnv('PYTHON_CORE_URL', origin);
      vi.stubEnv('AI_CATALOG_REFRESH_SECRET', secret);
      vi.stubEnv('AI_DIRECT_DISCOVERY_ENABLED', 'true');
      for (const provider of providers) {
        vi.stubEnv(
          'PYTHON_' + provider.toUpperCase() + '_DISCOVERY_ENABLED',
          'true',
        );
      }
      user.mockResolvedValue({
        data: {
          user: { id: 'synthetic-user', email_confirmed_at: '2026-12-05' },
        },
      });
      membership.mockResolvedValue({
        data: { workspace_id: 'synthetic-workspace' },
        error: null,
      });
      await scenario('success');
    });

    afterEach(() => {
      vi.unstubAllGlobals();
      vi.unstubAllEnvs();
      vi.resetAllMocks();
      expect(blockedRequests).toBe(0);
    });

    it.each(providers)(
      'routes %s through Python, not the legacy adapter',
      async (provider) => {
        const entry = cases.find((item) => item.provider === provider)!;
        const response = await discover(provider);
        expect(response.status).toBe(200);
        expect(response.headers.get('cache-control')).toBe('no-store');
        const body = (await response.json()).data;
        const expected = entry.expected;
        expect(body).toMatchObject({
          totalDiscovered: expected.totalDiscovered,
          zeroPriceCandidates: expected.zeroPriceCandidates,
          verifiedHostedFree: 0,
          inferenceEnabled: false,
        });
        expect(
          body.models.map((model: { discoveredAt: string }) => ({
            ...model,
            discoveredAt: fixture.timestamp,
          })),
        ).toEqual(expected.models);
        expect(JSON.stringify(body)).not.toContain(secret);
        expect(JSON.stringify(body)).not.toContain('synthetic-gemini');
        expect(JSON.stringify(body)).not.toContain('synthetic-groq');
        expect((await counts()).calls[provider]).toBe(entry.pages.length);
        expect(legacyRequests).toBe(0);
        expect(coreRequests).toBe(1);
      },
    );

    it.each(providers)(
      'fails closed on disabled Python %s',
      async (provider) => {
        await scenario('disabled');
        expect((await discover(provider)).status).toBe(503);
        expect((await counts()).calls[provider]).toBe(0);
      },
    );

    it.each(providers)(
      'supports explicit rollback for %s without external calls',
      async (provider) => {
        rollback = true;
        vi.stubEnv(
          'PYTHON_' + provider.toUpperCase() + '_DISCOVERY_ENABLED',
          'false',
        );
        expect((await discover(provider)).status).toBe(200);
        expect(legacyRequests).toBe(
          cases.find((item) => item.provider === provider)!.pages.length,
        );
        expect((await counts()).calls[provider]).toBe(0);
        expect(coreRequests).toBe(0);
      },
    );

    it.each(providers)(
      'sanitizes malformed, timed-out and rate-limited %s',
      async (provider) => {
        for (const mode of ['malformed', 'timeout', 'rate-limited']) {
          await scenario(mode);
          const result = await discover(provider);
          expect(result.status).toBe(
            mode === 'rate-limited' && provider !== 'openrouter' ? 429 : 503,
          );
          expect(await result.text()).not.toContain('synthetic private');
          expect((await counts()).calls[provider]).toBe(1);
          expect(legacyRequests).toBe(0);
        }
      },
    );

    it('denies missing direct credentials and pagination loops', async () => {
      await scenario('missing-keys');
      for (const provider of ['groq', 'gemini'] as const) {
        const result = await discover(provider);
        expect(result.status).toBe(503);
        expect((await result.json()).error.code).toBe('CREDENTIAL_MISSING');
        expect((await counts()).calls[provider]).toBe(0);
      }
      await scenario('page-loop');
      expect((await discover('gemini')).status).toBe(503);
      expect((await counts()).calls.gemini).toBe(2);
    });

    it('denies unauthorized browser and operator requests before provider access', async () => {
      user.mockResolvedValueOnce({ data: { user: null } });
      expect((await discover('openrouter')).status).toBe(401);
      membership.mockResolvedValueOnce({ data: null, error: null });
      expect((await discover('openrouter')).status).toBe(403);
      const { POST } = await import(
        '@/app/api/internal/ai/catalog/direct/route'
      );
      for (const provider of ['gemini', 'groq']) {
        const request = new Request(
          'https://app.example.test/api/internal/ai/catalog/direct?provider=' +
            provider,
          { method: 'POST' },
        );
        expect((await POST(request)).status).toBe(401);
      }
      expect((await counts()).calls).toEqual({
        openrouter: 0,
        gemini: 0,
        groq: 0,
      });
      expect(coreRequests).toBe(0);
    });

    it.each(['gemini', 'groq'] as const)(
      'cancels a pending %s upstream on caller disconnect',
      async (provider) => {
        await scenario('slow');
        const controller = new AbortController();
        const pending = discover(provider, controller.signal);
        try {
          await vi.waitFor(
            async () => {
              expect((await counts()).calls[provider]).toBe(1);
            },
            { timeout: 3000 },
          );
        } finally {
          controller.abort();
        }
        expect((await pending).status).toBe(503);
        await vi.waitFor(
          async () => {
            expect((await counts()).cancelled).toBe(1);
          },
          { timeout: 3000 },
        );
      },
      10000,
    );
  },
);
