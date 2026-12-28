import { pythonPrimary, pythonUnavailable } from '@/server/python-primary';
import { NextResponse } from 'next/server';
import { readMutationBody } from '@/server/python-json';
import {
  createPythonOrganization,
  readPythonWorkspaces,
} from '@/server/python-core';
import { createSupabaseServerClient } from '@/server/supabase/server';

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
    } = await supabase.auth.getSession();
    if (!session || session.user.id !== user.id)
      return NextResponse.json({ error: 'Unauthorized' }, { status: 401 });
    return readPythonWorkspaces(coreUrl, session.access_token);
  }
  if (pythonPrimary()) return pythonUnavailable();
  const { data: memberships, error: membershipError } = await supabase
    .from('workspace_members')
    .select('workspace_id,role,status')
    .eq('user_id', user.id)
    .eq('status', 'active');
  if (membershipError) {
    return NextResponse.json(
      { error: 'Could not load memberships' },
      { status: 500 },
    );
  }
  const ids = (memberships || []).map((membership) => membership.workspace_id);
  const { data: workspaces, error: workspaceError } = ids.length
    ? await supabase
        .from('workspaces')
        .select('id,name,kind,organization_id,created_at')
        .in('id', ids)
    : { data: [], error: null };
  if (workspaceError) {
    return NextResponse.json(
      { error: 'Could not load workspaces' },
      { status: 500 },
    );
  }
  const rows = (memberships || []).map((membership) => ({
    ...membership,
    workspaces:
      (workspaces || []).find(
        (workspace) => workspace.id === membership.workspace_id,
      ) || null,
  }));
  return NextResponse.json({ workspaces: rows });
}

export async function POST(request: Request) {
  const supabase = await createSupabaseServerClient();
  const {
    data: { user },
  } = await supabase.auth.getUser();
  if (!user)
    return NextResponse.json({ error: 'Unauthorized' }, { status: 401 });
  const coreUrl = process.env.PYTHON_CORE_URL;
  if (coreUrl && process.env.PYTHON_CORE_WRITES_ENABLED === 'true') {
    const {
      data: { session },
      error,
    } = await supabase.auth.getSession();
    if (error || !session || session.user.id !== user.id)
      return NextResponse.json({ error: 'Unauthorized' }, { status: 401 });
    const input = await readMutationBody(request);
    if (!input.ok) return input.response;
    return createPythonOrganization(coreUrl, session.access_token, input.body);
  }
  if (pythonPrimary()) return pythonUnavailable();
  const parsedBody = await readMutationBody(request);
  if (!parsedBody.ok) return parsedBody.response;
  const body = parsedBody.body;
  if (
    !body ||
    typeof body.name !== 'string' ||
    typeof body.slug !== 'string' ||
    typeof body.workspaceName !== 'string'
  ) {
    return NextResponse.json({ error: 'Invalid input' }, { status: 400 });
  }
  const { data, error } = await supabase.rpc('create_organization_workspace', {
    p_organization_name: body.name,
    p_slug: body.slug.toLowerCase(),
    p_workspace_name: body.workspaceName,
  });
  if (error) {
    return NextResponse.json(
      {
        error:
          error.code === '23505'
            ? 'Slug already exists.'
            : 'Organization creation failed.',
      },
      { status: 400 },
    );
  }
  return NextResponse.json({ workspaceId: data }, { status: 201 });
}
