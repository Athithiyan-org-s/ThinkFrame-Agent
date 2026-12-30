-- Synthetic-only versioned agents and runs; use the existing durable queue.
create table private.offline_agent_versions (
  id uuid not null, version integer not null check (version between 1 and 20),
  workspace_id uuid not null references public.workspaces(id) on delete cascade,
  actor_id uuid not null references auth.users(id) on delete cascade,
  title text not null check(length(btrim(title)) between 1 and 120),
  instructions text not null check(octet_length(instructions) between 1 and 2000),
  model text not null check(model in ('fixture/alpha','fixture/beta','fixture/slow')),
  step_limit integer not null check(step_limit between 1 and 25),
  unit_limit integer not null check(unit_limit between 1024 and 65536),
  timeout_seconds integer not null check(timeout_seconds between 10 and 120),
  created_at timestamptz not null default clock_timestamp(),
  primary key(id,version), unique(id,version,workspace_id,actor_id)
);
create index offline_agent_versions_scope on private.offline_agent_versions(workspace_id,actor_id,id,version desc);
create table private.offline_agent_runs (
  id uuid primary key references private.durable_jobs(id) on delete cascade,
  workspace_id uuid not null references public.workspaces(id) on delete cascade,
  actor_id uuid not null references auth.users(id) on delete cascade,
  agent_id uuid not null, agent_version integer not null,
  prompt text not null check(octet_length(prompt) between 1 and 4000 and length(btrim(prompt))>0),
  created_at timestamptz not null default clock_timestamp(),
  foreign key(agent_id,agent_version,workspace_id,actor_id)
    references private.offline_agent_versions(id,version,workspace_id,actor_id) on delete cascade
);
create index offline_agent_runs_scope on private.offline_agent_runs(workspace_id,actor_id,agent_id,created_at desc);
create table private.offline_agent_steps (
  run_id uuid not null references private.offline_agent_runs(id) on delete cascade,
  fence bigint not null, sequence integer not null check(sequence between 1 and 3),
  action text not null check(action in ('draft','review','finalize')),
  text text not null check(octet_length(text) between 1 and 1024),
  input_units integer not null check(input_units between 1 and 65536),
  output_units integer not null check(output_units=octet_length(text)),
  primary key(run_id,fence,sequence)
);
alter table private.offline_agent_versions enable row level security;
alter table private.offline_agent_versions force row level security;
revoke all on private.offline_agent_versions from public,anon,authenticated,service_role;
alter table private.offline_agent_runs enable row level security;
alter table private.offline_agent_runs force row level security;
revoke all on private.offline_agent_runs from public,anon,authenticated,service_role;
alter table private.offline_agent_steps enable row level security;
alter table private.offline_agent_steps force row level security;
revoke all on private.offline_agent_steps from public,anon,authenticated,service_role;

create function private.agent_definition_projection(a private.offline_agent_versions)
returns jsonb language sql stable security invoker set search_path=''
as $$ select to_jsonb(a)-'actor_id' $$;
revoke all on function private.agent_definition_projection(private.offline_agent_versions) from public,anon,authenticated,service_role;
create function private.agent_run_projection(r private.offline_agent_runs)
returns jsonb language sql stable security invoker set search_path=''
as $$
 select (to_jsonb(r)-'actor_id')||jsonb_build_object('state',j.state,'attempt',j.attempt,
  'cancel_requested',j.cancel_requested_at is not null,'result',j.result,'error_code',j.error_code,
  'steps',coalesce((select jsonb_agg(to_jsonb(s)-'run_id'-'fence' order by s.sequence)
    from private.offline_agent_steps s where s.run_id=(r).id and s.fence=j.fence),'[]'::jsonb))
 from private.durable_jobs j where j.id=(r).id
$$;
revoke all on function private.agent_run_projection(private.offline_agent_runs) from public,anon,authenticated,service_role;

