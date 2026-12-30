-- One PostgreSQL-authoritative queue for every durable Python execution kind.
-- Resource IDs point to domain records; queue rows never carry credentials or prompts.
create table private.durable_jobs (
  id uuid primary key,
  workspace_id uuid not null references public.workspaces(id) on delete cascade,
  actor_id uuid not null references auth.users(id) on delete cascade,
  kind text not null check (kind in ('chat_response','comparison','agent_run','knowledge_ingest','team_run','workflow_run')),
  resource_id uuid not null,
  state text not null default 'queued'
    check (state in ('queued','running','succeeded','failed','cancelled','reconciliation_required')),
  attempt integer not null default 0,
  max_attempts integer not null check (max_attempts between 1 and 5),
  fence bigint not null default 0 check (fence between 0 and 9007199254740991),
  worker_id uuid,
  lease_until timestamptz,
  heartbeat_at timestamptz,
  effect_started_at timestamptz,
  cancel_requested_at timestamptz,
  available_at timestamptz not null default clock_timestamp(),
  deadline timestamptz not null check (isfinite(deadline)),
  created_at timestamptz not null default clock_timestamp(),
  updated_at timestamptz not null default clock_timestamp(),
  finished_at timestamptz,
  result jsonb check (result is null or (jsonb_typeof(result)='object' and octet_length(result::text)<=65536)),
  error_code text check (error_code is null or error_code ~ '^[A-Z][A-Z0-9_]{0,63}$'),
  unique(workspace_id,actor_id,kind,resource_id),
  check (attempt between 0 and max_attempts),
  check ((state='running')=(worker_id is not null and lease_until is not null)),
  check (state='running' or (worker_id is null and lease_until is null)),
  check ((state in ('succeeded','failed','cancelled','reconciliation_required'))=(finished_at is not null)),
  check (state='succeeded' or result is null),
  check (lease_until is null or lease_until <= deadline)
);
create index durable_jobs_claim_idx on private.durable_jobs(available_at,created_at,id) where state='queued';
create index durable_jobs_recover_idx on private.durable_jobs(lease_until,deadline,id) where state='running';
create index durable_jobs_actor_idx on private.durable_jobs(workspace_id,actor_id,created_at desc);
create table private.durable_job_events (
  id bigint generated always as identity primary key,
  job_id uuid not null references private.durable_jobs(id) on delete cascade,
  state text not null check (state in ('queued','running','succeeded','failed','cancelled','reconciliation_required')),
  attempt integer not null check (attempt between 0 and 5),
  fence bigint not null,
  reason text not null check (reason ~ '^[A-Z][A-Z0-9_]{0,63}$'),
  occurred_at timestamptz not null default clock_timestamp()
);
create index durable_job_events_order_idx on private.durable_job_events(job_id,id);
alter table private.durable_jobs enable row level security;
alter table private.durable_jobs force row level security;
alter table private.durable_job_events enable row level security;
alter table private.durable_job_events force row level security;
revoke all on private.durable_jobs,private.durable_job_events from public,anon,authenticated,service_role;
revoke all on sequence private.durable_job_events_id_seq from public,anon,authenticated,service_role;

create function private.job_actor_allowed(p_workspace uuid,p_actor uuid)
returns boolean language sql stable security invoker set search_path=''
as $$
  select exists(select 1 from public.workspace_members m join auth.users u on u.id=m.user_id
    where m.workspace_id=p_workspace and m.user_id=p_actor and m.status='active'
      and m.role in ('owner','admin','manager','member') and u.email_confirmed_at is not null
      and not u.is_anonymous and (u.banned_until is null or u.banned_until<=now()))
$$;
revoke all on function private.job_actor_allowed(uuid,uuid) from public,anon,authenticated,service_role;

create function private.job_projection(p_job private.durable_jobs)
returns jsonb language sql stable security invoker set search_path=''
as $$
  select jsonb_build_object('id',(p_job).id,'workspace_id',(p_job).workspace_id,'actor_id',(p_job).actor_id,
    'kind',(p_job).kind,'resource_id',(p_job).resource_id,'state',(p_job).state,'attempt',(p_job).attempt,
    'max_attempts',(p_job).max_attempts,'fence',(p_job).fence,'deadline',(p_job).deadline,
    'lease_until',(p_job).lease_until,'effect_started',(p_job).effect_started_at is not null,
    'cancel_requested',(p_job).cancel_requested_at is not null,'result',(p_job).result,'error_code',(p_job).error_code)
