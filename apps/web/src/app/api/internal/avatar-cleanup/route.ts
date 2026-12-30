import { pythonPrimary } from '@/server/python-primary';
import { createHash, timingSafeEqual } from 'node:crypto';
import { NextResponse } from 'next/server';
import { runPythonAvatarCleanup } from '@/server/python-maintenance';
import { getServerEnv } from '@/server/env.server';
import { createSupabaseAdminClient } from '@/server/supabase/admin';

export const runtime = 'nodejs';
export const dynamic = 'force-dynamic';

function authorized(header: string | null, secret: string) {
  if (!header || header.length > 1024 || secret.length < 32) return false;
  const hash = (value: string) => createHash('sha256').update(value).digest();
  return timingSafeEqual(hash(header), hash('Bearer ' + secret));
}

function response(body: object, status: number) {
  return NextResponse.json(body, {
    status,
    headers: { 'Cache-Control': 'no-store' },
  });
}

// The operator cannot supply a bucket, object path, user or cleanup scope.
// Only the database lifecycle ledger can authorize a deletion.
export async function POST(request: Request) {
  try {
    const secret = getServerEnv().AVATAR_CLEANUP_SECRET;
    if (!secret || secret.length < 32) {
      return response({ error: 'Not found' }, 404);
    }
    if (!authorized(request.headers.get('authorization'), secret)) {
      return response({ error: 'Unauthorized' }, 401);
    }

    if (process.env.PYTHON_AVATAR_CLEANUP_ENABLED === 'true') {
      return runPythonAvatarCleanup(request);
    }

    if (pythonPrimary()) return response({ error: 'Not found' }, 404);
    const client = createSupabaseAdminClient();
    const batch = await client.rpc('claim_profile_avatar_cleanup');
    if (
      batch.error ||
      !Array.isArray(batch.data) ||
      batch.data.length > 20 ||
      new Set(batch.data).size !== batch.data.length ||
      batch.data.some(
        (path) => !/^[0-9a-f-]{36}\/[0-9a-f-]{36}\.(png|jpg|webp)$/.test(path),
      )
    ) {
      return response({ error: 'Cleanup unavailable' }, 503);
    }

    let completed = 0;
    for (const path of batch.data) {
      try {
        const removal = await client.storage
          .from('profile-avatars')
          .remove([path]);
        if (removal.error) continue;
        const acknowledgement = await client.rpc(
          'finish_profile_avatar_cleanup_job',
          { p_path: path },
        );
        if (!acknowledgement.error && acknowledgement.data === true) {
          completed += 1;
        }
      } catch {
        // The durable claim remains retryable. Do not log paths or errors.
      }
    }
    return response(
      {
        claimed: batch.data.length,
        completed,
        pending: batch.data.length - completed,
      },
      200,
    );
  } catch {
    return response({ error: 'Cleanup unavailable' }, 503);
  }
}