create function private.save_offline_agent_impl(p_workspace uuid,p_id uuid,p_expected_version integer,p_title text,p_instructions text,p_model text,p_step_limit integer,p_unit_limit integer,p_timeout integer)
returns jsonb language plpgsql volatile security definer set search_path=''
as $$
declare a uuid:=private.offline_actor(p_workspace); v private.offline_agent_versions%rowtype;
begin
  if p_id is null or p_expected_version is null or p_expected_version not between 0 and 19
    or p_title is null or length(btrim(p_title)) not between 1 and 120
    or p_instructions is null or octet_length(p_instructions) not between 1 and 2000 or length(btrim(p_instructions))=0
    or p_model is null or p_model not in ('fixture/alpha','fixture/beta','fixture/slow')
    or p_step_limit is null or p_step_limit not between 1 and 25
    or p_unit_limit is null or p_unit_limit not between 1024 and 65536
    or p_timeout is null or p_timeout not between 10 and 120 then
    raise exception 'Invalid agent definition' using errcode='22023';
  end if;
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_workspace::text||a::text,0));
  -- Global identifier lock prevents competing actors from creating distinct versions of the same identifier.
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('agent:'||p_id::text,0));
  select * into v from private.offline_agent_versions where id=p_id order by version desc limit 1 for update;
  if found then
    if (v.workspace_id,v.actor_id) is distinct from (p_workspace,a) then raise exception 'Forbidden' using errcode='42501'; end if;
    if v.version=p_expected_version+1 and (v.title,v.instructions,v.model,v.step_limit,v.unit_limit,v.timeout_seconds)
      is not distinct from (btrim(p_title),p_instructions,p_model,p_step_limit,p_unit_limit,p_timeout) then
      return private.agent_definition_projection(v);
    end if;
    if v.version<>p_expected_version then raise exception 'Agent version conflict' using errcode='23505'; end if;
  elsif p_expected_version<>0 then raise exception 'Agent version conflict' using errcode='23505';
  elsif (select count(*) from private.offline_agent_versions where workspace_id=p_workspace and actor_id=a and version=1)>=50 then
    raise exception 'Agent limit' using errcode='22023';
  end if;
  insert into private.offline_agent_versions(id,version,workspace_id,actor_id,title,instructions,model,step_limit,unit_limit,timeout_seconds)
    values(p_id,p_expected_version+1,p_workspace,a,btrim(p_title),p_instructions,p_model,p_step_limit,p_unit_limit,p_timeout)
    returning * into v;
  return private.agent_definition_projection(v);
end;
$$;
revoke all on function private.save_offline_agent_impl(uuid,uuid,integer,text,text,text,integer,integer,integer) from public,anon,authenticated,service_role;
grant execute on function private.save_offline_agent_impl(uuid,uuid,integer,text,text,text,integer,integer,integer) to authenticated;
create function public.save_offline_agent(p_workspace uuid,p_id uuid,p_expected_version integer,p_title text,p_instructions text,p_model text,p_step_limit integer,p_unit_limit integer,p_timeout integer)
returns jsonb language sql volatile security invoker set search_path=''
as $$ select private.save_offline_agent_impl(p_workspace,p_id,p_expected_version,p_title,p_instructions,p_model,p_step_limit,p_unit_limit,p_timeout) $$;
revoke all on function public.save_offline_agent(uuid,uuid,integer,text,text,text,integer,integer,integer) from public,anon,authenticated,service_role;
grant execute on function public.save_offline_agent(uuid,uuid,integer,text,text,text,integer,integer,integer) to authenticated;

create function private.list_offline_agents_impl(p_workspace uuid)
returns jsonb language plpgsql stable security definer set search_path=''
as $$
declare a uuid:=private.offline_actor(p_workspace);
begin
  return coalesce((select jsonb_agg(private.agent_definition_projection(v) order by v.created_at desc,v.id)
    from (select distinct on(id) * from private.offline_agent_versions
      where workspace_id=p_workspace and actor_id=a order by id,version desc) v),'[]'::jsonb);
end;
$$;
revoke all on function private.list_offline_agents_impl(uuid) from public,anon,authenticated,service_role;
grant execute on function private.list_offline_agents_impl(uuid) to authenticated;
create function public.list_offline_agents(p_workspace uuid)
returns jsonb language sql stable security invoker set search_path=''
as $$ select private.list_offline_agents_impl(p_workspace) $$;
revoke all on function public.list_offline_agents(uuid) from public,anon,authenticated,service_role;
grant execute on function public.list_offline_agents(uuid) to authenticated;

create function private.submit_offline_agent_run_impl(p_workspace uuid,p_id uuid,p_agent uuid,p_version integer,p_prompt text)
returns jsonb language plpgsql volatile security definer set search_path=''
as $$
declare a uuid:=private.offline_actor(p_workspace); v private.offline_agent_versions%rowtype; r private.offline_agent_runs%rowtype;
begin
  if p_id is null or p_agent is null or p_version is null or p_prompt is null or octet_length(p_prompt)>4000 or length(btrim(p_prompt))=0 then
    raise exception 'Invalid agent run' using errcode='22023';
  end if;
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_workspace::text||a::text,0));
  select * into r from private.offline_agent_runs where id=p_id;
  if found then
    if (r.workspace_id,r.actor_id,r.agent_id,r.agent_version,r.prompt)
      is distinct from (p_workspace,a,p_agent,p_version,p_prompt) then raise exception 'Agent run conflict' using errcode='23505'; end if;
    return private.agent_run_projection(r);
  end if;
  select * into v from private.offline_agent_versions where id=p_agent and version=p_version and workspace_id=p_workspace and actor_id=a;
  if not found then raise exception 'Forbidden' using errcode='42501'; end if;
  if (select count(*) from private.offline_agent_runs x join private.durable_jobs j on j.id=x.id
      where x.workspace_id=p_workspace and x.actor_id=a and j.state in ('queued','running'))>=4
    or (select count(*) from private.offline_agent_runs where workspace_id=p_workspace and actor_id=a)>=200 then
    raise exception 'Agent run limit' using errcode='22023';
  end if;
  perform private.enqueue_durable_job_impl(p_id,p_workspace,a,'agent_run',p_id,clock_timestamp()+make_interval(secs=>v.timeout_seconds),2);
  insert into private.offline_agent_runs(id,workspace_id,actor_id,agent_id,agent_version,prompt)
    values(p_id,p_workspace,a,p_agent,p_version,p_prompt) returning * into r;
  return private.agent_run_projection(r);