$$;
revoke all on function private.job_projection(private.durable_jobs) from public,anon,authenticated,service_role;

create function private.record_job_event(p_job private.durable_jobs,p_reason text)
returns void language sql security invoker set search_path=''
as $$
  insert into private.durable_job_events(job_id,state,attempt,fence,reason)
    values((p_job).id,(p_job).state,(p_job).attempt,(p_job).fence,p_reason)
$$;
revoke all on function private.record_job_event(private.durable_jobs,text) from public,anon,authenticated,service_role;

-- Domain-specific creation RPCs will call this in the same transaction as
-- their resource insert. Only trusted service identities may call the generic wrapper.
create function private.enqueue_durable_job_impl(p_id uuid,p_workspace uuid,p_actor uuid,
  p_kind text,p_resource uuid,p_deadline timestamptz,p_max_attempts integer)
returns jsonb language plpgsql security definer set search_path=''
as $$
declare j private.durable_jobs%rowtype;
begin
  if p_id is null or p_workspace is null or p_actor is null or p_resource is null
    or p_kind is null or p_kind not in ('chat_response','comparison','agent_run','knowledge_ingest','team_run','workflow_run')
    or p_deadline is null or not isfinite(p_deadline)
    or p_max_attempts is null or p_max_attempts not between 1 and 5 then
    raise exception 'Invalid job' using errcode='22023';
  end if;
  if not private.job_actor_allowed(p_workspace,p_actor) then
    raise exception 'Forbidden' using errcode='42501';
  end if;
  select * into j from private.durable_jobs where id=p_id;
  if found then
    if (j.workspace_id,j.actor_id,j.kind,j.resource_id,j.deadline,j.max_attempts)
      is distinct from (p_workspace,p_actor,p_kind,p_resource,p_deadline,p_max_attempts) then
      raise exception 'Job idempotency conflict' using errcode='23505';
    end if;
    return private.job_projection(j);
  end if;
  if p_deadline<=clock_timestamp() or p_deadline>clock_timestamp()+interval '5 minutes' then
    raise exception 'Invalid deadline' using errcode='22023';
  end if;
  insert into private.durable_jobs(id,workspace_id,actor_id,kind,resource_id,deadline,max_attempts)
    values(p_id,p_workspace,p_actor,p_kind,p_resource,p_deadline,p_max_attempts)
    on conflict do nothing returning * into j;
  if found then
    perform private.record_job_event(j,'ENQUEUED');
  else
    select * into j from private.durable_jobs where id=p_id;
    if not found or (j.workspace_id,j.actor_id,j.kind,j.resource_id,j.deadline,j.max_attempts)
      is distinct from (p_workspace,p_actor,p_kind,p_resource,p_deadline,p_max_attempts) then
      raise exception 'Job idempotency conflict' using errcode='23505';
    end if;
  end if;
  return private.job_projection(j);
end;
$$;
revoke all on function private.enqueue_durable_job_impl(uuid,uuid,uuid,text,uuid,timestamptz,integer) from public,anon,authenticated,service_role;
grant execute on function private.enqueue_durable_job_impl(uuid,uuid,uuid,text,uuid,timestamptz,integer) to service_role;

create function public.enqueue_durable_job(p_id uuid,p_workspace uuid,p_actor uuid,p_kind text,
  p_resource uuid,p_deadline timestamptz,p_max_attempts integer)
returns jsonb language sql security invoker set search_path=''
as $$ select private.enqueue_durable_job_impl(p_id,p_workspace,p_actor,p_kind,p_resource,p_deadline,p_max_attempts) $$;
revoke all on function public.enqueue_durable_job(uuid,uuid,uuid,text,uuid,timestamptz,integer) from public,anon,authenticated,service_role;
grant execute on function public.enqueue_durable_job(uuid,uuid,uuid,text,uuid,timestamptz,integer) to service_role;

