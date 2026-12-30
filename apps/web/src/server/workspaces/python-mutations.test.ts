// @vitest-environment node
import fixture from '../../../../../packages/contracts/fixtures/workspace-mutations.json';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';

const { auth, from, rpc } = vi.hoisted(() => ({
  auth: { getUser: vi.fn(), getSession: vi.fn() },
  from: vi.fn(),
  rpc: vi.fn(),
}));

vi.mock('@/server/supabase/server', () => ({
  createSupabaseServerClient: () => ({ auth, from, rpc }),
}));

import { PATCH as settings } from '@/app/api/workspaces/[workspaceId]/route';
import {
  PATCH as role,
  DELETE as remove,
} from '@/app/api/workspaces/[workspaceId]/members/route';

const origin = 'https://core.example';
const context = {
  params: Promise.resolve({ workspaceId: fixture.workspaceId }),
};
const token = 'synthetic-token';
const corePath = '/v1/workspaces/' + fixture.workspaceId;
const outcomeUnknown = 'Mutation outcome unknown. Reload before retrying.';

function request(method: string, body: object) {
  return new Request('https://app.example.test', {
    method,
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify(body),
  });
}

beforeEach(() => {
  vi.resetAllMocks();
  vi.stubEnv('PYTHON_WORKSPACE_MUTATIONS_ENABLED', 'true');
  vi.stubEnv('PYTHON_CORE_URL', origin);
  auth.getUser.mockResolvedValue({ data: { user: { id: fixture.actorId } } });
  auth.getSession.mockResolvedValue({
    data: { session: { user: { id: fixture.actorId }, access_token: token } },
  });
});

afterEach(() => {
  vi.unstubAllEnvs();
  vi.unstubAllGlobals();
});

