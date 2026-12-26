-- Attempt-bound single-invocation neural dispatch. Streaming, long-form and
-- video-interval execution retain their existing checkpoint ledgers.
begin;

create table private.neural_invocation_attempts (
  job_id uuid not null references private.durable_jobs on delete cascade,
  attempt integer not null check(attempt between 1 and 5),
  fence bigint not null check(fence>0),
  worker_id uuid not null,
  dispatch_id uuid not null unique,
  route jsonb not null check(jsonb_typeof(route)='object' and octet_length(route::text)<=1024),
  request_sha256 text not null check(request_sha256~'^[a-f0-9]{64}$'),
  state text not null check(state in ('dispatched','uncertain','settled')),
  dispatched_at timestamptz not null default clock_timestamp(),
  uncertain_at timestamptz,
  process_reaped_at timestamptz,
  settled_at timestamptz,
  receipt_sha256 text check(receipt_sha256~'^[a-f0-9]{64}$'),
  primary key(job_id,attempt)
);
create unique index neural_one_unsettled_invocation on private.neural_invocation_attempts(job_id)
  where state in ('dispatched','uncertain');
alter table private.neural_invocation_attempts enable row level security;
alter table private.neural_invocation_attempts force row level security;
revoke all on private.neural_invocation_attempts from public,anon,authenticated,service_role;

create function public.begin_neural_invocation(p_id uuid,p_worker uuid,p_fence bigint,
  p_attempt integer,p_route jsonb,p_request_sha text)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare q private.durable_jobs%rowtype; context jsonb; dispatch uuid:=gen_random_uuid(); marked text;
begin
  if auth.role() is distinct from 'service_role' or p_attempt is null
    or p_request_sha is null or p_request_sha!~'^[a-f0-9]{64}$'
    or jsonb_typeof(p_route) is distinct from 'object' then
    raise exception 'Service-bound invocation required' using errcode='42501'; end if;
  select * into q from private.durable_jobs where id=p_id for update;
  if not found or q.kind<>'neural_media' or q.state<>'running'
    or (q.worker_id,q.fence,q.attempt) is distinct from (p_worker,p_fence,p_attempt)
    or q.lease_until<=clock_timestamp() or q.deadline<=clock_timestamp()
    or q.cancel_requested_at is not null then return jsonb_build_object('state','LOST'); end if;
  if exists(select from private.neural_media_longform where id=p_id) then
    raise exception 'Checkpointed execution uses its own dispatch ledger' using errcode='42501'; end if;
  context:=public.neural_context(p_id,p_worker,p_fence);
  if context is null or context->'route' is distinct from p_route then
    return jsonb_build_object('state','LOST'); end if;
  if exists(select from private.neural_invocation_attempts where job_id=p_id) then
    return jsonb_build_object('state','ALREADY_DISPATCHED'); end if;
  marked:=private.mark_durable_job_effect_impl(p_id,p_worker,p_fence);
  if marked<>'MARKED' then return jsonb_build_object('state',marked); end if;
  insert into private.neural_invocation_attempts(job_id,attempt,fence,worker_id,dispatch_id,route,request_sha256,state)
    values(p_id,p_attempt,p_fence,p_worker,dispatch,p_route,p_request_sha,'dispatched');
  return jsonb_build_object('state','DISPATCHED','job_id',p_id,'attempt',p_attempt,
    'fence',p_fence,'dispatch_id',dispatch,'request_sha256',p_request_sha);
end
$body$;

create function public.interrupt_neural_invocation(p_id uuid,p_worker uuid,p_fence bigint,
  p_attempt integer,p_dispatch uuid)
returns text language plpgsql security definer set search_path='' as $body$
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode='42501'; end if;
  update private.neural_invocation_attempts set state='uncertain',uncertain_at=clock_timestamp()
    where job_id=p_id and attempt=p_attempt and fence=p_fence and worker_id=p_worker
      and dispatch_id=p_dispatch and state='dispatched';
  if found then return 'UNCERTAIN'; end if;
  if exists(select from private.neural_invocation_attempts where job_id=p_id and attempt=p_attempt
      and fence=p_fence and dispatch_id=p_dispatch and state in ('uncertain','settled')) then
    return 'ALREADY_RECORDED'; end if;
  return 'LOST';
end
$body$;

create function public.publish_neural_attempt(p_id uuid,p_worker uuid,p_fence bigint,p_attempt integer,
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
  result:=public.publish_neural(p_id,p_worker,p_fence,p_route,p_bytes,p_sha,p_input,p_caption_input,p_execution_contract);
  if result='SUCCEEDED' then
    update private.neural_invocation_attempts set state='settled',process_reaped_at=clock_timestamp(),
      settled_at=clock_timestamp(),receipt_sha256=p_sha
      where job_id=p_id and attempt=p_attempt and state='dispatched';
    if not found then raise exception 'Attempt settlement conflict' using errcode='23505'; end if;
  end if;
  return result;
end
$body$;

alter function public.neural_jobs(uuid,text,uuid,jsonb,text,integer,boolean)
  rename to neural_jobs_before_invocation_settlement;
alter function public.neural_jobs_before_invocation_settlement(uuid,text,uuid,jsonb,text,integer,boolean)
  set schema private;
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
        when a.state='uncertain' then 'uncertain' else 'pending' end,
      'settled_at',a.settled_at)
      into invocation from private.neural_invocation_attempts a
      where a.job_id=(item->>'id')::uuid order by a.attempt desc limit 1;
    result:=result||jsonb_build_array(item||jsonb_build_object('single_invocation',invocation));
  end loop;
  return result;
end
$body$;

revoke all on function public.begin_neural_invocation(uuid,uuid,bigint,integer,jsonb,text),
  public.interrupt_neural_invocation(uuid,uuid,bigint,integer,uuid),
  public.publish_neural_attempt(uuid,uuid,bigint,integer,uuid,boolean,jsonb,text,text,text,text,jsonb),
  public.neural_jobs(uuid,text,uuid,jsonb,text,integer,boolean)
  from public,anon,authenticated,service_role;
grant execute on function public.begin_neural_invocation(uuid,uuid,bigint,integer,jsonb,text),
  public.interrupt_neural_invocation(uuid,uuid,bigint,integer,uuid),
  public.publish_neural_attempt(uuid,uuid,bigint,integer,uuid,boolean,jsonb,text,text,text,text,jsonb)
  to service_role;
grant execute on function public.neural_jobs(uuid,text,uuid,jsonb,text,integer,boolean) to authenticated;
commit;
