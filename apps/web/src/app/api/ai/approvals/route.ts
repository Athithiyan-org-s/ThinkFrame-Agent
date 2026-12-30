import { createSupabaseServerClient } from '@/server/supabase/server';
import { privateCoreOrigin } from '@/server/python-core';
import { configuredSameOrigin } from '@/server/request-origin';
import { boundedText } from '@/server/ai/python-offline';
import { approvalsAvailable } from '@/server/ai/python-approvals';
import { approvalCommand, approval, approvalHistory } from '@/lib/approvals';

function fail(status: number) {
  return Response.json(
    { error: 'Approval not confirmed. Refresh before another action.' },
    {
      status: [400, 401, 403, 404, 409, 413, 422, 429, 502, 503].includes(
        status,
      )
        ? status
        : 503,
      headers: { 'Cache-Control': 'no-store' },
    },
  );
}
export async function POST(request: Request) {
  if (!approvalsAvailable()) return fail(404);
  if (!configuredSameOrigin(request, process.env.NEXT_PUBLIC_APP_URL))
    return fail(403);
  if (
    request.headers
      .get('content-type')
      ?.split(';', 1)[0]
      .trim()
      .toLowerCase() !== 'application/json'
  )
    return fail(400);
  let command;
  try {
    command = approvalCommand.parse(
      JSON.parse(await boundedText(request, 8192)),
    );
  } catch {
    return fail(400);
  }
  try {
    const supabase = await createSupabaseServerClient();
    const {
      data: { user },
      error,
    } = await supabase.auth.getUser();
    if (error || !user?.email_confirmed_at) return fail(401);
    const {
      data: { session },
      error: sessionError,
    } = await supabase.auth.getSession();
    if (sessionError || !session || session.user.id !== user.id)
      return fail(401);
    const response = await fetch(
      new URL(
        '/v1/approvals',
        privateCoreOrigin(process.env.PYTHON_CORE_URL ?? ''),
      ),
      {
        method: 'POST',
        headers: {
          Authorization: 'Bearer ' + session.access_token,
          'Content-Type': 'application/json',
        },
        body: JSON.stringify(command),
        cache: 'no-store',
        redirect: 'error',
        signal: AbortSignal.any([request.signal, AbortSignal.timeout(15000)]),
      },
    );
    if (!response.ok) {
      await response.body?.cancel();
      return fail(response.status);
    }
    if (response.status !== 200) return fail(502);
    const raw: unknown = JSON.parse(await boundedText(response, 256 * 1024));
    let data: unknown;
    if (command.operation === 'list') {
      const rows = approvalHistory.parse(raw);
      if (
        rows.some(
          (a) => a.workspace_id !== command.workspace_id.toLowerCase(),
        ) ||
        new Set(rows.map((a) => a.id)).size !== rows.length
      )
        return fail(502);
      data = rows;
    } else {
      const row = approval.parse(raw);
      if (
        row.workspace_id !== command.workspace_id.toLowerCase() ||
        row.id !== command.id.toLowerCase()
      )
        return fail(502);
      if (command.operation === 'request') {
        if (
          row.requester_id !== user.id ||
          row.document_id !== command.document_id.toLowerCase()
        )
          return fail(502);
      } else if (
        row.content_digest !== command.content_digest ||
        (command.operation === 'approve' || command.operation === 'reject'
          ? row.reviewer_id !== user.id || row.requester_id === user.id
          : row.requester_id !== user.id)
      )
        return fail(502);
      data = row;
    }
    return Response.json(
      { data },
      { headers: { 'Cache-Control': 'no-store' } },
    );
  } catch {
    return fail(503);
  }
}