-- All state-changing worker functions hold the job row lock. Fencing is a
-- monotonic claim generation, not a worker-supplied replacement token.
create function private.reap_durable_jobs_impl(p_limit integer)
returns integer language plpgsql security definer set search_path=''
as $$
declare j private.durable_jobs%rowtype; v_state text; v_reason text; v_count integer:=0;
begin
  if p_limit is null or p_limit not between 1 and 100 then
    raise exception 'Invalid recovery batch' using errcode='22023';
  end if;
  for j in select * from private.durable_jobs
    where (state='running' and (lease_until<=clock_timestamp() or deadline<=clock_timestamp()))
       or (state='queued' and (deadline<=clock_timestamp() or cancel_requested_at is not null))
    order by coalesce(lease_until,deadline),id limit p_limit for update skip locked
  loop
    if j.effect_started_at is not null then
      v_state:='reconciliation_required'; v_reason:='EFFECT_OUTCOME_UNKNOWN';
    elsif j.cancel_requested_at is not null or not private.job_actor_allowed(j.workspace_id,j.actor_id) then
      v_state:='cancelled'; v_reason:='CANCELLED';
    elsif j.deadline<=clock_timestamp() then
      v_state:='failed'; v_reason:='DEADLINE_EXCEEDED';
    elsif j.attempt>=j.max_attempts then
      v_state:='failed'; v_reason:='ATTEMPTS_EXHAUSTED';
    else
      v_state:='queued'; v_reason:='LEASE_EXPIRED';
    end if;
    update private.durable_jobs set state=v_state,worker_id=null,lease_until=null,
      heartbeat_at=null,available_at=clock_timestamp()+make_interval(secs=>least(60,2^j.attempt)::integer),
      updated_at=clock_timestamp(),finished_at=case when v_state='queued' then null else clock_timestamp() end,
      error_code=case when v_state='queued' then null else v_reason end
      where id=j.id returning * into j;
    perform private.record_job_event(j,v_reason);
    v_count:=v_count+1;
  end loop;
  return v_count;
end;
$$;
revoke all on function private.reap_durable_jobs_impl(integer) from public,anon,authenticated,service_role;
grant execute on function private.reap_durable_jobs_impl(integer) to service_role;
create function public.reap_durable_jobs(p_limit integer)
returns integer language sql security invoker set search_path=''
as $$ select private.reap_durable_jobs_impl(p_limit) $$;
revoke all on function public.reap_durable_jobs(integer) from public,anon,authenticated,service_role;
grant execute on function public.reap_durable_jobs(integer) to service_role;

create function private.claim_durable_job_impl(p_worker uuid,p_lease_seconds integer,p_kinds text[])
returns jsonb language plpgsql security definer set search_path=''
as $$
declare j private.durable_jobs%rowtype;
begin
  if p_worker is null or p_lease_seconds is null or p_lease_seconds not between 1 and 60
    or p_kinds is null or cardinality(p_kinds) not between 1 and 6
    or array_position(p_kinds,null) is not null
    or not p_kinds <@ array['chat_response','comparison','agent_run','knowledge_ingest','team_run','workflow_run']::text[] then
    raise exception 'Invalid claim' using errcode='22023';
  end if;
  perform private.reap_durable_jobs_impl(20);
  select * into j from private.durable_jobs
    where state='queued' and kind=any(p_kinds) and available_at<=clock_timestamp()
      and deadline>clock_timestamp() and cancel_requested_at is null and attempt<max_attempts
      and private.job_actor_allowed(workspace_id,actor_id)
    order by available_at,created_at,id limit 1 for update skip locked;
  if not found then return null; end if;
  if not private.job_actor_allowed(j.workspace_id,j.actor_id) then return null; end if;
  update private.durable_jobs set state='running',worker_id=p_worker,
    attempt=attempt+1,fence=fence+1,lease_until=least(deadline,clock_timestamp()+make_interval(secs=>p_lease_seconds)),
    heartbeat_at=clock_timestamp(),updated_at=clock_timestamp()
    where id=j.id returning * into j;
  perform private.record_job_event(j,'CLAIMED');
  return private.job_projection(j);
end;
$$;
revoke all on function private.claim_durable_job_impl(uuid,integer,text[]) from public,anon,authenticated,service_role;
grant execute on function private.claim_durable_job_impl(uuid,integer,text[]) to service_role;
create function public.claim_durable_job(p_worker uuid,p_lease_seconds integer,p_kinds text[])
returns jsonb language sql security invoker set search_path=''
as $$ select private.claim_durable_job_impl(p_worker,p_lease_seconds,p_kinds) $$;
revoke all on function public.claim_durable_job(uuid,integer,text[]) from public,anon,authenticated,service_role;
grant execute on function public.claim_durable_job(uuid,integer,text[]) to service_role;

