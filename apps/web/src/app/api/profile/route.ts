import { pythonPrimary, pythonUnavailable } from '@/server/python-primary';
import type { Json } from '@ai-platform/db/types';
import { NextResponse } from 'next/server';
import { readMutationBody } from '@/server/python-json';
import { readPythonProfile, updatePythonProfile } from '@/server/python-core';
import { createSupabaseServerClient } from '@/server/supabase/server';
export async function GET() {
  const s = await createSupabaseServerClient();
  const {
    data: { user },
  } = await s.auth.getUser();
  if (!user)
    return NextResponse.json({ error: 'Unauthorized' }, { status: 401 });
  const coreUrl = process.env.PYTHON_CORE_URL;
  if (coreUrl) {
    const {
      data: { session },
    } = await s.auth.getSession();
    if (!session || session.user.id !== user.id)
      return NextResponse.json({ error: 'Unauthorized' }, { status: 401 });
    return readPythonProfile(coreUrl, user.id, session.access_token);
  }
  if (pythonPrimary()) return pythonUnavailable();
  const { data, error } = await s
    .from('profiles')
    .select('user_id,display_name,avatar_path,preferences,updated_at')
    .eq('user_id', user.id)
    .maybeSingle();
  if (error)
    return NextResponse.json(
      { error: 'Profile fetch failed' },
      { status: 500 },
    );
  return NextResponse.json({ profile: data });
}
export async function PATCH(request: Request) {
  const s = await createSupabaseServerClient();
  const {
    data: { user },
  } = await s.auth.getUser();
  if (!user)
    return NextResponse.json({ error: 'Unauthorized' }, { status: 401 });
  const coreUrl = process.env.PYTHON_CORE_URL;
  if (coreUrl && process.env.PYTHON_CORE_WRITES_ENABLED === 'true') {
    const {
      data: { session },
      error,
    } = await s.auth.getSession();
    if (error || !session || session.user.id !== user.id)
      return NextResponse.json({ error: 'Unauthorized' }, { status: 401 });
    const input = await readMutationBody(request);
    if (!input.ok) return input.response;
    return updatePythonProfile(
      coreUrl,
      user.id,
      session.access_token,
      input.body,
    );
  }
  if (pythonPrimary()) return pythonUnavailable();
  const parsedBody = await readMutationBody(request);
  if (!parsedBody.ok) return parsedBody.response;
  const b = parsedBody.body;
  if (!b || typeof b !== 'object')
    return NextResponse.json({ error: 'Invalid body' }, { status: 400 });
  const patch: { display_name?: string; preferences?: NonNullable<Json> } = {};
  if ('display_name' in b) {
    if (
      typeof b.display_name !== 'string' ||
      !b.display_name.trim() ||
      b.display_name.length > 120
    )
      return NextResponse.json(
        { error: 'Display name must be 1–120 characters.' },
        { status: 400 },
      );
    patch.display_name = b.display_name.trim();
  }
  if ('preferences' in b) {
    if (
      !b.preferences ||
      typeof b.preferences !== 'object' ||
      Array.isArray(b.preferences)
    )
      return NextResponse.json(
        { error: 'Preferences must be an object.' },
        { status: 400 },
      );
    patch.preferences = b.preferences as NonNullable<Json>;
  }
  if (!Object.keys(patch).length)
    return NextResponse.json({ error: 'No editable fields.' }, { status: 400 });
  const { data, error } = await s
    .from('profiles')
    .update(patch)
    .eq('user_id', user.id)
    .select()
    .single();
  if (error)
    return NextResponse.json(
      { error: 'Profile update failed' },
      { status: 400 },
    );
  return NextResponse.json({ profile: data });
}
