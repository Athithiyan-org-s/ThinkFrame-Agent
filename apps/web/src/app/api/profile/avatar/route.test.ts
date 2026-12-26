// @vitest-environment node
import { beforeEach, describe, expect, it, vi } from 'vitest';

const { auth, read, write, upload, remove, rpc, client } = vi.hoisted(() => ({
  auth: { getUser: vi.fn() },
  read: vi.fn(),
  write: vi.fn(),
  upload: vi.fn(),
  remove: vi.fn(),
  rpc: vi.fn(),
  client: vi.fn(),
}));

vi.mock('@/server/supabase/server', () => ({
  createSupabaseServerClient: client,
}));

import { DELETE, POST } from './route';

const userId = '11111111-1111-4111-8111-111111111111';
const original = userId + '/22222222-2222-4222-8222-222222222222.png';

function imageRequest() {
  const form = new FormData();
  const bytes = new Uint8Array([0xff, 0xd8, 0xff, 0xd9]);
  form.set('avatar', new File([bytes], 'avatar.jpg', { type: 'image/jpeg' }));
  return new Request('https://app.example.test/api/profile/avatar', {
    method: 'POST',
    body: form,
  });
}

describe('avatar lifecycle', () => {
  let current: string | null;

  beforeEach(() => {
    vi.resetAllMocks();
    current = original;
    auth.getUser.mockResolvedValue({ data: { user: { id: userId } } });
    read.mockImplementation(async () => ({
      data: { avatar_path: current },
      error: null,
    }));
    write.mockImplementation(async (expected, next) => {
      if (current !== expected) return { data: null, error: null };
      current = next;
      return { data: { avatar_path: current }, error: null };
    });
    upload.mockResolvedValue({ error: null });
    remove.mockResolvedValue({ error: null });
    rpc.mockResolvedValue({ data: true, error: null });
    client.mockResolvedValue({
      auth,
      rpc,
      storage: { from: () => ({ upload, remove }) },
      from: () => ({
        select: () => ({ eq: () => ({ maybeSingle: read }) }),
        update: (patch: { avatar_path: string | null }) => ({
          eq: (column: string, id: string) => {
            expect(column).toBe('user_id');
            expect(id).toBe(userId);
            const finish = (expected: string | null) => ({
              select: () => ({
                maybeSingle: () => write(expected, patch.avatar_path),
              }),
            });
            return {
              eq: (field: string, value: string) => {
                expect(field).toBe('avatar_path');
                return finish(value);
              },
              is: (field: string, value: null) => {
                expect(field).toBe('avatar_path');
                return finish(value);
              },
            };
          },
        }),
      }),
    });
  });

  it('requires a durable reservation before any upload', async () => {
    rpc.mockResolvedValueOnce({ data: false, error: null });
    expect((await POST(imageRequest())).status).toBe(503);
    expect(rpc).toHaveBeenCalledWith(
      'reserve_profile_avatar',
      expect.objectContaining({ p_path: expect.stringContaining(userId) }),
    );
    expect(upload).not.toHaveBeenCalled();
    expect(write).not.toHaveBeenCalled();
  });

  it('keeps the durable record when storage acknowledgement fails', async () => {
    rpc.mockImplementation(async (name) => ({
      data: name !== 'finish_own_profile_avatar_cleanup',
      error: null,
    }));
    const response = await DELETE();
    expect(response.status).toBe(200);
    expect((await response.json()).cleanupPending).toBe(true);
    expect(current).toBeNull();
    expect(remove).toHaveBeenCalledTimes(2);
  });

  it('does not delete a candidate when its retirement is denied', async () => {
    rpc.mockResolvedValueOnce({ data: false, error: null });
    const response = await DELETE();
    expect((await response.json()).cleanupPending).toBe(true);
    expect(remove).not.toHaveBeenCalled();
  });

  it('does not remove storage when the profile cannot be loaded', async () => {
    read.mockResolvedValueOnce({ data: null, error: { message: 'failed' } });
    expect((await DELETE()).status).toBe(503);
    expect(remove).not.toHaveBeenCalled();
    expect(write).not.toHaveBeenCalled();
  });

  it('detaches the database pointer before removing an old avatar', async () => {
    remove.mockImplementation(async () => {
      expect(current).toBeNull();
      return { error: null };
    });
    expect((await DELETE()).status).toBe(200);
    expect(remove).toHaveBeenCalledWith([original]);
    expect(current).toBeNull();
    expect((await DELETE()).status).toBe(200);
    expect(remove).toHaveBeenCalledTimes(1);
  });

  it('keeps the old object when a removal write is uncertain', async () => {
    write.mockResolvedValueOnce({ error: { message: 'failed' } });
    expect((await DELETE()).status).toBe(503);
    expect(remove).not.toHaveBeenCalled();
    expect(current).toBe(original);
  });

  it('keeps both candidates when an upload write is uncertain', async () => {
    write.mockRejectedValueOnce(new Error('unknown write result'));
    const response = await POST(imageRequest());
    expect(response.status).toBe(503);
    expect((await response.json()).cleanupPending).toBe(true);
    expect(remove).not.toHaveBeenCalled();
    expect(current).toBe(original);
  });

  it('cleans up a losing concurrent upload without touching the winner', async () => {
    // Hold the first upload until both requests have read the same profile.
    let release!: () => void;
    const bothStaged = new Promise<void>((resolve) => {
      release = resolve;
    });
    upload
      .mockImplementationOnce(async () => {
        await bothStaged;
        return { error: null };
      })
      .mockImplementationOnce(async () => {
        release();
        return { error: null };
      });
    const results = await Promise.all([
      POST(imageRequest()),
      POST(imageRequest()),
    ]);
    expect(results.map((response) => response.status).sort()).toEqual([
      200, 409,
    ]);
    expect(current).not.toBe(original);
    expect(current).not.toBeNull();
    const removed = remove.mock.calls.flatMap(([paths]) => paths);
    expect(removed).toContain(original);
    expect(removed).not.toContain(current);
    expect(removed).toHaveLength(2);
  });

  it('does not delete an avatar published by a concurrent upload', async () => {
    const winner = userId + '/33333333-3333-4333-8333-333333333333.png';
    write.mockImplementationOnce(async () => {
      current = winner;
      return { data: null, error: null };
    });
    expect((await DELETE()).status).toBe(409);
    expect(current).toBe(winner);
    expect(remove).not.toHaveBeenCalled();
  });

  it('reports bounded cleanup failure without restoring an invalid pointer', async () => {
    remove.mockResolvedValue({ error: { message: 'storage unavailable' } });
    const response = await DELETE();
    expect(response.status).toBe(200);
    expect((await response.json()).cleanupPending).toBe(true);
    expect(current).toBeNull();
    expect(remove).toHaveBeenCalledTimes(2);
  });

  it('does not remove a path outside the authenticated user folder', async () => {
    current = 'other-user/22222222-2222-4222-8222-222222222222.png';
    const response = await DELETE();
    expect(response.status).toBe(200);
    expect((await response.json()).cleanupPending).toBe(true);
    expect(remove).not.toHaveBeenCalled();
  });
});