end;
$$;
revoke all on function private.submit_offline_agent_run_impl(uuid,uuid,uuid,integer,text) from public,anon,authenticated,service_role;
grant execute on function private.submit_offline_agent_run_impl(uuid,uuid,uuid,integer,text) to authenticated;
create function public.submit_offline_agent_run(p_workspace uuid,p_id uuid,p_agent uuid,p_version integer,p_prompt text)
returns jsonb language sql volatile security invoker set search_path=''
as $$ select private.submit_offline_agent_run_impl(p_workspace,p_id,p_agent,p_version,p_prompt) $$;
revoke all on function public.submit_offline_agent_run(uuid,uuid,uuid,integer,text) from public,anon,authenticated,service_role;
grant execute on function public.submit_offline_agent_run(uuid,uuid,uuid,integer,text) to authenticated;

create function private.list_offline_agent_runs_impl(p_workspace uuid,p_agent uuid)
returns jsonb language plpgsql stable security definer set search_path=''
as $$
declare a uuid:=private.offline_actor(p_workspace);
begin
  if not exists(select 1 from private.offline_agent_versions where id=p_agent and workspace_id=p_workspace and actor_id=a) then
    raise exception 'Forbidden' using errcode='42501';
  end if;
  return coalesce((select jsonb_agg(private.agent_run_projection(r) order by r.created_at desc,r.id)
    from (select * from private.offline_agent_runs where workspace_id=p_workspace and actor_id=a and agent_id=p_agent
      order by created_at desc,id limit 20) r),'[]'::jsonb);
