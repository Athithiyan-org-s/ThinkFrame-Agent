-- Explicit synthetic-only Chat and Compare domain records.
-- Queue state and final results remain authoritative in durable_jobs.
create table private.offline_threads (
  id uuid primary key,
  workspace_id uuid not null references public.workspaces(id) on delete cascade,
  actor_id uuid not null references auth.users(id) on delete cascade,
  title text not null check (length(btrim(title)) between 1 and 120),
  created_at timestamptz not null default clock_timestamp(),
  unique(id,workspace_id,actor_id)
);
create index offline_threads_scope on private.offline_threads(workspace_id,actor_id,created_at desc,id);
create table private.offline_runs (
  id uuid primary key references private.durable_jobs(id) on delete cascade,
  workspace_id uuid not null references public.workspaces(id) on delete cascade,
  actor_id uuid not null references auth.users(id) on delete cascade,
  thread_id uuid,
  kind text not null check (kind in ('chat_response','comparison')),
  prompt text not null check (length(btrim(prompt))>0 and octet_length(prompt)<=4000),
  models text[] not null check (array_position(models,null) is null and
    models <@ array['fixture/alpha','fixture/beta','fixture/slow']::text[]),
  regenerate_id uuid references private.offline_runs(id),
  root_id uuid not null,
  created_at timestamptz not null default clock_timestamp(),
  foreign key(thread_id,workspace_id,actor_id) references private.offline_threads(id,workspace_id,actor_id) on delete cascade,
  check ((kind='chat_response' and thread_id is not null and cardinality(models)=1)
    or (kind='comparison' and thread_id is null and cardinality(models) between 2 and 3 and regenerate_id is null))
);
create index offline_runs_scope on private.offline_runs(workspace_id,actor_id,thread_id,created_at desc,id);
create table private.offline_deltas (
  run_id uuid not null references private.offline_runs(id) on delete cascade,
  fence bigint not null,
  sequence integer not null check (sequence between 1 and 128),
  text text not null check (octet_length(text) between 1 and 512),
  primary key(run_id,fence,sequence)
);
create table private.offline_lane_cancellations (
  run_id uuid not null references private.offline_runs(id) on delete cascade,
  model_id text not null,
  created_at timestamptz not null default clock_timestamp(),
  primary key(run_id,model_id)
);
alter table private.offline_threads enable row level security;
alter table private.offline_threads force row level security;
revoke all on private.offline_threads from public,anon,authenticated,service_role;
alter table private.offline_runs enable row level security;
alter table private.offline_runs force row level security;
revoke all on private.offline_runs from public,anon,authenticated,service_role;
alter table private.offline_deltas enable row level security;
alter table private.offline_deltas force row level security;
revoke all on private.offline_deltas from public,anon,authenticated,service_role;
alter table private.offline_lane_cancellations enable row level security;
alter table private.offline_lane_cancellations force row level security;
revoke all on private.offline_lane_cancellations from public,anon,authenticated,service_role;

create function private.offline_thread_projection(t private.offline_threads)
returns jsonb language sql stable security invoker set search_path=''
as $$ select jsonb_build_object('id',(t).id,'workspace_id',(t).workspace_id,'title',(t).title,'created_at',(t).created_at) $$;
revoke all on function private.offline_thread_projection(private.offline_threads) from public,anon,authenticated,service_role;

create function private.offline_run_projection(r private.offline_runs)
returns jsonb language sql stable security invoker set search_path=''
as $$
  select jsonb_build_object('id',(r).id,'workspace_id',(r).workspace_id,'thread_id',(r).thread_id,
    'kind',(r).kind,'prompt',(r).prompt,'models',(r).models,'regenerate_id',(r).regenerate_id,
    'created_at',(r).created_at,'state',j.state,'attempt',j.attempt,'cancel_requested',j.cancel_requested_at is not null,
    'result',j.result,'error_code',j.error_code,'deltas',coalesce((select jsonb_agg(jsonb_build_object('sequence',d.sequence,'text',d.text) order by d.sequence)
      from private.offline_deltas d where d.run_id=(r).id and d.fence=j.fence and j.state in ('running','succeeded')),'[]'::jsonb),
    'cancelled_models',coalesce((select jsonb_agg(c.model_id order by c.model_id)
      from private.offline_lane_cancellations c where c.run_id=(r).id),'[]'::jsonb))
    from private.durable_jobs j where j.id=(r).id