describe('workspace mutation bridge', () => {
  it('preserves settings, role and removal contracts', async () => {
    const transport = vi
      .fn()
      .mockResolvedValueOnce(Response.json(fixture.settings.response))
      .mockResolvedValueOnce(Response.json(fixture.role.response))
      .mockResolvedValueOnce(Response.json(fixture.remove.response));
    vi.stubGlobal('fetch', transport);
    const operations = [
      {
        handler: settings,
        method: 'PATCH',
        path: corePath,
        body: fixture.settings.organization,
        response: fixture.settings.response,
      },
      {
        handler: role,
        method: 'PATCH',
        path: corePath + '/members',
        body: fixture.role.request,
        response: fixture.role.response,
      },
      {
        handler: remove,
        method: 'DELETE',
        path: corePath + '/members',
        body: fixture.remove.request,
        response: fixture.remove.response,
      },
    ];
    for (const operation of operations) {
      const result = await operation.handler(
        request(operation.method, operation.body),
        context,
      );
      expect(result.status).toBe(200);
      expect(await result.json()).toEqual(operation.response);
      expect(result.headers.get('Cache-Control')).toBe('no-store');
      expect(transport).toHaveBeenCalledWith(
        new URL(operation.path, origin),
        expect.objectContaining({
          method: operation.method,
          body: JSON.stringify(operation.body),
          headers: {
            Authorization: 'Bearer ' + token,
            'Content-Type': 'application/json',
          },
          redirect: 'error',
          cache: 'no-store',
        }),
      );
    }
    expect(from).not.toHaveBeenCalled();
    expect(rpc).not.toHaveBeenCalled();
  });

  it('rejects unauthenticated or mismatched sessions before writing', async () => {
    const transport = vi.fn();
    vi.stubGlobal('fetch', transport);
    auth.getUser.mockResolvedValueOnce({ data: { user: null } });
    expect(
      (await settings(request('PATCH', fixture.settings.personal), context))
        .status,
    ).toBe(401);
    auth.getSession.mockResolvedValueOnce({
      data: {
        session: { user: { id: fixture.targetId }, access_token: token },
      },
    });
    expect(
      (await role(request('PATCH', fixture.role.request), context)).status,
    ).toBe(401);
    expect(transport).not.toHaveBeenCalled();
    expect(from).not.toHaveBeenCalled();
  });

  it('does not retry ambiguous or misconfigured mutations', async () => {
    const transport = vi.fn().mockRejectedValue(new Error('connection lost'));
    vi.stubGlobal('fetch', transport);
    const result = await remove(
      request('DELETE', fixture.remove.request),
      context,
    );
    expect(result.status).toBe(503);
    expect(await result.json()).toEqual({ error: outcomeUnknown });
    expect(transport).toHaveBeenCalledTimes(1);
    expect(from).not.toHaveBeenCalled();
    expect(rpc).not.toHaveBeenCalled();
    vi.stubEnv('PYTHON_CORE_URL', '');
    expect(
      (await role(request('PATCH', fixture.role.request), context)).status,
    ).toBe(503);
    expect(transport).toHaveBeenCalledTimes(1);
  });

  it('only exposes allowlisted domain errors', async () => {
    vi.stubGlobal(
      'fetch',
      vi
        .fn()
        .mockResolvedValueOnce(
          Response.json(
            { detail: 'Organization slug already exists.' },
            { status: 403 },
          ),
        )
        .mockResolvedValueOnce(
          Response.json({ detail: 'private upstream error' }, { status: 403 }),
        ),
    );
    const duplicate = await settings(
      request('PATCH', fixture.settings.organization),
      context,
    );
    expect(duplicate.status).toBe(403);
    expect(await duplicate.json()).toEqual({
      error: 'Organization slug already exists.',
    });
    const hidden = await role(request('PATCH', fixture.role.request), context);
    expect(hidden.status).toBe(503);
    expect(await hidden.json()).toEqual({ error: outcomeUnknown });
  });

  it('rejects successful responses with mismatched identities', async () => {
    vi.stubGlobal(
      'fetch',
      vi
        .fn()
        .mockResolvedValueOnce(Response.json({ workspaceId: fixture.targetId }))
        .mockResolvedValueOnce(
          Response.json({
            member: {
              ...fixture.role.response.member,
              user_id: fixture.actorId,
            },
          }),
        )
        .mockResolvedValueOnce(Response.json({ ok: false })),
    );
    for (const result of [
      await settings(request('PATCH', fixture.settings.personal), context),
      await role(request('PATCH', fixture.role.request), context),
      await remove(request('DELETE', fixture.remove.request), context),
    ]) {
      expect(result.status).toBe(503);
      expect(await result.json()).toEqual({ error: outcomeUnknown });
    }
  });

  it('retains explicit rollback to the existing mutation implementations', async () => {
    vi.stubEnv('PYTHON_WORKSPACE_MUTATIONS_ENABLED', 'false');
    const transport = vi.fn();
    vi.stubGlobal('fetch', transport);
    const query = {
      select: vi.fn(),
      eq: vi.fn(),
      update: vi.fn(),
      delete: vi.fn(),
      maybeSingle: vi.fn(),
    };
    for (const method of ['select', 'eq', 'update', 'delete'] as const)
      query[method].mockReturnValue(query);
    query.maybeSingle
      .mockResolvedValueOnce({ data: { kind: 'personal' } })
      .mockResolvedValueOnce({ data: fixture.role.response.member })
      .mockResolvedValueOnce({ data: { user_id: fixture.targetId } });
    from.mockReturnValue(query);
    rpc.mockResolvedValue({ data: fixture.workspaceId });
    expect(
      (await settings(request('PATCH', fixture.settings.personal), context))
        .status,
    ).toBe(200);
    expect(
      (await role(request('PATCH', fixture.role.request), context)).status,
    ).toBe(200);
    expect(
      (await remove(request('DELETE', fixture.remove.request), context)).status,
    ).toBe(200);
    expect(rpc).toHaveBeenCalledWith('update_workspace_settings', {
      p_workspace_id: fixture.workspaceId,
      p_workspace_name: 'Personal renamed',
    });
    expect(query.update).toHaveBeenCalledWith({ role: 'viewer' });
    expect(query.delete).toHaveBeenCalledTimes(1);
    expect(transport).not.toHaveBeenCalled();
  });
});
