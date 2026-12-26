-- Bounded operator reconciliation for attempt-bound single-invocation neural
-- dispatch. Unit 032 retains an interrupted invocation as uncertain and forbids
-- replay. This migration adds the only permitted terminal transition for that
-- attempt: a service-only reconciliation after the retained compute allocation
-- is released and local process reaping is independently confirmed.
begin;

alter table private.neural_invocation_attempts
  add column reconciled_at timestamptz,
  add column reconciliation_code text check(reconciliation_code ~ '^[A-Z][A-Z0-9_]{0,63}$'),
  add constraint neural_invocation_reconciliation_pair
    check((reconciled_at is null)=(reconciliation_code is null)),
  add constraint neural_invocation_settlement_binding check(state<>'settled' or settled_at is not null);

alter table private.neural_invocation_attempts
  drop constraint neural_invocation_attempts_state_check;
alter table private.neural_invocation_attempts
  add constraint neural_invocation_attempts_state_check
    check(state in ('dispatched','uncertain','settled','reconciled'));

-- Dispatched and uncertain attempts still own the single execution slot; a
-- reconciled attempt does not, and never becomes publishable.
drop index private.neural_one_unsettled_invocation;
create unique index neural_one_unsettled_invocation on private.neural_invocation_attempts(job_id)
  where state in ('dispatched','uncertain');

create index neural_invocation_reconciliation_queue on private.neural_invocation_attempts(state,dispatched_at)
  where state in ('dispatched','uncertain');

-- A reconciled attempt is terminal. Reaping, receipt and settlement fields of a
-- reconciled row stay empty so no later reader can infer a generation.
create function private.neural_invocation_terminal_guard() returns trigger
language plpgsql security definer set search_path='' as $body$
begin
  if old.state='reconciled' and new.state<>'reconciled' then
    raise exception 'Reconciled neural invocation is terminal' using errcode='23505'; end if;
  if old.state='settled' and new.state<>'settled' then
    raise exception 'Settled neural invocation is terminal' using errcode='23505'; end if;
  if new.state='reconciled' and (new.process_reaped_at is not null or new.settled_at is not null
      or new.receipt_sha256 is not null) then
    raise exception 'Reconciliation never establishes generation evidence' using errcode='23505'; end if;
  if new.receipt_sha256 is not null and new.state<>'settled' then
    raise exception 'Only a settled attempt retains a receipt' using errcode='23505'; end if;
  return new;
end
$body$;
revoke all on function private.neural_invocation_terminal_guard() from public,anon,authenticated,service_role;
create trigger neural_invocation_terminal_guard before update on private.neural_invocation_attempts
  for each row execute function private.neural_invocation_terminal_guard();

-- One bounded claim pass. Only attempts whose own durable job is no longer
-- running and whose lease has expired are eligible; a live owner keeps its
-- attempt. The compute allocation and the durable job are rechecked under lock
-- in the same statement that marks the row, so a concurrent heartbeat or
-- publication cannot be reconciled away.
create function private.claim_neural_invocations_to_reconcile(p_limit integer)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare claimed jsonb;
begin
  if p_limit is null or p_limit<1 or p_limit>100 then
    raise exception 'Invalid reconciliation batch' using errcode='22023'; end if;
  with eligible as (
    select a.job_id,a.attempt from private.neural_invocation_attempts a
    join private.durable_jobs j on j.id=a.job_id
    where a.state in ('dispatched','uncertain')
      and j.kind='neural_media'
      and j.state not in ('queued','running')
      and (j.lease_until is null or j.lease_until<=clock_timestamp())
      and (a.worker_id,a.fence) is not distinct from (j.worker_id,j.fence)
    order by a.dispatched_at,a.job_id,a.attempt
    limit p_limit
    for update of a skip locked
  ), marked as (
    update private.neural_invocation_attempts a set state='reconciled',
      reconciled_at=clock_timestamp(),reconciliation_code='PROCESS_RELEASE_UNCONFIRMED'
      from eligible e where a.job_id=e.job_id and a.attempt=e.attempt
      returning a.attempt
  ) select coalesce(jsonb_agg(m.attempt order by m.attempt),'[]'::jsonb) into claimed from marked m;
  return jsonb_build_object('reconciled',jsonb_array_length(claimed));
end
$body$;
revoke all on function private.claim_neural_invocations_to_reconcile(integer)
  from public,anon,authenticated,service_role;

create function public.reconcile_neural_invocations(p_limit integer)
returns jsonb language plpgsql security definer set search_path='' as $body$
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode='42501'; end if;
  return private.claim_neural_invocations_to_reconcile(p_limit);
end
$body$;

-- Rebuild the bounded caller-scoped read so the retained attempt exposes its
-- reconciliation state. Settled, dispatched and uncertain attempts keep the
-- existing single_invocation shape; a reconciled attempt adds its code and time
-- without ever reporting a receipt, release or settlement.
alter function public.neural_jobs(uuid,text,uuid,jsonb,text,integer,boolean)
  rename to neural_jobs_before_invocation_reconciliation;
alter function public.neural_jobs_before_invocation_reconciliation(uuid,text,uuid,jsonb,text,integer,boolean)
  set schema private;
alter function private.neural_jobs_before_invocation_reconciliation(uuid,text,uuid,jsonb,text,integer,boolean)
  rename to neural_jobs_before_invocation_settlement;
revoke all on function private.neural_jobs_before_invocation_settlement(uuid,text,uuid,jsonb,text,integer,boolean)
  from public,anon,authenticated,service_role;
create function public.neural_jobs(p_workspace uuid,p_action text,p_id uuid,p_route jsonb,
  p_prompt text,p_seed integer,p_consent boolean)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare base jsonb; item jsonb; result jsonb:='[]'::jsonb; invocation jsonb;
begin
  base:=private.neural_jobs_before_invocation_settlement(
    p_workspace,p_action,p_id,p_route,p_prompt,p_seed,p_consent);
  for item in select value from jsonb_array_elements(base) loop
    select jsonb_build_object('attempt',a.attempt,'state',a.state,
      'dispatch_recorded_at',a.dispatched_at,
      'process_release',case when a.process_reaped_at is not null then 'confirmed'
        when a.state='uncertain' then 'uncertain'
        when a.state='reconciled' then 'not_established' else 'pending' end,
      'settled_at',a.settled_at,
      'reconciled_at',a.reconciled_at,'reconciliation_code',a.reconciliation_code)
      into invocation from private.neural_invocation_attempts a
      where a.job_id=(item->>'id')::uuid order by a.attempt desc limit 1;
    result:=result||jsonb_build_array(item||jsonb_build_object('single_invocation',invocation));
  end loop;
  return result;
end
$body$;

revoke all on function public.reconcile_neural_invocations(integer),
  public.neural_jobs(uuid,text,uuid,jsonb,text,integer,boolean)
  from public,anon,authenticated,service_role;
grant execute on function public.reconcile_neural_invocations(integer) to service_role;
grant execute on function public.neural_jobs(uuid,text,uuid,jsonb,text,integer,boolean) to authenticated;
commit;