$$;
revoke all on function private.offline_run_projection(private.offline_runs) from public,anon,authenticated,service_role;

create function private.offline_actor(p_workspace uuid)
returns uuid language plpgsql stable security invoker set search_path=''
as $$
declare a uuid:=auth.uid();
begin
  if a is null or not private.job_actor_allowed(p_workspace,a) then
    raise exception 'Forbidden' using errcode='42501';
  end if;
  return a;
end;
$$;
revoke all on function private.offline_actor(uuid) from public,anon,authenticated,service_role;

create function private.create_offline_thread_impl(p_workspace uuid,p_id uuid,p_title text)
returns jsonb language plpgsql security definer set search_path=''
as $$
declare a uuid:=private.offline_actor(p_workspace); t private.offline_threads%rowtype;
begin
  if p_id is null or p_title is null or length(btrim(p_title)) not between 1 and 120 then
    raise exception 'Invalid conversation' using errcode='22023';
  end if;
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_workspace::text||a::text,0));
  select * into t from private.offline_threads where id=p_id;
  if found then
    if (t.workspace_id,t.actor_id,t.title) is distinct from (p_workspace,a,btrim(p_title)) then
      raise exception 'Conversation conflict' using errcode='23505';
    end if;
    return private.offline_thread_projection(t);
  end if;
  if (select count(*) from private.offline_threads where workspace_id=p_workspace and actor_id=a)>=100 then
    raise exception 'Conversation limit' using errcode='22023';
  end if;
  insert into private.offline_threads(id,workspace_id,actor_id,title) values(p_id,p_workspace,a,btrim(p_title))
    on conflict do nothing returning * into t;
  if not found then raise exception 'Conversation conflict' using errcode='23505'; end if;
  return private.offline_thread_projection(t);
end;
$$;
revoke all on function private.create_offline_thread_impl(uuid,uuid,text) from public,anon,authenticated,service_role;
grant execute on function private.create_offline_thread_impl(uuid,uuid,text) to authenticated;
create function public.create_offline_thread(p_workspace uuid,p_id uuid,p_title text)
returns jsonb language sql security invoker set search_path=''
as $$ select private.create_offline_thread_impl(p_workspace,p_id,p_title) $$;
revoke all on function public.create_offline_thread(uuid,uuid,text) from public,anon,authenticated,service_role;
grant execute on function public.create_offline_thread(uuid,uuid,text) to authenticated;

create function private.list_offline_threads_impl(p_workspace uuid,p_limit integer)
returns jsonb language plpgsql stable security definer set search_path=''
as $$
declare a uuid:=private.offline_actor(p_workspace);
begin
  if p_limit is null or p_limit not between 1 and 100 then raise exception 'Invalid limit' using errcode='22023'; end if;
  return coalesce((select jsonb_agg(private.offline_thread_projection(t) order by t.created_at desc,t.id)
    from (select * from private.offline_threads where workspace_id=p_workspace and actor_id=a
      order by created_at desc,id limit p_limit) t),'[]'::jsonb);
end;
$$;
revoke all on function private.list_offline_threads_impl(uuid,integer) from public,anon,authenticated,service_role;
grant execute on function private.list_offline_threads_impl(uuid,integer) to authenticated;
create function public.list_offline_threads(p_workspace uuid,p_limit integer)
returns jsonb language sql stable security invoker set search_path=''
as $$ select private.list_offline_threads_impl(p_workspace,p_limit) $$;
revoke all on function public.list_offline_threads(uuid,integer) from public,anon,authenticated,service_role;
grant execute on function public.list_offline_threads(uuid,integer) to authenticated;

create function private.submit_offline_run_impl(p_workspace uuid,p_id uuid,p_thread uuid,p_prompt text,p_models text[],p_regenerate uuid)
returns jsonb language plpgsql security definer set search_path=''
as $$
declare a uuid:=private.offline_actor(p_workspace); r private.offline_runs%rowtype; old private.offline_runs%rowtype;
  k text:=case when p_thread is null then 'comparison' else 'chat_response' end; root uuid:=p_id; old_state text;
