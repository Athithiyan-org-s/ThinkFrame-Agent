import { activityError } from '@/server/workspaces/python-activity';
import { readPythonOrganizationActivity } from '@/server/workspaces/python-organization-activity';
import { createSupabaseServerClient } from '@/server/supabase/server';

type Context = { params: Promise<{ organizationId: string }> };

export async function GET(request: Request, context: Context) {
  if (process.env.PYTHON_ORG_ACTIVITY_READS_ENABLED !== 'true')
    return activityError('Not found', 404);
  try {
    const supabase = await createSupabaseServerClient();
    const {
      data: { user },
      error: userError,
    } = await supabase.auth.getUser();
    if (userError || !user || !user.email_confirmed_at)
      return activityError('Unauthorized', 401);
    const {
      data: { session },
      error: sessionError,
    } = await supabase.auth.getSession();
    if (sessionError || !session || session.user.id !== user.id)
      return activityError('Unauthorized', 401);
    const { organizationId } = await context.params;
    return readPythonOrganizationActivity(
      process.env.PYTHON_CORE_URL ?? '',
      session.access_token,
      organizationId,
      new URL(request.url).searchParams,
    );
  } catch {
    return activityError('Activity unavailable', 503);
  }
}
