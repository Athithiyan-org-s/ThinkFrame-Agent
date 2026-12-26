begin;

alter table private.durable_jobs drop constraint durable_jobs_kind_check;
alter table private.durable_jobs add constraint durable_jobs_kind_check
  check (kind in ('chat_response','comparison','agent_run','knowledge_ingest','team_run','workflow_run','local_chat','gemini_chat','local_speech'));
create or replace function private.enqueue_durable_job_impl(p_id uuid,p_workspace uuid,p_actor uuid,
  p_kind text,p_resource uuid,p_deadline timestamptz,p_max_attempts integer)
returns jsonb language plpgsql security definer set search_path=''
as $$
declare j private.durable_jobs%rowtype;
begin
  if p_id is null or p_workspace is null or p_actor is null or p_resource is null
    or p_kind is null or p_kind not in ('chat_response','comparison','agent_run','knowledge_ingest','team_run','workflow_run','local_chat','gemini_chat','local_speech')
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
    or p_kinds is null or cardinality(p_kinds) not between 1 and 8
    or array_position(p_kinds,null) is not null
    or not p_kinds <@ array['chat_response','comparison','agent_run','knowledge_ingest','team_run','workflow_run','local_chat','gemini_chat','local_speech']::text[] then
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

-- Only the original private object version is eligible. No token or media bytes
-- in PostgreSQL. Removing the object suppresses transcript reads immediately.
create table private.speech_jobs(
  id uuid primary key references private.durable_jobs(id) on delete cascade,
  path text not null,
  object_id uuid not null,
  version text not null,
  model text not null check(model ~ '^[a-f0-9]{64}$'),
  expires_at timestamptz not null default clock_timestamp()+interval '24 hours'
);
alter table private.speech_jobs enable row level security;
alter table private.speech_jobs force row level security;
revoke all on private.speech_jobs from public,anon,authenticated,service_role;
create index speech_expiry on private.speech_jobs(expires_at);

create function private.speech_source(p_id uuid) returns boolean
language sql stable security invoker set search_path='' as $$
  select exists(select from private.speech_jobs a join private.durable_jobs j using(id)
    join private.media_slots s on s.path=a.path and s.actor_id=j.actor_id and s.workspace_id=j.workspace_id
    join storage.objects o on o.name=a.path and o.bucket_id='thinkframe-media' and o.owner_id=j.actor_id::text
      and o.id=a.object_id and o.version=a.version
    where j.id=p_id and j.kind='local_speech' and a.expires_at>now())
$$;
revoke all on function private.speech_source(uuid) from public,anon,authenticated,service_role;

create function private.speech_jobs_impl(p_workspace uuid,p_action text,p_id uuid,p_path text,p_model text,p_consent boolean)
returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); o record; job private.durable_jobs%rowtype;
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor) or p_action is null
    or p_action not in ('list','submit','cancel','erase') or (p_action<>'list' and p_id is null) then
    raise exception 'Forbidden' using errcode='42501';
  end if;
  if p_action='submit' then
    if p_consent is distinct from true or p_model is null or p_model !~ '^[a-f0-9]{64}$'
      or p_path is null or p_path !~ '[.]wav$' then raise exception 'Invalid speech request' using errcode='22023'; end if;
    perform pg_advisory_xact_lock(hashtextextended(p_workspace::text||actor::text,313));
    select b.id,b.version into o from storage.objects b join private.media_slots s on s.path=b.name
      where s.workspace_id=p_workspace and s.actor_id=actor and b.owner_id=actor::text
      and b.bucket_id='thinkframe-media' and s.path=p_path and b.version is not null
      and b.metadata->>'mimetype'='audio/wav' and (b.metadata->>'size')::bigint between 44 and 4194304;
    if not found then raise exception 'Audio unavailable' using errcode='42501'; end if;
    if exists(select from private.durable_jobs where id=p_id) then
      if not exists(select from private.speech_jobs a join private.durable_jobs j using(id)
        where j.id=p_id and j.actor_id=actor and j.workspace_id=p_workspace and a.model=p_model
          and a.object_id=o.id and a.version=o.version and a.path=p_path and a.expires_at>clock_timestamp()) then
        raise exception 'Speech conflict' using errcode='23505';
      end if;
    else
      if (select count(*) from private.durable_jobs where actor_id=actor and workspace_id=p_workspace
          and kind='local_speech' and created_at>clock_timestamp()-interval '24 hours')>=20
        or exists(select from private.durable_jobs where actor_id=actor and workspace_id=p_workspace
          and kind='local_speech' and state in ('queued','running')) then
        raise exception 'Capacity reached' using errcode='22023';
      end if;
      perform private.enqueue_durable_job_impl(p_id,p_workspace,actor,'local_speech',p_id,
        clock_timestamp()+interval '3 minutes',2);
      insert into private.speech_jobs(id,path,object_id,version,model) values(p_id,p_path,o.id,o.version,p_model);
    end if;
  elsif p_action in ('cancel','erase') then
    select * into job from private.durable_jobs where id=p_id and kind='local_speech'
      and actor_id=actor and workspace_id=p_workspace for update;
    if not found then raise exception 'Forbidden' using errcode='42501'; end if;
    if p_action='cancel' then
      perform private.cancel_durable_job_impl(p_id,p_workspace);
    elsif p_consent is true and job.state not in ('queued','running') then
      -- Preserve the admission until expiry. Erasure does not refund capacity.
      delete from private.speech_jobs where id=p_id;
      update private.durable_jobs set result=null where id=p_id;
    else
      raise exception 'Cannot erase' using errcode='42501';
    end if;
  end if;
  return (select coalesce(jsonb_agg(jsonb_build_object('id',j.id,'actor_id',actor,'workspace_id',p_workspace,
      'path',a.path,'state',j.state,'expires_at',a.expires_at,'model',a.model,
      'text',case when j.state='succeeded' and private.speech_source(j.id) then j.result->>'text' end)
      order by j.created_at desc),'[]'::jsonb)
    from private.durable_jobs j join private.speech_jobs a using(id)
    where j.workspace_id=p_workspace and j.actor_id=actor and j.kind='local_speech' and a.expires_at>clock_timestamp());
