import { pythonPrimary, pythonUnavailable } from '@/server/python-primary';
import { NextResponse } from 'next/server';
import { readMutationBody } from '@/server/python-json';
import { updatePythonWorkspaceSettings } from '@/server/workspaces/python-mutations';
import { readPythonWorkspaceDetail } from '@/server/workspaces/python-reads';
import { createSupabaseServerClient } from '@/server/supabase/server';
type Context = { params: Promise<{ workspaceId: string }> };

export async function GET(_request: Request, context: Context) {
  const supabase = await createSupabaseServerClient();
  const {
    data: { user },
  } = await supabase.auth.getUser();
  if (!user)
    return NextResponse.json({ error: 'Unauthorized' }, { status: 401 });
  const { workspaceId } = await context.params;
  if (process.env.PYTHON_WORKSPACE_READS_ENABLED === 'true') {
    const {
      data: { session },
    } = await supabase.auth.getSession();
    if (!session || session.user.id !== user.id)
      return NextResponse.json({ error: 'Unauthorized' }, { status: 401 });
    return readPythonWorkspaceDetail(
      process.env.PYTHON_CORE_URL ?? '',
      session.access_token,
      workspaceId,
    );
  }
  if (pythonPrimary()) return pythonUnavailable();
  const { data: workspace, error } = await supabase
    .from('workspaces')
    .select('id,name,kind,organization_id,created_by,updated_at')
    .eq('id', workspaceId)
    .maybeSingle();
  if (error || !workspace)
    return NextResponse.json({ error: 'Workspace not found' }, { status: 404 });
  let organization = null;
  if (workspace.kind === 'organization') {
    if (!workspace.organization_id) {
      return NextResponse.json(
        { error: 'Organization not found' },
        { status: 404 },
      );
    }
    const { data, error: organizationError } = await supabase
      .from('organizations')
      .select('id,name,slug')
      .eq('id', workspace.organization_id)
      .maybeSingle();
    if (organizationError) {
      return NextResponse.json(
        { error: 'Organization settings unavailable' },
        { status: 500 },
      );
    }
    if (!data)
      return NextResponse.json(
        { error: 'Organization not found' },
        { status: 404 },
      );
    organization = data;
  }
  return NextResponse.json({ workspace, organization });
}

export async function PATCH(request: Request, context: Context) {
  const supabase = await createSupabaseServerClient();
  const {
    data: { user },
  } = await supabase.auth.getUser();
  if (!user)
    return NextResponse.json({ error: 'Unauthorized' }, { status: 401 });
  const { workspaceId } = await context.params;
  if (process.env.PYTHON_WORKSPACE_MUTATIONS_ENABLED === 'true') {
    const {
      data: { session },
      error,
    } = await supabase.auth.getSession();
    if (error || !session || session.user.id !== user.id)
      return NextResponse.json({ error: 'Unauthorized' }, { status: 401 });
    const input = await readMutationBody(request);
    if (!input.ok) return input.response;
    return updatePythonWorkspaceSettings(
      process.env.PYTHON_CORE_URL ?? '',
      session.access_token,
      workspaceId,
      input.body,
    );
  }
  if (pythonPrimary()) return pythonUnavailable();
  const parsedBody = await readMutationBody(request);
  if (!parsedBody.ok) return parsedBody.response;
  const body = parsedBody.body;
  if (!body || typeof body.workspaceName !== 'string')
    return NextResponse.json(
      { error: 'Workspace name required' },
      { status: 400 },
    );
  const { data: workspace, error: lookupError } = await supabase
    .from('workspaces')
    .select('kind')
    .eq('id', workspaceId)
    .maybeSingle();
  if (lookupError || !workspace)
    return NextResponse.json({ error: 'Workspace not found' }, { status: 404 });
  const orgName = body.organizationName;
  const slug = body.organizationSlug;
  let organization = {};
  if (workspace.kind === 'organization') {
    if (typeof orgName !== 'string' || typeof slug !== 'string') {
      return NextResponse.json(
        { error: 'Organization name and slug are required.' },
        { status: 400 },
      );
    }
    organization = {
      p_organization_name: orgName.trim(),
      p_organization_slug: slug.trim().toLowerCase(),
    };
  }
  if (
    workspace.kind === 'personal' &&
    (orgName !== undefined || slug !== undefined)
  ) {
    return NextResponse.json(
      { error: 'Personal workspaces have no organization settings.' },
      { status: 400 },
    );
  }
  const { data, error } = await supabase.rpc('update_workspace_settings', {
    p_workspace_id: workspaceId,
    p_workspace_name: body.workspaceName.trim(),
    ...organization,
  });
  if (error)
    return NextResponse.json(
      {
        error:
          error.code === '23505'
            ? 'Organization slug already exists.'
            : 'Workspace settings update denied.',
      },
      { status: 403 },
    );
  return NextResponse.json({ workspaceId: data });
}
