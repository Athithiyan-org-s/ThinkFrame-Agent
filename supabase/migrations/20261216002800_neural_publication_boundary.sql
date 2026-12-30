-- Unit 089: close direct final-publication compatibility RPC bypasses.
-- Apply after neural_publication_ack. Retain all checkpoint publishers.
begin;

create or replace function public.publish_neural_attempt(p_id uuid,p_worker uuid,p_fence bigint,p_attempt integer,
  p_dispatch uuid,p_process_reaped boolean,p_route jsonb,p_bytes text,p_sha text,p_input text,
  p_caption_input text,p_execution_contract jsonb)
returns text language plpgsql security definer set search_path='' as $body$
declare q private.durable_jobs%rowtype; a private.neural_invocation_attempts%rowtype; result text;
begin
  if auth.role() is distinct from 'service_role' or p_process_reaped is distinct from true then
    raise exception 'Confirmed local process reaping required' using errcode='42501'; end if;
  select * into q from private.durable_jobs where id=p_id for update;
  select * into a from private.neural_invocation_attempts where job_id=p_id and attempt=p_attempt for update;
  if not found or (a.worker_id,a.fence,a.dispatch_id,a.route) is distinct from
      (p_worker,p_fence,p_dispatch,p_route) or a.state<>'dispatched'
    or q.state<>'running' or (q.worker_id,q.fence,q.attempt) is distinct from
      (p_worker,p_fence,p_attempt) or q.cancel_requested_at is not null
    or q.lease_until<=clock_timestamp() or q.deadline<=clock_timestamp() then return 'LOST'; end if;
  if not exists(select from private.compute_allocations where job_id=p_id and fence=p_fence) then
    raise exception 'Attempt resource allocation is unavailable' using errcode='42501'; end if;
  -- A standalone request has no graph execution envelope. The eight-argument
  -- implementation retains source checks and refuses automatically authorized
  -- graph requests. Checkpointed requests use the existing nine-argument path.
  if p_execution_contract is null then
    result:=public.publish_neural(p_id,p_worker,p_fence,p_route,p_bytes,p_sha,p_input,p_caption_input);
  else
    result:=public.publish_neural(p_id,p_worker,p_fence,p_route,p_bytes,p_sha,p_input,p_caption_input,p_execution_contract);
  end if;
  if result='SUCCEEDED' then
    update private.neural_invocation_attempts set state='settled',process_reaped_at=clock_timestamp(),
      settled_at=clock_timestamp(),receipt_sha256=p_sha
      where job_id=p_id and attempt=p_attempt and state='dispatched';
    if not found then raise exception 'Attempt settlement conflict' using errcode='23505'; end if;
  end if;
  return result;
end
$body$;

-- These functions remain implementation details for the SECURITY DEFINER
-- receipt wrapper. Revoke every historical public overload, not just the
-- current nine-argument publisher. Do not change any historical SQL file.
do $body$
declare entry record;
begin
  for entry in select p.oid::regprocedure as signature
    from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid=p.pronamespace
    where n.nspname='public' and p.proname in ('publish_neural','publish_neural_attempt')
  loop
    execute format('revoke all on function %s from public,anon,authenticated,service_role',entry.signature);
  end loop;
end
$body$;
commit;