end $$;
create function public.speech_jobs(p_workspace uuid,p_action text,p_id uuid,p_path text,p_model text,p_consent boolean)
returns jsonb language sql security invoker set search_path='' as $$
  select private.speech_jobs_impl(p_workspace,p_action,p_id,p_path,p_model,p_consent)
$$;
revoke all on function public.speech_jobs(uuid,text,uuid,text,text,boolean),
  private.speech_jobs_impl(uuid,text,uuid,text,text,boolean) from public,anon,authenticated,service_role;
grant execute on function public.speech_jobs(uuid,text,uuid,text,text,boolean),
  private.speech_jobs_impl(uuid,text,uuid,text,text,boolean) to authenticated;

create function private.speech_context_impl(p_id uuid,p_worker uuid,p_fence bigint)
returns jsonb language plpgsql security definer set search_path='' as $$
declare result jsonb;
begin
  select jsonb_build_object('path',a.path,'model',a.model,'workspace_id',j.workspace_id,'actor_id',j.actor_id)
    into result from private.durable_jobs j join private.speech_jobs a using(id)
    where j.id=p_id and j.resource_id=p_id and j.worker_id=p_worker and j.fence=p_fence and j.state='running'
      and j.lease_until>clock_timestamp() and j.deadline>clock_timestamp() and j.cancel_requested_at is null
      and private.speech_source(j.id) and private.job_actor_allowed(j.workspace_id,j.actor_id) for update of j;
  if result is null then raise exception 'Audio unavailable' using errcode='42501'; end if;
  return result;
end $$;
create function public.speech_context(p_id uuid,p_worker uuid,p_fence bigint)
returns jsonb language sql security invoker set search_path='' as $$
  select private.speech_context_impl(p_id,p_worker,p_fence)
$$;
create function private.expire_speech_impl() returns integer
language plpgsql security definer set search_path='' as $$
declare n integer;
begin
  delete from private.durable_jobs where id in (
    select id from private.durable_jobs where kind='local_speech' and created_at<clock_timestamp()-interval '24 hours'
      and state not in ('queued','running') order by created_at limit 100 for update skip locked);
  get diagnostics n = row_count;
  return n;
end $$;
create function public.expire_speech() returns integer language sql security invoker set search_path='' as $$
  select private.expire_speech_impl()
$$;
revoke all on function public.speech_context(uuid,uuid,bigint),private.speech_context_impl(uuid,uuid,bigint),
  public.expire_speech(),private.expire_speech_impl() from public,anon,authenticated,service_role;
grant execute on function public.speech_context(uuid,uuid,bigint),private.speech_context_impl(uuid,uuid,bigint),
  public.expire_speech(),private.expire_speech_impl() to service_role;
commit;
