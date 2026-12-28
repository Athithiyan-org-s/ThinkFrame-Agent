import { createSupabaseServerClient } from '@/server/supabase/server';
import { configuredSameOrigin } from '@/server/request-origin';
import { boundedText } from '@/server/ai/python-offline';
import { privateCoreOrigin } from '@/server/python-core';

const headers = { 'Cache-Control': 'no-store' };
const unavailable = (status: number) =>
  Response.json({ error: 'Local routing unavailable' }, { status, headers });

export async function POST(request: Request) {
  if (!configuredSameOrigin(request, process.env.NEXT_PUBLIC_APP_URL)) return unavailable(403);
  if (request.headers.get('content-type')?.split(';')[0]?.trim() !== 'application/json')
    return unavailable(400);
  try {
    const body = await boundedText(request, 1024);
    const command = JSON.parse(body);
    if (typeof command?.workspace_id !== 'string' ||
        !/^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/i.test(command.workspace_id))
      return unavailable(400);
    if (typeof command.objective_id !== 'string' || command.objective_id.length !== 36)
      return unavailable(400);
    const operation = command.operation ?? 'preview';
    if (!['preview', 'dispatch', 'prepare', 'transition', 'cancel_switch', 'read', 'cancel', 'history', 'releases'].includes(operation)) return unavailable(400);
    const isRun = operation === 'read' || operation === 'cancel' || operation === 'history' || operation === 'releases';
    const digest = (value: unknown) => typeof value === 'string' && /^[a-f0-9]{64}$/.test(value);
    if (['prepare', 'dispatch'].includes(operation) && (command.confirmed !== true || !digest(command.route_token) ||
        !Number.isSafeInteger(command.objective_version) || command.objective_version < 1))
      return unavailable(400);
    const switching = operation === 'transition' || operation === 'cancel_switch';
    if (operation === 'cancel_switch' && command.confirmed !== true) return unavailable(400);
    if (switching && !digest(command.transition_id)) return unavailable(400);
    if (isRun && (typeof command.id !== 'string' || command.id.length !== 36)) return unavailable(400);
    const supabase = await createSupabaseServerClient();
    const { data: { user }, error } = await supabase.auth.getUser();
    if (error || !user?.email_confirmed_at) return unavailable(401);
    const { data: { session }, error: sessionError } = await supabase.auth.getSession();
    if (sessionError || session?.user.id !== user.id) return unavailable(401);

    const target = switching ? '/v1/autonomous/model-transition' : operation === 'prepare' ? '/v1/autonomous/model-prepare' : operation === 'history' ? '/v1/autonomous/model-history' : operation === 'releases' ? '/v1/autonomous/model-releases' : isRun ? '/v1/local/runs' : operation === 'dispatch'
      ? '/v1/autonomous/model-dispatch' : '/v1/autonomous/model-route';
    const response = await fetch(new URL(target,
      privateCoreOrigin(process.env.PYTHON_CORE_URL ?? '')), {
      method: 'POST', redirect: 'error', cache: 'no-store',
      signal: AbortSignal.any([request.signal, AbortSignal.timeout(25000)]),
      headers: { Authorization: 'Bearer ' + session.access_token, 'Content-Type': 'application/json' },
      body: JSON.stringify(isRun
        ? { ...(['history', 'releases'].includes(operation) ? {} : { operation }), id: command.id, workspace_id: command.workspace_id }
        : { workspace_id: command.workspace_id, objective_id: command.objective_id,
            ...(switching ? { transition_id: command.transition_id, cancel: operation === 'cancel_switch' } : {}),
            ...(['prepare', 'dispatch'].includes(operation) ? { confirmed: true, objective_version: command.objective_version,
              route_token: command.route_token } : {}) }),
    });
    if (!response.ok) {
      await response.body?.cancel();
      return unavailable([401, 403, 404, 409, 429].includes(response.status) ? response.status : 503);
    }
    const data = JSON.parse(await boundedText(response, isRun ? 512 * 1024 : 4096));
    if (operation === 'prepare') {
      if (data?.state !== 'requested' || !digest(data.transition_id)) return unavailable(502);
      return Response.json({ state: 'requested', transition_id: data.transition_id }, { headers });
    }
    if (operation === 'cancel_switch') {
      if (data?.state !== 'cancellation_requested') return unavailable(409);
      return Response.json({ state: data.state }, { headers });
    }
    if (operation === 'transition') {
      if (!['requested', 'draining', 'loading', 'ready', 'failed', 'restored', 'superseded'].includes(data?.state))
        return unavailable(502);
      return Response.json({ state: data.state }, { headers });
    }
    if (operation === 'history') {
      if (data?.run_id !== command.id || typeof data.context_bound !== 'boolean' || !Array.isArray(data.attempts) ||
          data.attempts.length > 3) return unavailable(502);
      let previous = 4;
      const attempts = data.attempts.map((row: Record<string, unknown>) => {
        if (typeof row.attempt !== 'number' || !Number.isInteger(row.attempt) || row.attempt < 1 || row.attempt >= previous || typeof row.expired !== 'boolean' ||
            (row.published !== null && (typeof row.published !== 'string' || !Number.isFinite(Date.parse(row.published))))) throw Error();
        previous = row.attempt;
        return { attempt: Number(row.attempt), expired: row.expired, published: row.published !== null };
      });
      return Response.json({ bound: data.context_bound, attempts }, { headers });
    }
    if (operation === 'releases') {
      if (!Number.isSafeInteger(command.objective_version) || command.objective_version < 1 ||
          command.objective_version > 16 || !Array.isArray(data) || data.length > 32 ||
          data.some(row => row?.job_id !== command.id || row.objective_version !== command.objective_version ||
          row.objective_id !== command.objective_id || row.reservation_released !== true ||
          !Number.isSafeInteger(row.attempt) || row.attempt < 1 || row.attempt > 5 || !['cpu', 'cuda'].includes(row.device) ||
          typeof row.release_reason !== 'string' || !Number.isFinite(Date.parse(row.released_at))))
        return unavailable(502);
      return Response.json(data.map(row => ({
        attempt: row.attempt, device: row.device, released: row.released_at, reason: row.release_reason,
      })), { headers });
    }
    if (operation === 'cancel') {
      if (typeof data.status !== 'string') return unavailable(502);
      return Response.json({ status: data.status }, { headers });
    }
    if (isRun || operation === 'dispatch') {
      if (typeof data.id !== 'string' || data.id.length !== 36 ||
          !['queued', 'running', 'succeeded', 'cancelled', 'failed', 'reconciliation_required'].includes(data.state))
        return unavailable(502);
      if (isRun && (data.id !== command.id || data.workspace_id !== command.workspace_id ||
          data.actor_id !== user.id || (data.state === 'succeeded' && typeof data.result?.text !== 'string')))
        return unavailable(502);
      return Response.json({ id: data.id, state: data.state,
        cancel_requested: data.cancel_requested === true,
        text: isRun && data.state === 'succeeded' ? data.result.text : undefined }, { headers });
    }
    const { engine, device, input_tokens, output_reserved, context_limit, capacity_reserved,
      objective_version, route_token } = data;
    if (!digest(route_token) || !Number.isSafeInteger(objective_version) || objective_version < 1)
      return unavailable(502);
    if (capacity_reserved !== false || typeof engine !== 'string' ||
        !['cpu', 'cuda'].includes(device) ||
        ![input_tokens, output_reserved, context_limit].every(n => Number.isSafeInteger(n) && n > 0)
        || input_tokens + output_reserved > context_limit) return unavailable(502);
    return Response.json({ engine, device, input_tokens, output_reserved, context_limit, route_token, objective_version,
      active_model: typeof data.active_model === 'string' ? data.active_model : undefined,
      active_revision: typeof data.active_revision === 'string' ? data.active_revision : undefined,
      suggestion: digest(data.transition_token) && typeof data.suggested_model === 'string'
        ? { name: data.suggested_model, token: data.transition_token } : undefined,
      plan_required: data.plan_required === true,
      dispatch_allowed: data.dispatch_allowed === true }, { headers });
  } catch {
    return unavailable(503);
  }
}
