begin;

alter table private.durable_jobs drop constraint durable_jobs_kind_check;
alter table private.durable_jobs add constraint durable_jobs_kind_check
  check (kind in ('chat_response','comparison','agent_run','knowledge_ingest','team_run','workflow_run','local_chat','gemini_chat','local_speech','neural_media'));
create or replace function private.enqueue_durable_job_impl(p_id uuid,p_workspace uuid,p_actor uuid,
  p_kind text,p_resource uuid,p_deadline timestamptz,p_max_attempts integer)
returns jsonb language plpgsql security definer set search_path=''
as $$
declare j private.durable_jobs%rowtype;
begin
  if p_id is null or p_workspace is null or p_actor is null or p_resource is null
    or p_kind is null or p_kind not in ('chat_response','comparison','agent_run','knowledge_ingest','team_run','workflow_run','local_chat','gemini_chat','local_speech','neural_media')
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


alter table private.job_denials drop constraint job_denials_restrictions_check;
alter table private.job_denials add constraint job_denials_restrictions_check
  check(jsonb_typeof(restrictions)='array' and jsonb_array_length(restrictions)<=30);
create or replace function private.role_admission_impl(w uuid,expected integer,denied jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); owner boolean; editable boolean; current_policy private.job_denials%rowtype;
begin
  select role='owner' into owner from public.workspace_members where workspace_id=w and user_id=actor
    and status='active' and role in ('owner','admin') for share;
  if not found or not private.job_actor_allowed(w,actor) then raise exception 'Forbidden' using errcode='42501'; end if;
  editable:=owner and coalesce(current_setting('app.thinkframe_limit_writes',true)='on',false);
  if expected is not null then
    if not editable then raise exception 'Forbidden' using errcode='42501'; end if;
    perform pg_advisory_xact_lock(hashtextextended(w::text,26));
  end if;
  select * into current_policy from private.job_denials where workspace_id=w order by revision desc limit 1;
  if expected is not null then
    if expected<>coalesce(current_policy.revision,0) then raise exception 'Policy changed' using errcode='23505'; end if;
    if jsonb_typeof(denied) is distinct from 'array' or jsonb_array_length(denied)>30
       or jsonb_array_length(denied)<>(select count(distinct x) from jsonb_array_elements(denied) x)
       or exists(select from jsonb_array_elements(denied) x where jsonb_typeof(x)<>'object'
         or x-'role'-'kind'<>'{}'::jsonb or jsonb_typeof(x->'role') is distinct from 'string'
         or jsonb_typeof(x->'kind') is distinct from 'string' or x->>'role' not in ('admin','manager','member')
         or x->>'kind' not in ('chat_response','comparison','agent_run','knowledge_ingest','team_run',
           'workflow_run','local_chat','gemini_chat','local_speech','neural_media')) then
      raise exception 'Invalid admission policy' using errcode='22023';
    end if;
    insert into private.job_denials(workspace_id,revision,changed_by,restrictions)
      values(w,expected+1,actor,denied) returning * into current_policy;
    insert into public.audit_events(actor_user_id,workspace_id,event_type,metadata)
      values(actor,w,'execution.role_admission.changed',jsonb_build_object('revision',expected+1,'rules',jsonb_array_length(denied)));
  end if;
  return jsonb_build_object('workspace_id',w,'revision',coalesce(current_policy.revision,0),'can_edit',editable,
    'restrictions',coalesce(current_policy.restrictions,'[]'::jsonb),
    'history',(select coalesce(jsonb_agg(to_jsonb(p) order by p.revision desc),'[]') from (
      select revision,changed_by,changed_at,restrictions from private.job_denials
        where workspace_id=w order by revision desc limit 10) p));
end $$;
-- Private generated bytes are independent of the small public job projection.
create table private.neural_media (
  id uuid primary key references private.durable_jobs on delete cascade,
  route jsonb not null check(octet_length(route::text)<=1024),
  prompt text not null check(octet_length(prompt) between 1 and 512 and length(btrim(prompt))>0),
  seed integer not null check(seed>=0),
  artifact bytea check(octet_length(artifact) between 44 and 524288),
  expires_at timestamptz not null default clock_timestamp()+interval '24 hours'
);
create index neural_expiry on private.neural_media(expires_at);
alter table private.neural_media enable row level security;
alter table private.neural_media force row level security;
revoke all on private.neural_media from public,anon,authenticated,service_role;

create function public.neural_jobs(p_workspace uuid,p_action text,p_id uuid,p_route jsonb,
  p_prompt text,p_seed integer,p_consent boolean)
returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); j private.durable_jobs%rowtype;
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor)
    or p_action is null or p_action not in ('submit','list','read','erase','cancel')
    or (p_id is null)<>(p_action='list') or p_consent is distinct from (p_action in ('submit','erase')) then
    raise exception 'Forbidden' using errcode='42501'; end if;
  if p_action='submit' then
    if jsonb_typeof(p_route) is distinct from 'object'
      or p_route->>'workspace' is distinct from p_workspace::text
      or coalesce(p_route->>'family','') not in ('vits','musicgen','stable-diffusion','text-to-video')
      or coalesce(p_route->>'digest','') !~ '^[a-f0-9]{64}$'
      or coalesce(p_route->>'device','') !~ '^(cpu|GPU-[a-f0-9-]{36})$'
      or (p_route-array['workspace','family','digest','device','model','revision','memory_mib'])<>'{}'::jsonb then
      raise exception 'Invalid deployment' using errcode='22023'; end if;
    perform pg_advisory_xact_lock(hashtextextended(p_id::text,0));
    perform pg_advisory_xact_lock(hashtextextended(p_workspace::text,36));
    select * into j from private.durable_jobs where id=p_id;
    if found then
      if (j.actor_id,j.workspace_id,j.kind) is distinct from (actor,p_workspace,'neural_media')
        or not exists(select from private.neural_media where id=p_id and route=p_route
          and seed=p_seed and prompt=p_prompt and expires_at>clock_timestamp()) then
        raise exception 'Job conflict' using errcode='23505'; end if;
    else
      if (select count(*) from private.durable_jobs where workspace_id=p_workspace and kind='neural_media'
          and actor_id=actor and created_at>clock_timestamp()-interval '24 hours')>=20
        or exists(select from private.durable_jobs where workspace_id=p_workspace and actor_id=actor
          and kind='neural_media' and state in ('queued','running'))
        or (select count(*) from private.durable_jobs where workspace_id=p_workspace
          and kind='neural_media' and state in ('queued','running'))>=4 then
        raise exception 'Capacity reached' using errcode='22023'; end if;
      perform private.enqueue_durable_job_impl(p_id,p_workspace,actor,'neural_media',p_id,clock_timestamp()+interval '5 minutes',2);
      insert into private.neural_media(id,route,prompt,seed) values(p_id,p_route,p_prompt,p_seed);
    end if;
  elsif p_action<>'list' then
    select q.* into j from private.durable_jobs q join private.neural_media n on n.id=q.id
      where q.id=p_id and q.kind='neural_media' and q.actor_id=actor and q.workspace_id=p_workspace
        and n.expires_at>clock_timestamp() for update of q;
    if not found then raise exception 'Unavailable' using errcode='42501'; end if;
    if p_action='cancel' then perform private.cancel_durable_job_impl(p_id,p_workspace);
    elsif p_action='erase' then
      if j.state in ('queued','running') then raise exception 'Cancel first' using errcode='23505'; end if;
      delete from private.neural_media where id=p_id;
      update private.durable_jobs set result=null where id=p_id;
    end if;
  end if;
  return (select coalesce(jsonb_agg(jsonb_build_object('workspace_id',p_workspace,'actor_id',actor,
      'id',q.id,'state',q.state,'attempt',q.attempt,'route',n.route,'seed',n.seed,'expires_at',n.expires_at,
      'error',q.error_code,'receipt',q.result,'data',case when p_action='read' and q.state='succeeded'
        then replace(encode(n.artifact,'base64'),E'\n','') end) order by q.created_at desc),'[]'::jsonb)
    from private.neural_media n join private.durable_jobs q on q.id=n.id
    where q.workspace_id=p_workspace and q.actor_id=actor and q.kind='neural_media' and n.expires_at>clock_timestamp()
      and (p_action not in ('read','submit') or q.id=p_id));
end $$;

