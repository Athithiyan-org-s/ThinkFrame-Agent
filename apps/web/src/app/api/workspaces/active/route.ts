import { readMutationBody } from '@/server/python-json';
import { cookies } from 'next/headers';
import { NextResponse } from 'next/server';
import { pythonActiveWorkspace } from '@/server/workspaces/python-active-workspace';
import { createSupabaseServerClient } from '@/server/supabase/server';

export async function GET() {
  const supabase = await createSupabaseServerClient();
  const {
    data: { user },
  } = await supabase.auth.getUser();
  if (!user)
    return NextResponse.json({ error: 'Unauthorized' }, { status: 401 });
  const cookieStore = await cookies();
  const requested = cookieStore.get('active-workspace')?.value;
  const python = await pythonActiveWorkspace(
    supabase,
    user.id,
    requested ?? null,
    'resolve',
  );
  if (python) {
    if (python.status !== 200)
      return NextResponse.json(
        {
          error:
            python.status === 401
              ? 'Unauthorized'
              : 'Active workspace unavailable',
        },
        { status: python.status, headers: { 'Cache-Control': 'no-store' } },
      );
    return NextResponse.json(
      { activeWorkspaceId: python.activeWorkspaceId },
      { headers: { 'Cache-Control': 'no-store' } },
    );
  }
  if (requested) {
    const { data: valid } = await supabase
      .from('workspace_members')
      .select('workspace_id')
      .eq('workspace_id', requested)
      .eq('user_id', user.id)
      .eq('status', 'active')
      .maybeSingle();
    if (valid)
      return NextResponse.json({ activeWorkspaceId: valid.workspace_id });
  }
  const { data: membership } = await supabase
    .from('workspace_members')
    .select('workspace_id')
    .eq('user_id', user.id)
    .eq('status', 'active')
    .order('joined_at', { ascending: true })
    .limit(1)
    .maybeSingle();
  return NextResponse.json({
    activeWorkspaceId: membership?.workspace_id || null,
  });
}

export async function POST(request: Request) {
  const supabase = await createSupabaseServerClient();
  const {
    data: { user },
  } = await supabase.auth.getUser();
  if (!user)
    return NextResponse.json({ error: 'Unauthorized' }, { status: 401 });
  const parsedBody = await readMutationBody(request);
  if (!parsedBody.ok) return parsedBody.response;
  const body = parsedBody.body;
  if (typeof body?.workspaceId !== 'string')
    return NextResponse.json(
      { error: 'Workspace id required' },
      { status: 400 },
    );
  const python = await pythonActiveWorkspace(
    supabase,
    user.id,
    body.workspaceId,
    'select',
  );
  let selected: string;
  if (python) {
    if (python.status !== 200 || !python.activeWorkspaceId) {
      const status = python.status === 200 ? 503 : python.status;
      return NextResponse.json(
        {
          error:
            status === 401
              ? 'Unauthorized'
              : status === 403
                ? 'Access denied'
                : 'Active workspace unavailable',
        },
        { status, headers: { 'Cache-Control': 'no-store' } },
      );
    }
    selected = python.activeWorkspaceId;
  } else {
    const { data } = await supabase
      .from('workspace_members')
      .select('workspace_id')
      .eq('workspace_id', body.workspaceId)
      .eq('user_id', user.id)
      .eq('status', 'active')
      .maybeSingle();
    if (!data)
      return NextResponse.json({ error: 'Access denied' }, { status: 403 });
    selected = data.workspace_id;
  }
  const response = NextResponse.json(
    { activeWorkspaceId: selected },
    { headers: { 'Cache-Control': 'no-store' } },
  );
  response.cookies.set('active-workspace', selected, {
    httpOnly: true,
    secure: process.env.NODE_ENV === 'production',
    sameSite: 'lax',
    path: '/',
    maxAge: 2592000,
  });
  return response;
}
