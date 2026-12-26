begin;

-- Extend the existing queue, preserving the historical migrations and grants.
alter table private.durable_jobs drop constraint durable_jobs_kind_check;
alter table private.durable_jobs add constraint durable_jobs_kind_check
  check (kind in ('chat_response','comparison','agent_run','knowledge_ingest','team_run','workflow_run','local_chat'));

create or replace function private.enqueue_durable_job_impl(p_id uuid,p_workspace uuid,p_actor uuid,
  p_kind text,p_resource uuid,p_deadline timestamptz,p_max_attempts integer)
returns jsonb language plpgsql security definer set search_path=''
as $$
declare j private.durable_jobs%rowtype;
begin
  if p_id is null or p_workspace is null or p_actor is null or p_resource is null
    or p_kind is null or p_kind not in ('chat_response','comparison','agent_run','knowledge_ingest','team_run','workflow_run','local_chat')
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

create or replace function private.claim_durable_job_impl(p_worker uuid,p_lease_seconds integer,p_kinds text[])
returns jsonb language plpgsql security definer set search_path=''
as $$
declare j private.durable_jobs%rowtype;
begin
  if p_worker is null or p_lease_seconds is null or p_lease_seconds not between 1 and 60
    or p_kinds is null or cardinality(p_kinds) not between 1 and 7
    or array_position(p_kinds,null) is not null
    or not p_kinds <@ array['chat_response','comparison','agent_run','knowledge_ingest','team_run','workflow_run','local_chat']::text[] then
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

-- Explicit local-only run storage. No provider references, credentials, or
-- copied parent transcripts. The domain row is owned by the durable job.
create table private.local_ai_runs (
  id uuid primary key references private.durable_jobs(id) on delete cascade,
  mode text not null check (mode in ('chat','team')),
  prompt text not null check (octet_length(prompt) between 1 and 4000),
  max_output integer not null check (max_output between 1 and 512),
  parent_id uuid,
  expires_at timestamptz not null default (clock_timestamp()+interval '7 days'),
  check (parent_id is null or parent_id<>id),
  check (mode='chat' or parent_id is null)
);
create index local_ai_runs_expiry_idx on private.local_ai_runs(expires_at,id);
create index local_ai_runs_parent_idx on private.local_ai_runs(parent_id) where parent_id is not null;
alter table private.local_ai_runs enable row level security;
alter table private.local_ai_runs force row level security;
revoke all on private.local_ai_runs from public,anon,authenticated,service_role;

create function private.local_ai_projection(j private.durable_jobs,r private.local_ai_runs)
returns jsonb language sql stable security invoker set search_path='' as $$
  select private.job_projection(j) || jsonb_build_object(
    'mode',(r).mode,'prompt',(r).prompt,'max_output',(r).max_output,
    'parent_id',(r).parent_id,'expires_at',(r).expires_at,'created_at',(j).created_at)
$$;
revoke all on function private.local_ai_projection(private.durable_jobs,private.local_ai_runs)
  from public,anon,authenticated,service_role;

create function private.submit_local_ai_run_impl(p_id uuid,p_workspace uuid,p_mode text,
  p_prompt text,p_max_output integer,p_parent uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); j private.durable_jobs%rowtype; r private.local_ai_runs%rowtype;
  prior private.durable_jobs%rowtype; previous private.local_ai_runs%rowtype;
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor) then
    raise exception 'Forbidden' using errcode='42501';
  end if;
  if p_id is null or p_mode is null or p_mode not in ('chat','team')
    or p_prompt is null or octet_length(p_prompt) not between 1 and 4000 or length(btrim(p_prompt))=0
    or p_max_output is null or p_max_output not between 1 and 512
    or (p_mode='team' and (p_parent is not null or octet_length(p_prompt)>2000))
    or p_parent=p_id then
    raise exception 'Invalid local run' using errcode='22023';
  end if;
  perform pg_advisory_xact_lock(hashtextextended(p_id::text,0));
  select * into j from private.durable_jobs where id=p_id;
  if found then
    select * into r from private.local_ai_runs where id=p_id and expires_at>clock_timestamp();
    if not found or (j.workspace_id,j.actor_id,j.kind,j.resource_id,r.mode,r.prompt,r.max_output,r.parent_id)
      is distinct from (p_workspace,actor,'local_chat',p_id,p_mode,p_prompt,p_max_output,p_parent) then
      raise exception 'Local run conflict' using errcode='23505';
    end if;
    return private.local_ai_projection(j,r);
  end if;
  -- Bound durable capacity per actor and workspace. Never refund a started run.
  perform pg_advisory_xact_lock(hashtextextended(p_workspace::text||actor::text,8));
  if (select count(*) from private.durable_jobs where workspace_id=p_workspace
      and actor_id=actor and kind='local_chat' and created_at>clock_timestamp()-interval '1 hour')>=20
    or (select count(*) from private.durable_jobs where workspace_id=p_workspace
      and actor_id=actor and kind='local_chat' and state in ('queued','running'))>=2
    or (select count(*) from private.local_ai_runs lr join private.durable_jobs q on q.id=lr.id
      where q.workspace_id=p_workspace and q.actor_id=actor)>=200 then
    raise exception 'Local capacity reached' using errcode='22023';
  end if;
  if p_parent is not null then
    select * into prior from private.durable_jobs where id=p_parent and workspace_id=p_workspace
      and actor_id=actor and kind='local_chat' and state='succeeded' for share;
    if not found then raise exception 'Conversation unavailable' using errcode='42501'; end if;
    select * into previous from private.local_ai_runs where id=p_parent and mode='chat'
      and expires_at>clock_timestamp()+interval '5 minutes' for share;
    if not found or jsonb_typeof(prior.result->'text') is distinct from 'string'
      or octet_length(previous.prompt)+octet_length(prior.result->>'text')+octet_length(p_prompt)>8192 then
      raise exception 'Conversation context unavailable or too large' using errcode='22023';
    end if;
  end if;
  perform private.enqueue_durable_job_impl(p_id,p_workspace,actor,'local_chat',p_id,
    clock_timestamp()+interval '5 minutes',1);
  insert into private.local_ai_runs(id,mode,prompt,max_output,parent_id)
    values(p_id,p_mode,p_prompt,p_max_output,p_parent) returning * into r;
  select * into strict j from private.durable_jobs where id=p_id;
  return private.local_ai_projection(j,r);