begin
  if p_id is null or p_prompt is null or octet_length(p_prompt)>4000 or length(btrim(p_prompt))=0
    or p_models is null or array_position(p_models,null) is not null
    or not p_models <@ array['fixture/alpha','fixture/beta','fixture/slow']::text[]
    or cardinality(p_models)<>(select count(distinct m) from unnest(p_models) m)
    or (k='chat_response' and cardinality(p_models)<>1)
    or (k='comparison' and (cardinality(p_models) not between 2 and 3 or p_regenerate is not null)) then
    raise exception 'Invalid synthetic request' using errcode='22023';
  end if;
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_workspace::text||a::text,0));
  select * into r from private.offline_runs where id=p_id;
  if found then
    if (r.workspace_id,r.actor_id,r.thread_id,r.prompt,r.models,r.regenerate_id)
       is distinct from (p_workspace,a,p_thread,p_prompt,p_models,p_regenerate) then
      raise exception 'Run conflict' using errcode='23505';
    end if;
    return private.offline_run_projection(r);
  end if;
  if p_thread is not null then
    perform 1 from private.offline_threads where id=p_thread and workspace_id=p_workspace and actor_id=a for update;
    if not found then raise exception 'Forbidden' using errcode='42501'; end if;
    if exists(select 1 from private.offline_runs x join private.durable_jobs j on j.id=x.id
      where x.thread_id=p_thread and j.state in ('queued','running')) then
      raise exception 'Conversation busy' using errcode='23505';
    end if;
    if (select count(*) from private.offline_runs where thread_id=p_thread)>=50 then
      raise exception 'Conversation message limit' using errcode='22023';
    end if;
    if p_regenerate is not null then
      select * into old from private.offline_runs where thread_id=p_thread order by created_at desc,id desc limit 1;
      if not found or old.id<>p_regenerate or old.prompt<>p_prompt then
        raise exception 'Regeneration must replace latest turn' using errcode='22023';
      end if;
      select state into old_state from private.durable_jobs where id=old.id;
      if old_state not in ('succeeded','failed','cancelled') then raise exception 'Run not regenerable' using errcode='22023'; end if;
      root:=old.root_id;
    end if;
  end if;
  if (select count(*) from private.offline_runs x join private.durable_jobs j on j.id=x.id
    where x.workspace_id=p_workspace and x.actor_id=a and j.state in ('queued','running'))>=4 then
    raise exception 'Concurrent request limit' using errcode='22023';
  end if;
  if (select count(*) from private.offline_runs where workspace_id=p_workspace and actor_id=a)>=500 then
    raise exception 'Stored run limit' using errcode='22023';
  end if;
  perform private.enqueue_durable_job_impl(p_id,p_workspace,a,k,p_id,clock_timestamp()+interval '2 minutes',2);
  insert into private.offline_runs(id,workspace_id,actor_id,thread_id,kind,prompt,models,regenerate_id,root_id)
    values(p_id,p_workspace,a,p_thread,k,p_prompt,p_models,p_regenerate,root) returning * into r;
  return private.offline_run_projection(r);
end;
$$;
revoke all on function private.submit_offline_run_impl(uuid,uuid,uuid,text,text[],uuid) from public,anon,authenticated,service_role;
grant execute on function private.submit_offline_run_impl(uuid,uuid,uuid,text,text[],uuid) to authenticated;
create function public.submit_offline_run(p_workspace uuid,p_id uuid,p_thread uuid,p_prompt text,p_models text[],p_regenerate uuid)
returns jsonb language sql security invoker set search_path=''
as $$ select private.submit_offline_run_impl(p_workspace,p_id,p_thread,p_prompt,p_models,p_regenerate) $$;
revoke all on function public.submit_offline_run(uuid,uuid,uuid,text,text[],uuid) from public,anon,authenticated,service_role;
grant execute on function public.submit_offline_run(uuid,uuid,uuid,text,text[],uuid) to authenticated;

create function private.list_offline_runs_impl(p_workspace uuid,p_thread uuid,p_limit integer)
returns jsonb language plpgsql stable security definer set search_path=''
as $$
declare a uuid:=private.offline_actor(p_workspace);
begin
  if p_limit is null or p_limit not between 1 and 50 then raise exception 'Invalid limit' using errcode='22023'; end if;
  if p_thread is not null and not exists(select 1 from private.offline_threads where id=p_thread and workspace_id=p_workspace and actor_id=a) then
    raise exception 'Forbidden' using errcode='42501';
  end if;
  return coalesce((select jsonb_agg(private.offline_run_projection(r) order by r.created_at,r.id)
    from (select * from private.offline_runs where workspace_id=p_workspace and actor_id=a
      and thread_id is not distinct from p_thread order by created_at desc,id desc limit p_limit) r),'[]'::jsonb);
