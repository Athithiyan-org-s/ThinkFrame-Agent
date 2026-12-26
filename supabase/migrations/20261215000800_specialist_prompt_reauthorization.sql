-- Non-consuming specialist lease checks over the existing exact prompt ledger.
-- Depends on 20261214061000 after its history-aware offline delimiter repair.
-- Preserve the one-use preflight/dispatch and fenced settlement implementation.
begin;

alter function private.local_specialist_impl(text,uuid,uuid,bigint,text,uuid,jsonb)
  rename to local_specialist_before_prompt_reauthorization;
revoke all on function private.local_specialist_before_prompt_reauthorization(text,uuid,uuid,bigint,text,uuid,jsonb)
  from public,anon,authenticated,service_role;

create function private.local_specialist_impl(
  p_op text,p_worker uuid,p_id uuid,p_fence bigint,p_node text,p_claim uuid,p_data jsonb
) returns jsonb language plpgsql security definer set search_path='' as $body$
declare
  task private.local_specialist_tasks%rowtype;
  reservation private.local_prompt_reservations%rowtype;
  run private.local_ai_runs%rowtype;
  job private.durable_jobs%rowtype;
  budget private.local_prompt_budgets%rowtype;
  measurement jsonb;
  authorized jsonb;
  objective_root uuid;
begin
  if p_op is distinct from 'authorize' or p_data->>'stage' is distinct from 'recheck' then
    return private.local_specialist_before_prompt_reauthorization(
      p_op,p_worker,p_id,p_fence,p_node,p_claim,p_data);
  end if;

  if p_worker is null or p_id is null or p_fence is null or p_fence<1
    or p_node is null or p_claim is null
    or jsonb_typeof(p_data) is distinct from 'object'
    or not (p_data ?& array['stage','prompt_measurement'])
    or p_data-array['stage','prompt_measurement']<>'{}'::jsonb
    or jsonb_typeof(p_data->'prompt_measurement') is distinct from 'object' then
    raise exception 'Exact specialist lease evidence required' using errcode='22023';
  end if;
  measurement:=p_data->'prompt_measurement';

  -- This retained helper is the non-consuming lease/profile guard from 55000
  -- and 31000. It locks the coordinator's durable job and the started task,
  -- rechecking membership, cancellation, retention, source receipts and the
  -- currently bound model/context before any reservation is examined below.
  authorized:=private.local_specialist_before_prompt_reservation(
    'authorize',p_worker,p_id,p_fence,p_node,p_claim,p_data);
  if authorized is distinct from '{"authorized":true}'::jsonb then
    raise exception 'Specialist lease unavailable' using errcode='42501';
  end if;

  select * into strict task from private.local_specialist_tasks
    where root=p_id and node=p_node for update;
  select * into strict reservation from private.local_prompt_reservations
    where run_id=p_id and node=p_node for update;
  select * into strict job from private.durable_jobs where id=p_id;
  select * into strict run from private.local_ai_runs where id=p_id;
  objective_root:=coalesce((run.context_binding->>'root')::uuid,
    (select leg.root_id from private.route_legs leg where leg.id=p_id),p_id);
  select * into strict budget from private.local_prompt_budgets
    where root_id=reservation.root_id;

  if task.state is distinct from 'running' or task.worker is distinct from p_worker
    or task.claim is distinct from p_claim or task.fence is distinct from p_fence
    or task.expires_at<=clock_timestamp() or task.request is null
    or task.revision is distinct from run.objective_checkpoint_version
    or (run.objective_checkpoint->'started' ? p_node) is not true
    or job.worker_id is distinct from task.coordinator or job.fence is distinct from task.fence
    or run.model_route->>'mode' is distinct from 'registered'
    or run.model_route is distinct from measurement->'route'
    or run.context_binding->'profile' is distinct from measurement->'profile'
    or task.prompt_measurement is distinct from measurement
    or (task.request->>'workspace_id') is distinct from job.workspace_id::text
    or (task.request->>'max_output_tokens')::integer is distinct from reservation.output_tokens
    or reservation.root_id is distinct from objective_root
    or (budget.workspace_id,budget.actor_id) is distinct from (job.workspace_id,job.actor_id)
    or reservation.worker_id is distinct from task.coordinator or reservation.fence is distinct from task.fence
    or reservation.prompt_digest is distinct from measurement->>'prompt_digest'
    or reservation.route is distinct from measurement->'route'
    or reservation.profile is distinct from measurement->'profile'
    or reservation.input_tokens is distinct from (measurement->>'input_tokens')::integer
    or reservation.output_tokens is distinct from (measurement->>'output_reserved')::integer
    or reservation.specialist_worker is distinct from p_worker
    or reservation.specialist_claim is distinct from p_claim
    or reservation.specialist_fence is distinct from p_fence
    or reservation.dispatch_state not in ('preflight','dispatched')
    or (reservation.dispatch_state='preflight' and reservation.dispatch_started_at is not null)
    or (reservation.dispatch_state='dispatched' and reservation.dispatch_started_at is null)
    or reservation.settled_at is not null or reservation.actual_output_tokens is not null then
    raise exception 'Specialist lease or exact prompt reservation changed' using errcode='42501';
  end if;

  -- No UPDATE, INSERT, renewed lease or dispatch receipt: repeated checks leave
  -- the original capacity charge, effect marker and one-use ownership intact.
  return jsonb_build_object('authorized',true,'stage','recheck',
    'prompt_digest',reservation.prompt_digest);
end
$body$;

revoke all on function private.local_specialist_impl(text,uuid,uuid,bigint,text,uuid,jsonb)
  from public,anon,authenticated,service_role;
grant execute on function private.local_specialist_impl(text,uuid,uuid,bigint,text,uuid,jsonb)
  to service_role;

create or replace function public.local_specialist(
  p_op text,p_worker uuid,p_id uuid default null,p_fence bigint default null,
  p_node text default null,p_claim uuid default null,p_data jsonb default null
) returns jsonb language sql security invoker set search_path='' as $body$
  select private.local_specialist_impl(p_op,p_worker,p_id,p_fence,p_node,p_claim,p_data)
$body$;
revoke all on function public.local_specialist(text,uuid,uuid,bigint,text,uuid,jsonb)
  from public,anon,authenticated,service_role;
grant execute on function public.local_specialist(text,uuid,uuid,bigint,text,uuid,jsonb)
  to service_role;

commit;
