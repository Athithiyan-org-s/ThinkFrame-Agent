// @vitest-environment node
import fixture from '../../../../../packages/contracts/fixtures/workspace-reads.json';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';

const { auth, from } = vi.hoisted(() => ({
  auth: { getUser: vi.fn(), getSession: vi.fn() },
  from: vi.fn(),
}));

vi.mock('@/server/supabase/server', () => ({
  createSupabaseServerClient: () => ({ auth, from }),
}));

import { GET as detail } from '@/app/api/workspaces/[workspaceId]/route';
import { GET as members } from '@/app/api/workspaces/[workspaceId]/members/route';
import {
  readPythonWorkspaceDetail,
  readPythonWorkspaceMembers,
} from './python-reads';

const origin = 'https://core.example';
const workspaceId = fixture.organization.workspace.id;
const userId = fixture.userId;
const context = { params: Promise.resolve({ workspaceId }) };
const request = new Request('https://app.example.test');
const token = 'synthetic-user-token';

beforeEach(() => {
  vi.resetAllMocks();
  vi.stubEnv('PYTHON_WORKSPACE_READS_ENABLED', 'true');
  vi.stubEnv('PYTHON_CORE_URL', origin);
  auth.getUser.mockResolvedValue({ data: { user: { id: userId } } });
  auth.getSession.mockResolvedValue({
    data: { session: { user: { id: userId }, access_token: token } },
  });
});

afterEach(() => {
  vi.unstubAllEnvs();
  vi.unstubAllGlobals();
});

describe('workspace read bridge', () => {
  it('preserves the detail and member contracts over the enabled web routes', async () => {
    const transport = vi
      .fn()
      .mockResolvedValueOnce(Response.json(fixture.organization))
      .mockResolvedValueOnce(Response.json(fixture.members));
    vi.stubGlobal('fetch', transport);
    const detailResult = await detail(request, context);
    expect(detailResult.status).toBe(200);
    expect(await detailResult.json()).toEqual(fixture.organization);
    expect(detailResult.headers.get('Cache-Control')).toBe('no-store');
    const memberResult = await members(request, context);
    expect(memberResult.status).toBe(200);
    expect(await memberResult.json()).toEqual(fixture.members);
    for (const suffix of ['', '/members']) {
      expect(transport).toHaveBeenCalledWith(
        new URL('/v1/workspaces/' + workspaceId + suffix, origin),
        expect.objectContaining({
          headers: { Authorization: 'Bearer ' + token },
          redirect: 'error',
          cache: 'no-store',
        }),
      );
    }
    expect(from).not.toHaveBeenCalled();
  });

  it('denies missing or mismatched user sessions before forwarding', async () => {
    const transport = vi.fn();
    vi.stubGlobal('fetch', transport);
    auth.getUser.mockResolvedValueOnce({ data: { user: null } });
    expect((await detail(request, context)).status).toBe(401);
    auth.getSession.mockResolvedValueOnce({
      data: {
        session: { user: { id: 'different-user' }, access_token: token },
      },
    });
    expect((await members(request, context)).status).toBe(401);
    expect(transport).not.toHaveBeenCalled();
    expect(from).not.toHaveBeenCalled();
  });

  it('fails closed when the configured core fails or is disabled', async () => {
    const transport = vi
      .fn()
      .mockRejectedValueOnce(new Error('synthetic failure'))
      .mockResolvedValueOnce(
        Response.json({ detail: 'NOT_FOUND' }, { status: 404 }),
      );
    vi.stubGlobal('fetch', transport);
    expect((await detail(request, context)).status).toBe(503);
    expect((await members(request, context)).status).toBe(503);
    expect(from).not.toHaveBeenCalled();
  });

  it('retains the legacy detail route when explicitly disabled', async () => {
    vi.stubEnv('PYTHON_WORKSPACE_READS_ENABLED', 'false');
    const transport = vi.fn();
    vi.stubGlobal('fetch', transport);
    const query = {
      select: vi.fn(),
      eq: vi.fn(),
      maybeSingle: vi.fn(),
    };
    query.select.mockReturnValue(query);
    query.eq.mockReturnValue(query);
    query.maybeSingle
      .mockResolvedValueOnce({ data: fixture.organization.workspace })
      .mockResolvedValueOnce({ data: fixture.organization.organization });
    from.mockReturnValue(query);
    const result = await detail(request, context);
    expect(result.status).toBe(200);
    expect(await result.json()).toEqual(fixture.organization);
    expect(transport).not.toHaveBeenCalled();
    expect(from).toHaveBeenCalledWith('workspaces');
  });

  it('rejects an invalid workspace identity or organization relation', async () => {
    vi.stubGlobal(
      'fetch',
      vi
        .fn()
        .mockResolvedValueOnce(Response.json(fixture.personal))
        .mockResolvedValueOnce(
          Response.json({ ...fixture.organization, organization: null }),
        ),
    );
    for (let attempt = 0; attempt < 2; attempt++) {
      const result = await readPythonWorkspaceDetail(
        origin,
        token,
        workspaceId,
      );
      expect(result.status).toBe(502);
    }
  });

  it('rejects duplicate members and revoked actor permissions', async () => {
    const [owner, viewer] = fixture.members.members;
    vi.stubGlobal(
      'fetch',
      vi
        .fn()
        .mockResolvedValueOnce(Response.json({ members: [owner, owner] }))
        .mockResolvedValueOnce(Response.json({ members: [viewer] })),
    );
    for (let attempt = 0; attempt < 2; attempt++) {
      const result = await readPythonWorkspaceMembers(
        origin,
        token,
        workspaceId,
        userId,
      );
      expect(result.status).toBe(502);
    }
  });

  it('maps only allowlisted not-found and forbidden responses', async () => {
    vi.stubGlobal(
      'fetch',
      vi
        .fn()
        .mockResolvedValueOnce(
          Response.json({ detail: 'Organization not found' }, { status: 404 }),
        )
        .mockResolvedValueOnce(
          Response.json({ detail: 'Forbidden' }, { status: 403 }),
        )
        .mockResolvedValueOnce(
          Response.json({ detail: 'private upstream detail' }, { status: 404 }),
        ),
    );
    const missing = await readPythonWorkspaceDetail(origin, token, workspaceId);
    expect(missing.status).toBe(404);
    expect(await missing.json()).toEqual({ error: 'Organization not found' });
    const denied = await readPythonWorkspaceMembers(
      origin,
      token,
      workspaceId,
      userId,
    );
    expect(denied.status).toBe(403);
    const unknown = await readPythonWorkspaceDetail(origin, token, workspaceId);
    expect(unknown.status).toBe(503);
    expect(JSON.stringify(await unknown.json())).not.toContain('private');
  });

  it('rejects an invalid origin or path before fetch', async () => {
    const transport = vi.fn();
    vi.stubGlobal('fetch', transport);
    expect(
      (
        await readPythonWorkspaceDetail(
          'http://core.example',
          token,
          workspaceId,
        )
      ).status,
    ).toBe(503);
    expect(
      (await readPythonWorkspaceDetail(origin, token, '../profile')).status,
    ).toBe(404);
    expect(transport).not.toHaveBeenCalled();
  });
});
