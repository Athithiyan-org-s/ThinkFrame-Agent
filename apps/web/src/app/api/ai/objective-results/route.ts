import { createSupabaseServerClient } from '@/server/supabase/server';
import { configuredSameOrigin } from '@/server/request-origin';
import { boundedText } from '@/server/ai/python-offline';
import { privateCoreOrigin } from '@/server/python-core';

const headers = { 'Cache-Control': 'no-store' };
const unavailable = (status: number) =>
  Response.json({ error: 'Objective results unavailable' }, { status, headers });

function validCounts(row: Record<string, unknown>, version: number) {
  const { steps_total: total, steps_succeeded: passed, steps_failed: failed, steps_skipped: skipped } = row;
  const count = (n: unknown): n is number => typeof n === 'number' && Number.isInteger(n) && n >= 0 && n <= 50;
  const { required_total: required, required_succeeded: met, objective_version: revision } = row;
  if (revision !== undefined && (!count(revision) || revision < 1 || revision > version || revision > 16)) return false;
  if ([failed, skipped, total, passed, required, met].every(n => n === undefined)) return true;
  if (!count(total) || !total || !count(passed) || passed > total) return false;
  if (required !== undefined || met !== undefined) {
    if (!revision || !count(required) || required < 1 || required > total || !count(met) ||
        met > Math.min(passed, required) || required - met > total - passed) return false;
  }
  if (failed === undefined && skipped === undefined) return true;
  return count(failed) && count(skipped) && passed + failed + skipped === total;
}

export async function POST(request: Request) {
  if (!configuredSameOrigin(request, process.env.NEXT_PUBLIC_APP_URL)) return unavailable(403);
  if (request.headers.get('content-type')?.split(';')[0]?.trim() !== 'application/json')
    return unavailable(400);
  try {
    const body = await boundedText(request, 32768);
    const command = JSON.parse(body);
    const publish = command.operation === 'publish';
    if (!Number.isSafeInteger(command.version) || command.version < 1 ||
        (publish && (!Number.isSafeInteger(command.artifact_version) || command.artifact_version < 1 ||
          typeof command.content_digest !== 'string' || !/^[a-f0-9]{64}$/.test(command.content_digest)))) return unavailable(400);
    if ((publish ? typeof command.artifact_id !== 'string' : command.operation !== 'read') || typeof command.workspace_id !== 'string' ||
        typeof command.objective_id !== 'string') return unavailable(400);
    const supabase = await createSupabaseServerClient();
    const { data: { user }, error } = await supabase.auth.getUser();
    if (error || !user?.email_confirmed_at) return unavailable(401);
    const { data: { session }, error: sessionError } = await supabase.auth.getSession();
    if (sessionError || session?.user.id !== user.id) return unavailable(401);

    const call = (payload: object) => fetch(
      new URL('/v1/aai/artifacts', privateCoreOrigin(process.env.PYTHON_CORE_URL ?? '')),
      {
        method: 'POST', body: JSON.stringify(payload), redirect: 'error', cache: 'no-store',
        signal: AbortSignal.any([request.signal, AbortSignal.timeout(25000)]),
        headers: { Authorization: 'Bearer ' + session.access_token, 'Content-Type': 'application/json' },
      },
    );
    const scope = { workspace_id: command.workspace_id, objective_id: command.objective_id, version: command.version };
    // Core re-reads the ledger and checks the exact reviewed artifact before writing.
    const response = await call(publish
      ? { ...scope, operation: 'publish', artifact_id: command.artifact_id,
          artifact_version: command.artifact_version, content_digest: command.content_digest }
      : { ...scope, operation: 'read', limit: 50 });
    if (!response.ok) {
      await response.body?.cancel();
      return unavailable([400, 401, 403, 404, 409, 413, 429].includes(response.status) ? response.status : 503);
    }
    if (publish) {
      const receipt = JSON.parse(await boundedText(response, 4096));
      if (!['PUBLISHED', 'ALREADY_PUBLISHED'].includes(receipt.outcome) ||
          receipt.artifact_id !== command.artifact_id || typeof receipt.receipt_digest !== 'string' ||
          !/^[a-f0-9]{64}$/.test(receipt.receipt_digest)) return unavailable(409);
      return Response.json({ id: receipt.artifact_id, receipt: receipt.receipt_digest }, { headers });
    }
    const value = JSON.parse(await boundedText(response, 1024 * 1024));
    if (!Array.isArray(value) || value.length > 50 || value.some(row => !row || !validCounts(row, command.version) || row.actor_id !== user.id ||
        row.workspace_id !== command.workspace_id || row.objective_id !== command.objective_id ||
        typeof row.id !== 'string' || typeof row.title !== 'string' || typeof row.plan_id !== 'string' ||
        !Number.isSafeInteger(row.version) || typeof row.content_digest !== 'string' ||
        !/^[a-f0-9]{64}$/.test(row.content_digest) || !['draft', 'published'].includes(row.status) ||
        (row.status === 'published' && !/^[a-f0-9]{64}$/.test(row.publication_receipt_digest)))) return unavailable(502);
    return Response.json(value.map(({ id, title, status, content, created_at, plan_id, version,
      objective_version, required_total, required_succeeded, content_digest, steps_total, steps_succeeded, steps_failed, steps_skipped, publication_receipt_digest }) => ({
      id, title, status, content, created_at, plan_id, version, content_digest, steps_total, steps_succeeded, steps_failed, steps_skipped,
      objective_version, required_total, required_succeeded, receipt: publication_receipt_digest,
    })), { headers });
  } catch {
    return unavailable(503);
  }
}
