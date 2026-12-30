// @vitest-environment node
import { beforeEach, describe, expect, it, vi } from 'vitest';

const { env, admin, rpc, abortSignal } = vi.hoisted(() => ({
  env: vi.fn(),
  admin: vi.fn(),
  rpc: vi.fn(),
  abortSignal: vi.fn(),
}));

vi.mock('@/server/env.server', () => ({ getServerEnv: env }));
vi.mock('@/server/supabase/admin', () => ({
  createSupabaseAdminClient: admin,
}));

import { POST } from './route';

const secret = 'synthetic-gateway-recovery-secret-only';
const report = { expired: 3, ambiguous: 2, skipped: 1, replayed: 0 };
function request(authorization?: string) {
  return new Request('https://app.example.test/api/internal/ai/recovery', {
    method: 'POST',
    headers: authorization ? { authorization } : {},
    body: JSON.stringify({ limit: 10000, action: 'replay' }),
  });
}

describe('bounded gateway recovery', () => {
  beforeEach(() => {
    vi.resetAllMocks();
    env.mockReturnValue({
      AI_GATEWAY_RECOVERY_ENABLED: true,
      AI_GATEWAY_RECOVERY_SECRET: secret,
    });
    admin.mockReturnValue({ rpc });
    rpc.mockReturnValue({ abortSignal });
    abortSignal.mockResolvedValue({ data: report, error: null });
  });

  it('requires explicit activation and a dedicated secret', async () => {
    env.mockReturnValueOnce({ AI_GATEWAY_RECOVERY_SECRET: secret });
    expect((await POST(request('Bearer ' + secret))).status).toBe(404);
    env.mockReturnValueOnce({ AI_GATEWAY_RECOVERY_ENABLED: true });
    expect((await POST(request('Bearer ' + secret))).status).toBe(404);
    expect(admin).not.toHaveBeenCalled();
  });

  it('denies unauthenticated and unrelated operator credentials', async () => {
    expect((await POST(request())).status).toBe(401);
    expect((await POST(request('Bearer other'))).status).toBe(401);
    expect(admin).not.toHaveBeenCalled();
  });

  it('uses only the fixed recovery batch', async () => {
    const result = await POST(request('Bearer ' + secret));
    expect(result.status).toBe(200);
    expect(result.headers.get('cache-control')).toBe('no-store');
    expect((await result.json()).data).toEqual({
      ...report,
      inferenceEnabled: false,
    });
    expect(rpc).toHaveBeenCalledTimes(1);
    expect(rpc).toHaveBeenCalledWith('expire_due_ai_free_executions', {
      p_limit: 100,
    });
    expect(abortSignal).toHaveBeenCalledWith(expect.any(AbortSignal));
  });

  it.each([
    null,
    { ...report, replayed: 1 },
    { ...report, expired: 100 },
    { ...report, expired: -1 },
    { ...report, secret: 'private' },
  ])('fails closed for invalid recovery reports', async (data) => {
    abortSignal.mockResolvedValueOnce({ data, error: null });
    expect((await POST(request('Bearer ' + secret))).status).toBe(503);
    expect(rpc).toHaveBeenCalledTimes(1);
  });

  it('never retries or exposes a database failure', async () => {
    abortSignal.mockRejectedValueOnce(new Error('private database error'));
    const result = await POST(request('Bearer ' + secret));
    expect(result.status).toBe(503);
    expect(JSON.stringify(await result.json())).not.toContain('private');
    expect(rpc).toHaveBeenCalledTimes(1);
  });
});