-- Only deployments in the worker's independent inventory can be claimed.
create function public.claim_neural_job(p_worker uuid,p_lease_seconds integer,p_routes jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare j private.durable_jobs%rowtype;
begin
  if p_worker is null or p_lease_seconds is null or p_lease_seconds not between 3 and 60
    or jsonb_typeof(p_routes) is distinct from 'array' or jsonb_array_length(p_routes) not between 1 and 16 then
    raise exception 'Invalid worker' using errcode='22023'; end if;
  perform private.reap_durable_jobs_impl(20);
  delete from private.neural_media where id in (select n.id from private.neural_media n
    join private.durable_jobs q on n.id=q.id where n.expires_at<=clock_timestamp() and q.state not in ('queued','running')
    order by n.expires_at limit 20 for update of q skip locked);
  select q.* into j from private.durable_jobs q join private.neural_media n on n.id=q.id
    where q.kind='neural_media' and q.state='queued' and q.available_at<=clock_timestamp()
      and q.deadline>clock_timestamp() and q.cancel_requested_at is null and q.attempt<q.max_attempts
      and n.expires_at>clock_timestamp() and n.route in (select value from jsonb_array_elements(p_routes))
      and private.job_actor_allowed(q.workspace_id,q.actor_id)
    order by q.available_at,q.created_at limit 1 for update of q skip locked;
  if not found then return null; end if;
  update private.durable_jobs set state='running',worker_id=p_worker,attempt=attempt+1,fence=fence+1,
    lease_until=least(deadline,clock_timestamp()+make_interval(secs=>p_lease_seconds)),
    heartbeat_at=clock_timestamp(),updated_at=clock_timestamp() where id=j.id returning * into j;
  perform private.record_job_event(j,'CLAIMED');
  return private.job_projection(j);
end $$;

create function public.neural_context(p_id uuid,p_worker uuid,p_fence bigint)
returns jsonb language sql security definer set search_path='' as $$
  select jsonb_build_object('workspace_id',q.workspace_id,'actor_id',q.actor_id,'id',q.id,
    'route',n.route,'prompt',n.prompt,'seed',n.seed)
  from private.durable_jobs q join private.neural_media n on n.id=q.id
  where q.id=p_id and q.worker_id=p_worker and q.fence=p_fence and q.state='running' and q.kind='neural_media'
    and q.lease_until>clock_timestamp() and q.deadline>clock_timestamp() and q.cancel_requested_at is null
    and n.expires_at>clock_timestamp() and private.job_actor_allowed(q.workspace_id,q.actor_id) for update of q
$$;
create function public.publish_neural(p_id uuid,p_worker uuid,p_fence bigint,p_route jsonb,p_bytes text,p_sha text)
returns text language plpgsql security definer set search_path='' as $$
declare ctx jsonb; media bytea; mime text; result text;
begin
  ctx:=public.neural_context(p_id,p_worker,p_fence);
  if ctx is null or ctx->'route' is distinct from p_route then return 'LOST'; end if;
  if p_bytes is null or length(p_bytes)>699052 then raise exception 'Too large' using errcode='22023'; end if;
  media:=decode(p_bytes,'base64');
  mime:=case p_route->>'family' when 'stable-diffusion' then 'image/png' when 'text-to-video' then 'video/mp4' else 'audio/wav' end;
  if encode(sha256(media),'hex') is distinct from p_sha or octet_length(media) not between 44 and 524288
    or (mime='image/png' and substring(media from 1 for 8)<>decode('89504e470d0a1a0a','hex'))
    or (mime='video/mp4' and substring(media from 5 for 4)<>convert_to('ftyp','UTF8'))
    or (mime='audio/wav' and (substring(media from 1 for 4)<>convert_to('RIFF','UTF8')
       or substring(media from 9 for 4)<>convert_to('WAVE','UTF8'))) then
    raise exception 'Invalid artifact' using errcode='22023'; end if;
  result:=private.finish_durable_job_impl(p_id,p_worker,p_fence,'succeeded',
    jsonb_build_object('bytes',octet_length(media),'sha256',p_sha,'mime',mime,'model_digest',p_route->>'digest',
      'seed',ctx->'seed','revision',p_route->>'revision','device',p_route->>'device'),null);
  if result='SUCCEEDED' then
    update private.neural_media set artifact=media where id=p_id and artifact is null;
    if not found then raise exception 'Publication conflict' using errcode='23505'; end if;
  end if;
  return result;
end $$;
revoke all on function public.neural_jobs(uuid,text,uuid,jsonb,text,integer,boolean),
 public.claim_neural_job(uuid,integer,jsonb),public.neural_context(uuid,uuid,bigint),
 public.publish_neural(uuid,uuid,bigint,jsonb,text,text) from public,anon,authenticated,service_role;
grant execute on function public.neural_jobs(uuid,text,uuid,jsonb,text,integer,boolean) to authenticated;
grant execute on function public.claim_neural_job(uuid,integer,jsonb),public.neural_context(uuid,uuid,bigint),
 public.publish_neural(uuid,uuid,bigint,jsonb,text,text) to service_role;
commit;