create function private.heartbeat_durable_job_impl(p_id uuid,p_worker uuid,p_fence bigint,p_lease_seconds integer)
returns text language plpgsql security definer set search_path=''
as $$
declare j private.durable_jobs%rowtype;
begin
  if p_lease_seconds is null or p_lease_seconds not between 1 and 60 then
    raise exception 'Invalid lease' using errcode='22023';
  end if;
  select * into j from private.durable_jobs where id=p_id for update;
  if not found or j.state<>'running' or j.worker_id is distinct from p_worker
    or j.fence is distinct from p_fence or j.lease_until<=clock_timestamp() or j.deadline<=clock_timestamp()
    or j.cancel_requested_at is not null or not private.job_actor_allowed(j.workspace_id,j.actor_id) then
    return 'LOST';
  end if;
  update private.durable_jobs set lease_until=least(deadline,clock_timestamp()+make_interval(secs=>p_lease_seconds)),
    heartbeat_at=clock_timestamp(),updated_at=clock_timestamp() where id=j.id;
  return 'RENEWED';
end;
$$;
revoke all on function private.heartbeat_durable_job_impl(uuid,uuid,bigint,integer) from public,anon,authenticated,service_role;
grant execute on function private.heartbeat_durable_job_impl(uuid,uuid,bigint,integer) to service_role;
create function public.heartbeat_durable_job(p_id uuid,p_worker uuid,p_fence bigint,p_lease_seconds integer)
returns text language sql security invoker set search_path=''
as $$ select private.heartbeat_durable_job_impl(p_id,p_worker,p_fence,p_lease_seconds) $$;
revoke all on function public.heartbeat_durable_job(uuid,uuid,bigint,integer) from public,anon,authenticated,service_role;
grant execute on function public.heartbeat_durable_job(uuid,uuid,bigint,integer) to service_role;

-- A barrier before an ambiguous non-idempotent effect prevents any automatic replay.
-- No handler for external effects is enabled by this migration.
create function private.mark_durable_job_effect_impl(p_id uuid,p_worker uuid,p_fence bigint)
returns text language plpgsql security definer set search_path=''
as $$
declare j private.durable_jobs%rowtype;
begin
  select * into j from private.durable_jobs where id=p_id for update;
  if not found or j.state<>'running' or j.worker_id is distinct from p_worker
    or j.fence is distinct from p_fence or j.lease_until<=clock_timestamp() or j.deadline<=clock_timestamp()
    or j.cancel_requested_at is not null or not private.job_actor_allowed(j.workspace_id,j.actor_id) then return 'LOST'; end if;
  if j.effect_started_at is not null then return 'ALREADY_MARKED'; end if;
  update private.durable_jobs set effect_started_at=clock_timestamp(),updated_at=clock_timestamp()
    where id=j.id returning * into j;
  perform private.record_job_event(j,'EFFECT_BARRIER');
  return 'MARKED';
end;
$$;
revoke all on function private.mark_durable_job_effect_impl(uuid,uuid,bigint) from public,anon,authenticated,service_role;
grant execute on function private.mark_durable_job_effect_impl(uuid,uuid,bigint) to service_role;
create function public.mark_durable_job_effect(p_id uuid,p_worker uuid,p_fence bigint)
returns text language sql security invoker set search_path=''
as $$ select private.mark_durable_job_effect_impl(p_id,p_worker,p_fence) $$;
revoke all on function public.mark_durable_job_effect(uuid,uuid,bigint) from public,anon,authenticated,service_role;
grant execute on function public.mark_durable_job_effect(uuid,uuid,bigint) to service_role;

create function private.finish_durable_job_impl(p_id uuid,p_worker uuid,p_fence bigint,p_outcome text,
  p_result jsonb,p_error text)
