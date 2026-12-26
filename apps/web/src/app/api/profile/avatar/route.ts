import { pythonPrimary, pythonUnavailable } from '@/server/python-primary';
import { NextResponse } from 'next/server';
import { getAvatarFormat } from '@/server/avatar-image';
import {
  mutatePythonAvatar,
  readPythonAvatar,
  readAvatarMultipart,
} from '@/server/python-avatar';
import { createSupabaseServerClient } from '@/server/supabase/server';

type Client = Awaited<ReturnType<typeof createSupabaseServerClient>>;

function ownsGeneratedPath(userId: string, path: string) {
  const prefix = userId + '/';
  return (
    path.startsWith(prefix) &&
    /^[0-9a-f-]{36}\.(png|jpg|webp)$/i.test(path.slice(prefix.length))
  );
}

async function readAvatar(client: Client, userId: string) {
  try {
    const { data, error } = await client
      .from('profiles')
      .select('avatar_path')
      .eq('user_id', userId)
      .maybeSingle();
    return error || !data ? null : data;
  } catch {
    return null;
  }
}

async function compareAndSetAvatar(
  client: Client,
  userId: string,
  previous: string | null,
  next: string | null,
) {
  try {
    const query = client
      .from('profiles')
      .update({ avatar_path: next })
      .eq('user_id', userId);
    const conditional =
      previous === null
        ? query.is('avatar_path', null)
        : query.eq('avatar_path', previous);
    const { data, error } = await conditional
      .select('avatar_path')
      .maybeSingle();
    if (error) return 'unknown';
    return data ? 'updated' : 'conflict';
  } catch {
    return 'unknown';
  }
}

// App-generated object names are immutable and never republished by this API.
// Only remove a detached object after a confirmed profile transition, or a
// fresh staged object after a confirmed losing compare-and-set.
async function removeDetachedAvatar(
  client: Client,
  userId: string,
  path: string | null,
) {
  if (!path) return true;
  if (!ownsGeneratedPath(userId, path)) return false;
  try {
    const { data, error } = await client.rpc('retire_profile_avatar', {
      p_path: path,
    });
    if (error || data !== true) return false;
  } catch {
    return false;
  }
  for (let attempt = 0; attempt < 2; attempt += 1) {
    try {
      const { error } = await client.storage
        .from('profile-avatars')
        .remove([path]);
      if (!error) {
        const completed = await client.rpc(
          'finish_own_profile_avatar_cleanup',
          { p_path: path },
        );
        if (!completed.error && completed.data === true) return true;
      }
    } catch {
      // Do not expose storage errors or object names.
    }
  }
  console.warn('Detached avatar cleanup could not be confirmed.');
  return false;
}

function unavailable() {
  return NextResponse.json(
    { error: 'Profile unavailable. Refresh and try again.' },
    { status: 503 },
  );
}

function conflict(cleanupPending = false) {
  return NextResponse.json(
    {
      error: 'Avatar changed in another session. Refresh before retrying.',
      cleanupPending,
    },
    { status: 409 },
  );
}

function uncertain() {
  return NextResponse.json(
    {
      error: 'Avatar update could not be confirmed. Refresh before retrying.',
      cleanupPending: true,
    },
    { status: 503 },
  );
}

export async function GET() {
  const supabase = await createSupabaseServerClient();
  const {
    data: { user },
  } = await supabase.auth.getUser();
  if (!user)
    return NextResponse.json({ error: 'Unauthorized' }, { status: 401 });
  const coreUrl = process.env.PYTHON_CORE_URL;
  if (coreUrl) {
    const {
      data: { session },
      error,
    } = await supabase.auth.getSession();
    if (error || !session || session.user.id !== user.id)
      return NextResponse.json({ error: 'Unauthorized' }, { status: 401 });
    return readPythonAvatar(
      coreUrl,
      process.env.NEXT_PUBLIC_SUPABASE_URL ?? '',
      user.id,
      session.access_token,
    );
  }
  if (pythonPrimary()) return pythonUnavailable();
  const profile = await readAvatar(supabase, user.id);
  if (!profile) return unavailable();
  if (!profile.avatar_path) return NextResponse.json({ signedUrl: null });
  const { data, error } = await supabase.storage
    .from('profile-avatars')
    .createSignedUrl(profile.avatar_path, 3600);
  if (error)
    return NextResponse.json({ error: 'Avatar unavailable' }, { status: 400 });
  return NextResponse.json({ signedUrl: data.signedUrl });
}