end;
$$;
revoke all on function private.list_offline_runs_impl(uuid,uuid,integer) from public,anon,authenticated,service_role;
grant execute on function private.list_offline_runs_impl(uuid,uuid,integer) to authenticated;
create function public.list_offline_runs(p_workspace uuid,p_thread uuid,p_limit integer)
returns jsonb language sql stable security invoker set search_path=''
as $$ select private.list_offline_runs_impl(p_workspace,p_thread,p_limit) $$;
revoke all on function public.list_offline_runs(uuid,uuid,integer) from public,anon,authenticated,service_role;
grant execute on function public.list_offline_runs(uuid,uuid,integer) to authenticated;

create function private.read_offline_run_impl(p_workspace uuid,p_id uuid)
returns jsonb language plpgsql stable security definer set search_path=''
as $$
declare a uuid:=private.offline_actor(p_workspace); r private.offline_runs%rowtype;
begin
  select * into r from private.offline_runs where id=p_id and workspace_id=p_workspace and actor_id=a;
  if not found then raise exception 'Forbidden' using errcode='42501'; end if;
  return private.offline_run_projection(r);
end;
$$;
revoke all on function private.read_offline_run_impl(uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function private.read_offline_run_impl(uuid,uuid) to authenticated;
create function public.read_offline_run(p_workspace uuid,p_id uuid)
returns jsonb language sql stable security invoker set search_path=''
as $$ select private.read_offline_run_impl(p_workspace,p_id) $$;
revoke all on function public.read_offline_run(uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function public.read_offline_run(uuid,uuid) to authenticated;

create function private.cancel_offline_lane_impl(p_workspace uuid,p_id uuid,p_model text)
returns text language plpgsql security definer set search_path=''
as $$
declare a uuid:=private.offline_actor(p_workspace); j private.durable_jobs%rowtype;
begin
  select d.* into j from private.durable_jobs d join private.offline_runs r on r.id=d.id
    where r.id=p_id and r.workspace_id=p_workspace and r.actor_id=a and r.kind='comparison'
      and p_model=any(r.models) for update of d;
  if not found then raise exception 'Forbidden' using errcode='42501'; end if;
  if j.state not in ('queued','running') then return upper(j.state); end if;
  insert into private.offline_lane_cancellations(run_id,model_id) values(p_id,p_model) on conflict do nothing;
  return 'CANCEL_REQUESTED';
end;
$$;
revoke all on function private.cancel_offline_lane_impl(uuid,uuid,text) from public,anon,authenticated,service_role;
grant execute on function private.cancel_offline_lane_impl(uuid,uuid,text) to authenticated;
create function public.cancel_offline_lane(p_workspace uuid,p_id uuid,p_model text)
returns text language sql security invoker set search_path=''
as $$ select private.cancel_offline_lane_impl(p_workspace,p_id,p_model) $$;
revoke all on function public.cancel_offline_lane(uuid,uuid,text) from public,anon,authenticated,service_role;
grant execute on function public.cancel_offline_lane(uuid,uuid,text) to authenticated;

create function private.read_offline_job_context_impl(p_id uuid,p_worker uuid,p_fence bigint)
returns jsonb language plpgsql security definer set search_path=''
as $$
declare j private.durable_jobs%rowtype; r private.offline_runs%rowtype; history jsonb;
begin
  select * into j from private.durable_jobs where id=p_id for update;
  if not found or j.state<>'running' or j.worker_id is distinct from p_worker or j.fence is distinct from p_fence
    or j.lease_until<=clock_timestamp() or j.deadline<=clock_timestamp() or j.cancel_requested_at is not null
    or not private.job_actor_allowed(j.workspace_id,j.actor_id) then raise exception 'Lease lost' using errcode='42501'; end if;
  select * into r from private.offline_runs where id=p_id and workspace_id=j.workspace_id and actor_id=j.actor_id and kind=j.kind;
  if not found then raise exception 'Missing domain resource' using errcode='22023'; end if;
  select coalesce(jsonb_agg(m.payload order by m.at,m.id,m.position),'[]'::jsonb) into history from (
    select h.created_at as at,h.id,v.position,v.payload from (
      select latest.* from (
        select distinct on (x.root_id) x.id,x.root_id,x.created_at,x.prompt,d.result
        from private.offline_runs x join private.durable_jobs d on d.id=x.id
        where r.thread_id is not null and x.thread_id=r.thread_id and x.root_id<>r.root_id
          and x.created_at<=r.created_at and d.state='succeeded'
        order by x.root_id,x.created_at desc,x.id desc
      ) latest order by latest.created_at desc,latest.id desc limit 4
    ) h cross join lateral (values
      (1,jsonb_build_object('role','user','content',h.prompt)),
      (2,jsonb_build_object('role','assistant','content',h.result->'lanes'->0->>'text'))
    ) v(position,payload) where coalesce(v.payload->>'content','')<>''
  ) m;
  return jsonb_build_object('id',r.id,'workspace_id',r.workspace_id,'actor_id',r.actor_id,'models',r.models,
    'messages',history||jsonb_build_array(jsonb_build_object('role','user','content',r.prompt)),
    'cancelled_models',coalesce((select jsonb_agg(c.model_id order by c.model_id)
      from private.offline_lane_cancellations c where c.run_id=r.id),'[]'::jsonb));
end;
$$;
revoke all on function private.read_offline_job_context_impl(uuid,uuid,bigint) from public,anon,authenticated,service_role;
grant execute on function private.read_offline_job_context_impl(uuid,uuid,bigint) to service_role;
create function public.read_offline_job_context(p_id uuid,p_worker uuid,p_fence bigint)
returns jsonb language sql security invoker set search_path=''
as $$ select private.read_offline_job_context_impl(p_id,p_worker,p_fence) $$;
revoke all on function public.read_offline_job_context(uuid,uuid,bigint) from public,anon,authenticated,service_role;
grant execute on function public.read_offline_job_context(uuid,uuid,bigint) to service_role;

create function private.append_offline_delta_impl(p_id uuid,p_worker uuid,p_fence bigint,p_sequence integer,p_text text)
returns text language plpgsql security definer set search_path=''
as $$
declare j private.durable_jobs%rowtype; old text;
begin
  if p_sequence is null or p_sequence not between 1 and 128 or p_text is null or octet_length(p_text) not between 1 and 512 then
    raise exception 'Invalid delta' using errcode='22023';
  end if;
  select * into j from private.durable_jobs where id=p_id for update;
  if not found or j.kind<>'chat_response' or j.state<>'running' or j.worker_id is distinct from p_worker or j.fence is distinct from p_fence
    or j.lease_until<=clock_timestamp() or j.deadline<=clock_timestamp() or j.cancel_requested_at is not null
    or not private.job_actor_allowed(j.workspace_id,j.actor_id)
    or not exists(select 1 from private.offline_runs where id=p_id and kind='chat_response') then return 'LOST'; end if;
  select text into old from private.offline_deltas where run_id=p_id and fence=p_fence and sequence=p_sequence;
  if found then
    if old=p_text then return 'RECORDED'; end if;
    raise exception 'Delta conflict' using errcode='23505';
  end if;
  if p_sequence<>(select coalesce(max(sequence),0)+1 from private.offline_deltas where run_id=p_id and fence=p_fence) then
    raise exception 'Delta order' using errcode='22023';
  end if;
  insert into private.offline_deltas(run_id,fence,sequence,text) values(p_id,p_fence,p_sequence,p_text);
  return 'RECORDED';
end;
$$;
revoke all on function private.append_offline_delta_impl(uuid,uuid,bigint,integer,text) from public,anon,authenticated,service_role;
grant execute on function private.append_offline_delta_impl(uuid,uuid,bigint,integer,text) to service_role;
create function public.append_offline_delta(p_id uuid,p_worker uuid,p_fence bigint,p_sequence integer,p_text text)
returns text language sql security invoker set search_path=''
as $$ select private.append_offline_delta_impl(p_id,p_worker,p_fence,p_sequence,p_text) $$;
revoke all on function public.append_offline_delta(uuid,uuid,bigint,integer,text) from public,anon,authenticated,service_role;
grant execute on function public.append_offline_delta(uuid,uuid,bigint,integer,text) to service_role;