returns text language plpgsql security definer set search_path=''
as $$
declare j private.durable_jobs%rowtype; v_state text; v_reason text;
begin
  if p_outcome is null or p_outcome not in ('succeeded','failed','retry')
    or (p_outcome='succeeded' and (p_result is null or jsonb_typeof(p_result)<>'object'
      or octet_length(p_result::text)>65536 or p_error is not null))
    or (p_outcome<>'succeeded' and (p_result is not null or p_error is null or p_error !~ '^[A-Z][A-Z0-9_]{0,63}$')) then
    raise exception 'Invalid job result' using errcode='22023';
  end if;
  select * into j from private.durable_jobs where id=p_id for update;
  if not found or j.state<>'running' or j.worker_id is distinct from p_worker
    or j.fence is distinct from p_fence or j.lease_until<=clock_timestamp() then return 'LOST'; end if;
  if j.effect_started_at is not null and (p_outcome<>'succeeded' or j.cancel_requested_at is not null
    or j.deadline<=clock_timestamp() or not private.job_actor_allowed(j.workspace_id,j.actor_id)) then
    v_state:='reconciliation_required'; v_reason:='EFFECT_OUTCOME_UNKNOWN';
  elsif j.cancel_requested_at is not null or not private.job_actor_allowed(j.workspace_id,j.actor_id) then
    v_state:='cancelled'; v_reason:='CANCELLED';
  elsif j.deadline<=clock_timestamp() then
    v_state:='failed'; v_reason:='DEADLINE_EXCEEDED';
  elsif p_outcome='retry' then
    if j.attempt>=j.max_attempts then v_state:='failed'; v_reason:='ATTEMPTS_EXHAUSTED';
    else v_state:='queued'; v_reason:=p_error; end if;
  else v_state:=p_outcome; v_reason:=coalesce(p_error,'COMPLETED'); end if;
  update private.durable_jobs set state=v_state,worker_id=null,lease_until=null,heartbeat_at=null,
    available_at=clock_timestamp()+make_interval(secs=>least(60,2^j.attempt)::integer),updated_at=clock_timestamp(),
    finished_at=case when v_state='queued' then null else clock_timestamp() end,
    result=case when v_state='succeeded' then p_result else null end,
    error_code=case when v_state in ('succeeded','queued') then null else v_reason end
    where id=j.id returning * into j;
  perform private.record_job_event(j,v_reason);
  return upper(v_state);
end;
$$;
revoke all on function private.finish_durable_job_impl(uuid,uuid,bigint,text,jsonb,text) from public,anon,authenticated,service_role;
grant execute on function private.finish_durable_job_impl(uuid,uuid,bigint,text,jsonb,text) to service_role;
create function public.finish_durable_job(p_id uuid,p_worker uuid,p_fence bigint,p_outcome text,p_result jsonb,p_error text)
returns text language sql security invoker set search_path=''
as $$ select private.finish_durable_job_impl(p_id,p_worker,p_fence,p_outcome,p_result,p_error) $$;
revoke all on function public.finish_durable_job(uuid,uuid,bigint,text,jsonb,text) from public,anon,authenticated,service_role;
grant execute on function public.finish_durable_job(uuid,uuid,bigint,text,jsonb,text) to service_role;

create function private.cancel_durable_job_impl(p_id uuid,p_workspace uuid)
returns text language plpgsql security definer set search_path=''
as $$
declare j private.durable_jobs%rowtype; v_actor uuid:=auth.uid();
begin
  if v_actor is null or not private.job_actor_allowed(p_workspace,v_actor) then
    raise exception 'Forbidden' using errcode='42501';
  end if;
  select * into j from private.durable_jobs where id=p_id and workspace_id=p_workspace and actor_id=v_actor for update;
  if not found then raise exception 'Forbidden' using errcode='42501'; end if;
  if j.state not in ('queued','running') then return upper(j.state); end if;
  if j.cancel_requested_at is not null then return 'CANCEL_REQUESTED'; end if;
  update private.durable_jobs set cancel_requested_at=clock_timestamp(),updated_at=clock_timestamp(),
    state=case when j.state='queued' then 'cancelled' else j.state end,
    finished_at=case when j.state='queued' then clock_timestamp() else null end,
    error_code=case when j.state='queued' then 'CANCELLED' else null end
    where id=j.id returning * into j;
  perform private.record_job_event(j,'CANCEL_REQUESTED');
  return case when j.state='cancelled' then 'CANCELLED' else 'CANCEL_REQUESTED' end;
end;
$$;
revoke all on function private.cancel_durable_job_impl(uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function private.cancel_durable_job_impl(uuid,uuid) to authenticated;
create function public.cancel_durable_job(p_id uuid,p_workspace uuid)
returns text language sql security invoker set search_path=''
as $$ select private.cancel_durable_job_impl(p_id,p_workspace) $$;
revoke all on function public.cancel_durable_job(uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function public.cancel_durable_job(uuid,uuid) to authenticated;

create function private.read_durable_job_impl(p_id uuid)
returns jsonb language sql stable security definer set search_path=''
as $$ select private.job_projection(j) from private.durable_jobs j where j.id=p_id $$;
revoke all on function private.read_durable_job_impl(uuid) from public,anon,authenticated,service_role;
grant execute on function private.read_durable_job_impl(uuid) to service_role;
create function public.read_durable_job(p_id uuid)
returns jsonb language sql stable security invoker set search_path=''
as $$ select private.read_durable_job_impl(p_id) $$;
revoke all on function public.read_durable_job(uuid) from public,anon,authenticated,service_role;
grant execute on function public.read_durable_job(uuid) to service_role;