end $$;

create function private.read_local_ai_run_impl(p_id uuid,p_workspace uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); j private.durable_jobs%rowtype; r private.local_ai_runs%rowtype;
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor) then
    raise exception 'Forbidden' using errcode='42501';
  end if;
  select * into j from private.durable_jobs where id=p_id and workspace_id=p_workspace
    and actor_id=actor and kind='local_chat';
  if not found then raise exception 'Forbidden' using errcode='42501'; end if;
  select * into r from private.local_ai_runs where id=p_id and expires_at>clock_timestamp();
  if not found then raise exception 'Forbidden' using errcode='42501'; end if;
  return private.local_ai_projection(j,r);
end $$;

create function private.list_local_ai_runs_impl(p_workspace uuid)
returns jsonb language sql stable security definer set search_path='' as $$
  select coalesce(jsonb_agg(data order by created_at desc,id),'[]'::jsonb) from (
    select j.created_at,j.id,private.local_ai_projection(j,r) data
    from private.durable_jobs j join private.local_ai_runs r on r.id=j.id
    where j.workspace_id=p_workspace and j.actor_id=auth.uid() and j.kind='local_chat'
      and private.job_actor_allowed(j.workspace_id,j.actor_id) and r.expires_at>now()
    order by j.created_at desc,j.id limit 10
  ) bounded
$$;

create function private.read_local_ai_context_impl(p_id uuid,p_worker uuid,p_fence bigint)
returns jsonb language plpgsql security definer set search_path='' as $$
declare j private.durable_jobs%rowtype; r private.local_ai_runs%rowtype;
  prior private.durable_jobs%rowtype; previous private.local_ai_runs%rowtype;
  messages jsonb:='[]'::jsonb;
begin
  select * into j from private.durable_jobs where id=p_id for update;
  if not found or j.kind<>'local_chat' or j.resource_id<>j.id or j.state<>'running'
    or j.worker_id is distinct from p_worker or j.fence is distinct from p_fence
    or j.lease_until<=clock_timestamp() or j.deadline<=clock_timestamp()
    or j.cancel_requested_at is not null or not private.job_actor_allowed(j.workspace_id,j.actor_id) then
    raise exception 'Lease lost' using errcode='42501';
  end if;
  select * into r from private.local_ai_runs where id=p_id and expires_at>clock_timestamp();
  if not found then raise exception 'Local run unavailable' using errcode='42501'; end if;
  if r.parent_id is not null then
    select * into prior from private.durable_jobs where id=r.parent_id and workspace_id=j.workspace_id
      and actor_id=j.actor_id and kind='local_chat' and state='succeeded';
    if not found then raise exception 'Conversation unavailable' using errcode='42501'; end if;
    select * into previous from private.local_ai_runs where id=r.parent_id and mode='chat' and expires_at>clock_timestamp();
    if not found or jsonb_typeof(prior.result->'text') is distinct from 'string'
      or octet_length(previous.prompt)+octet_length(prior.result->>'text')+octet_length(r.prompt)>8192 then
      raise exception 'Conversation unavailable' using errcode='42501';
    end if;
    messages:=jsonb_build_array(jsonb_build_object('role','user','content',previous.prompt),
                                jsonb_build_object('role','assistant','content',prior.result->>'text'));
  end if;
  messages:=messages||jsonb_build_array(jsonb_build_object('role','user','content',r.prompt));
  return jsonb_build_object('id',j.id,'workspace_id',j.workspace_id,'actor_id',j.actor_id,
    'mode',r.mode,'messages',messages,'max_output',r.max_output);
end $$;

