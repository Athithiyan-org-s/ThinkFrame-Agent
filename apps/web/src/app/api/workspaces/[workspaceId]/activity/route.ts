import {
  activityError,
  readPythonWorkspaceActivity,
} from '@/server/workspaces/python-activity';
import { createSupabaseServerClient } from '@/server/supabase/server';

type Context = { params: Promise<{ workspaceId: string }> };

export async function GET(request: Request, context: Context) {
  if (process.env.PYTHON_ACTIVITY_READS_ENABLED !== 'true')
    return activityError('Not found', 404);
  const supabase = await createSupabaseServerClient();
  const {
    data: { user },
  } = await supabase.auth.getUser();
  if (!user) return activityError('Unauthorized', 401);
  const {
    data: { session },
  } = await supabase.auth.getSession();
  if (!session || session.user.id !== user.id)
    return activityError('Unauthorized', 401);
  const { workspaceId } = await context.params;
  return readPythonWorkspaceActivity(
    process.env.PYTHON_CORE_URL ?? '',
    session.access_token,
    workspaceId,
    new URL(request.url).searchParams,
  );
}