end;
$$;
revoke all on function private.list_offline_agent_runs_impl(uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function private.list_offline_agent_runs_impl(uuid,uuid) to authenticated;
create function public.list_offline_agent_runs(p_workspace uuid,p_agent uuid)
returns jsonb language sql stable security invoker set search_path=''
as $$ select private.list_offline_agent_runs_impl(p_workspace,p_agent) $$;
revoke all on function public.list_offline_agent_runs(uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function public.list_offline_agent_runs(uuid,uuid) to authenticated;

create function private.read_offline_agent_run_impl(p_workspace uuid,p_id uuid)
returns jsonb language plpgsql stable security definer set search_path=''
as $$
declare a uuid:=private.offline_actor(p_workspace); r private.offline_agent_runs%rowtype;
begin
  select * into r from private.offline_agent_runs where id=p_id and workspace_id=p_workspace and actor_id=a;
  if not found then raise exception 'Forbidden' using errcode='42501'; end if;
  return private.agent_run_projection(r);
end;
$$;
revoke all on function private.read_offline_agent_run_impl(uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function private.read_offline_agent_run_impl(uuid,uuid) to authenticated;
create function public.read_offline_agent_run(p_workspace uuid,p_id uuid)
returns jsonb language sql stable security invoker set search_path=''
as $$ select private.read_offline_agent_run_impl(p_workspace,p_id) $$;
revoke all on function public.read_offline_agent_run(uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function public.read_offline_agent_run(uuid,uuid) to authenticated;

create function private.require_agent_lease(p_id uuid,p_worker uuid,p_fence bigint)
returns private.durable_jobs language plpgsql security invoker set search_path=''
as $$
declare j private.durable_jobs%rowtype;
begin
  select * into j from private.durable_jobs where id=p_id for update;
  if not found or j.kind<>'agent_run' or j.resource_id<>p_id or j.state<>'running'
    or j.worker_id is distinct from p_worker or j.fence is distinct from p_fence
    or j.lease_until<=clock_timestamp() or j.deadline<=clock_timestamp()
    or j.cancel_requested_at is not null or not private.job_actor_allowed(j.workspace_id,j.actor_id) then
    raise exception 'Lease lost' using errcode='42501';
  end if;
  return j;
end;
$$;
revoke all on function private.require_agent_lease(uuid,uuid,bigint) from public,anon,authenticated,service_role;

create function private.read_offline_agent_context_impl(p_id uuid,p_worker uuid,p_fence bigint)
returns jsonb language plpgsql volatile security definer set search_path=''
as $$
declare j private.durable_jobs:=private.require_agent_lease(p_id,p_worker,p_fence); r private.offline_agent_runs%rowtype; v private.offline_agent_versions%rowtype;
begin
  select * into r from private.offline_agent_runs where id=p_id and workspace_id=j.workspace_id and actor_id=j.actor_id;
  if not found then raise exception 'Missing agent resource' using errcode='22023'; end if;
  select * into v from private.offline_agent_versions where id=r.agent_id and version=r.agent_version and workspace_id=r.workspace_id and actor_id=r.actor_id;
  if not found then raise exception 'Missing agent version' using errcode='22023'; end if;
  return jsonb_build_object('id',r.id,'workspace_id',r.workspace_id,'actor_id',r.actor_id,'prompt',r.prompt,'definition',private.agent_definition_projection(v));
end;
$$;
revoke all on function private.read_offline_agent_context_impl(uuid,uuid,bigint) from public,anon,authenticated,service_role;
grant execute on function private.read_offline_agent_context_impl(uuid,uuid,bigint) to service_role;
create function public.read_offline_agent_context(p_id uuid,p_worker uuid,p_fence bigint)
returns jsonb language sql volatile security invoker set search_path=''
as $$ select private.read_offline_agent_context_impl(p_id,p_worker,p_fence) $$;
revoke all on function public.read_offline_agent_context(uuid,uuid,bigint) from public,anon,authenticated,service_role;
grant execute on function public.read_offline_agent_context(uuid,uuid,bigint) to service_role;

create function private.append_offline_agent_step_impl(p_id uuid,p_worker uuid,p_fence bigint,p_sequence integer,p_action text,p_text text,p_input_units integer,p_output_units integer)
returns text language plpgsql volatile security definer set search_path=''
as $$
declare j private.durable_jobs:=private.require_agent_lease(p_id,p_worker,p_fence); v private.offline_agent_versions%rowtype; previous private.offline_agent_steps%rowtype;
begin
  select d.* into v from private.offline_agent_runs r join private.offline_agent_versions d
    on d.id=r.agent_id and d.version=r.agent_version and d.workspace_id=r.workspace_id and d.actor_id=r.actor_id
    where r.id=p_id and r.workspace_id=j.workspace_id and r.actor_id=j.actor_id;
  if not found or p_sequence is null or p_sequence not between 1 and least(3,v.step_limit)
    or p_action is distinct from (array['draft','review','finalize'])[p_sequence]
    or p_text is null or octet_length(p_text) not between 1 and 1024
    or p_input_units is null or p_input_units not between 1 and 65536 or p_output_units is distinct from octet_length(p_text) then
    raise exception 'Invalid agent step' using errcode='22023';
  end if;
  select * into previous from private.offline_agent_steps where run_id=p_id and fence=p_fence and sequence=p_sequence;
  if found then
    if (previous.action,previous.text,previous.input_units,previous.output_units)
      is not distinct from (p_action,p_text,p_input_units,p_output_units) then return 'RECORDED'; end if;
    raise exception 'Agent step conflict' using errcode='23505';
  end if;
  if p_sequence<>(select coalesce(max(sequence),0)+1 from private.offline_agent_steps where run_id=p_id and fence=p_fence)
    or p_input_units+p_output_units+(select coalesce(sum(input_units+output_units),0) from private.offline_agent_steps where run_id=p_id and fence=p_fence)>v.unit_limit then
    raise exception 'Agent budget or sequence' using errcode='22023';
  end if;
  insert into private.offline_agent_steps(run_id,fence,sequence,action,text,input_units,output_units)
    values(p_id,p_fence,p_sequence,p_action,p_text,p_input_units,p_output_units);
  return 'RECORDED';
end;
$$;
revoke all on function private.append_offline_agent_step_impl(uuid,uuid,bigint,integer,text,text,integer,integer) from public,anon,authenticated,service_role;
grant execute on function private.append_offline_agent_step_impl(uuid,uuid,bigint,integer,text,text,integer,integer) to service_role;
create function public.append_offline_agent_step(p_id uuid,p_worker uuid,p_fence bigint,p_sequence integer,p_action text,p_text text,p_input_units integer,p_output_units integer)
returns text language sql volatile security invoker set search_path=''
as $$ select private.append_offline_agent_step_impl(p_id,p_worker,p_fence,p_sequence,p_action,p_text,p_input_units,p_output_units) $$;
revoke all on function public.append_offline_agent_step(uuid,uuid,bigint,integer,text,text,integer,integer) from public,anon,authenticated,service_role;
grant execute on function public.append_offline_agent_step(uuid,uuid,bigint,integer,text,text,integer,integer) to service_role;