-- Explicit retention cleanup is operator-only. Active work is never deleted.
-- A user may forget a terminal run only if no active child still requires it.
create function private.forget_local_ai_run_impl(p_id uuid,p_workspace uuid)
returns boolean language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); j private.durable_jobs%rowtype;
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor) then
    raise exception 'Forbidden' using errcode='42501';
  end if;
  perform pg_advisory_xact_lock(hashtextextended(p_workspace::text||actor::text,8));
  select * into j from private.durable_jobs where id=p_id and workspace_id=p_workspace
    and actor_id=actor and kind='local_chat' for update;
  if not found then raise exception 'Forbidden' using errcode='42501'; end if;
  if j.state in ('queued','running') or exists (
    select 1 from private.local_ai_runs r join private.durable_jobs q on q.id=r.id
    where r.parent_id=p_id and q.state in ('queued','running')
  ) then raise exception 'Active conversation' using errcode='23505'; end if;
  delete from private.durable_jobs where id=p_id;
  return found;
end $$;

create function private.purge_expired_local_ai_runs_impl(p_limit integer)
returns integer language plpgsql security definer set search_path='' as $$
declare removed integer;
begin
  if p_limit is null or p_limit not between 1 and 100 then raise exception 'Invalid batch' using errcode='22023'; end if;
  with expired as (
    select j.id from private.durable_jobs j join private.local_ai_runs r on r.id=j.id
    where r.expires_at<=clock_timestamp() and j.kind='local_chat' and j.state not in ('queued','running')
      and not exists(select 1 from private.local_ai_runs c join private.durable_jobs q on q.id=c.id
        where c.parent_id=j.id and q.state in ('queued','running'))
    order by r.expires_at,j.id limit p_limit for update of j skip locked
  ) delete from private.durable_jobs j using expired e where j.id=e.id;
  get diagnostics removed = row_count;
  return removed;
end $$;

revoke all on function private.submit_local_ai_run_impl(uuid,uuid,text,text,integer,uuid) from public,anon,authenticated,service_role;
grant execute on function private.submit_local_ai_run_impl(uuid,uuid,text,text,integer,uuid) to authenticated;
create function public.submit_local_ai_run(p_id uuid,p_workspace uuid,p_mode text,p_prompt text,p_max_output integer,p_parent uuid) returns jsonb
language sql security invoker set search_path='' as $$ select private.submit_local_ai_run_impl(p_id,p_workspace,p_mode,p_prompt,p_max_output,p_parent) $$;
revoke all on function public.submit_local_ai_run(uuid,uuid,text,text,integer,uuid) from public,anon,authenticated,service_role;
grant execute on function public.submit_local_ai_run(uuid,uuid,text,text,integer,uuid) to authenticated;
revoke all on function private.read_local_ai_run_impl(uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function private.read_local_ai_run_impl(uuid,uuid) to authenticated;
create function public.read_local_ai_run(p_id uuid,p_workspace uuid) returns jsonb
language sql security invoker set search_path='' as $$ select private.read_local_ai_run_impl(p_id,p_workspace) $$;
revoke all on function public.read_local_ai_run(uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function public.read_local_ai_run(uuid,uuid) to authenticated;
revoke all on function private.list_local_ai_runs_impl(uuid) from public,anon,authenticated,service_role;
grant execute on function private.list_local_ai_runs_impl(uuid) to authenticated;
create function public.list_local_ai_runs(p_workspace uuid) returns jsonb
language sql security invoker set search_path='' as $$ select private.list_local_ai_runs_impl(p_workspace) $$;
revoke all on function public.list_local_ai_runs(uuid) from public,anon,authenticated,service_role;
grant execute on function public.list_local_ai_runs(uuid) to authenticated;
revoke all on function private.read_local_ai_context_impl(uuid,uuid,bigint) from public,anon,authenticated,service_role;
grant execute on function private.read_local_ai_context_impl(uuid,uuid,bigint) to service_role;
create function public.read_local_ai_context(p_id uuid,p_worker uuid,p_fence bigint) returns jsonb
language sql security invoker set search_path='' as $$ select private.read_local_ai_context_impl(p_id,p_worker,p_fence) $$;
revoke all on function public.read_local_ai_context(uuid,uuid,bigint) from public,anon,authenticated,service_role;
grant execute on function public.read_local_ai_context(uuid,uuid,bigint) to service_role;
revoke all on function private.forget_local_ai_run_impl(uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function private.forget_local_ai_run_impl(uuid,uuid) to authenticated;
create function public.forget_local_ai_run(p_id uuid,p_workspace uuid) returns boolean
language sql security invoker set search_path='' as $$ select private.forget_local_ai_run_impl(p_id,p_workspace) $$;
revoke all on function public.forget_local_ai_run(uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function public.forget_local_ai_run(uuid,uuid) to authenticated;
revoke all on function private.purge_expired_local_ai_runs_impl(integer) from public,anon,authenticated,service_role;
grant execute on function private.purge_expired_local_ai_runs_impl(integer) to service_role;
create function public.purge_expired_local_ai_runs(p_limit integer) returns integer
language sql security invoker set search_path='' as $$ select private.purge_expired_local_ai_runs_impl(p_limit) $$;
revoke all on function public.purge_expired_local_ai_runs(integer) from public,anon,authenticated,service_role;
grant execute on function public.purge_expired_local_ai_runs(integer) to service_role;
commit;