export async function POST(request: Request) {
  const supabase = await createSupabaseServerClient();
  const {
    data: { user },
  } = await supabase.auth.getUser();
  if (!user)
    return NextResponse.json({ error: 'Unauthorized' }, { status: 401 });
  const pythonEnabled =
    process.env.PYTHON_CORE_WRITES_ENABLED === 'true' &&
    process.env.PYTHON_AVATAR_MUTATIONS_ENABLED === 'true';
  if (pythonPrimary() && !pythonEnabled) return pythonUnavailable();
  const form = pythonEnabled
    ? await readAvatarMultipart(request)
    : await request.formData().catch(() => null);
  const file = form?.get('avatar');
  if (!(file instanceof File))
    return NextResponse.json({ error: 'File required' }, { status: 400 });
  if (file.size > 2_097_152) {
    return NextResponse.json(
      { error: 'PNG/JPEG/WebP up to 2 MB only' },
      { status: 400 },
    );
  }
  if (pythonEnabled) {
    const coreUrl = process.env.PYTHON_CORE_URL;
    if (!coreUrl) return unavailable();
    const {
      data: { session },
    } = await supabase.auth.getSession();
    if (!session || session.user.id !== user.id)
      return NextResponse.json({ error: 'Unauthorized' }, { status: 401 });
    return mutatePythonAvatar(
      coreUrl,
      user.id,
      session.access_token,
      'POST',
      new Uint8Array(await file.arrayBuffer()),
    );
  }
  if (pythonPrimary()) return pythonUnavailable();
  // The compatibility branch owns its legacy image validation only.
  const format = getAvatarFormat(new Uint8Array(await file.arrayBuffer()));
  if (!format)
    return NextResponse.json(
      { error: 'PNG/JPEG/WebP up to 2 MB only' },
      { status: 400 },
    );
  const previous = await readAvatar(supabase, user.id);
  if (!previous) return unavailable();

  const path = `${user.id}/${crypto.randomUUID()}.${format.extension}`;
  try {
    const reservation = await supabase.rpc('reserve_profile_avatar', {
      p_path: path,
    });
    if (reservation.error || reservation.data !== true) return unavailable();
  } catch {
    return unavailable();
  }

  let uploaded = false;
  try {
    const { error } = await supabase.storage
      .from('profile-avatars')
      .upload(path, file, { contentType: format.contentType, upsert: false });
    uploaded = !error;
  } catch {
    // An uncertain upload is tracked before the Storage request starts.
  }
  if (!uploaded) {
    const cleaned = await removeDetachedAvatar(supabase, user.id, path);
    return NextResponse.json(
      { error: 'Upload failed', cleanupPending: !cleaned },
      { status: 400 },
    );
  }

  const result = await compareAndSetAvatar(
    supabase,
    user.id,
    previous.avatar_path,
    path,
  );
  // The write might have committed despite a transport error. Never remove
  // either candidate when the resulting profile pointer is uncertain.
  if (result === 'unknown') return uncertain();
  if (result === 'conflict') {
    const cleaned = await removeDetachedAvatar(supabase, user.id, path);
    return conflict(!cleaned);
  }
  const cleaned = await removeDetachedAvatar(
    supabase,
    user.id,
    previous.avatar_path,
  );
  return NextResponse.json({ avatarPath: path, cleanupPending: !cleaned });
}

export async function DELETE() {
  const supabase = await createSupabaseServerClient();
  const {
    data: { user },
  } = await supabase.auth.getUser();
  if (!user)
    return NextResponse.json({ error: 'Unauthorized' }, { status: 401 });
  const pythonEnabled =
    process.env.PYTHON_CORE_WRITES_ENABLED === 'true' &&
    process.env.PYTHON_AVATAR_MUTATIONS_ENABLED === 'true';
  if (pythonEnabled) {
    const coreUrl = process.env.PYTHON_CORE_URL;
    if (!coreUrl) return unavailable();
    const {
      data: { session },
    } = await supabase.auth.getSession();
    if (!session || session.user.id !== user.id)
      return NextResponse.json({ error: 'Unauthorized' }, { status: 401 });
    return mutatePythonAvatar(coreUrl, user.id, session.access_token, 'DELETE');
  }
  if (pythonPrimary()) return pythonUnavailable();
  const profile = await readAvatar(supabase, user.id);
  if (!profile) return unavailable();
  if (!profile.avatar_path) return NextResponse.json({ ok: true });

  // Detach the pointer before deleting an object; a failed database update
  // must never leave the existing profile pointing at a deleted object.
  const result = await compareAndSetAvatar(
    supabase,
    user.id,
    profile.avatar_path,
    null,
  );
  if (result === 'unknown') return uncertain();
  if (result === 'conflict') return conflict();
  const cleaned = await removeDetachedAvatar(
    supabase,
    user.id,
    profile.avatar_path,
  );
  return NextResponse.json({ ok: true, cleanupPending: !cleaned });
}
