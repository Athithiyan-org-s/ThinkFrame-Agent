begin;

-- Immutable, actor-bound runs of fixed, pure tools. The queue remains the
-- authority for claim, cancellation, lease, and result. No external effects.
create table private.tool_workflow_runs (
  id uuid primary key references private.durable_jobs(id) on delete cascade,
  workspace_id uuid not null,
  actor_id uuid not null,
  plan jsonb not null check (jsonb_typeof(plan)='array' and octet_length(plan::text)<=32768),
  created_at timestamptz not null default clock_timestamp()
);
alter table private.tool_workflow_runs enable row level security;
alter table private.tool_workflow_runs force row level security;
revoke all on private.tool_workflow_runs from public,anon,authenticated,service_role;

create function private.submit_tool_workflow_impl(p_id uuid,p_workspace uuid,p_plan jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  actor uuid:=auth.uid(); j private.durable_jobs%rowtype; r private.tool_workflow_runs%rowtype;
  node jsonb; identifiers text[]:=array[]::text[]; node_id text; dependency text;
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor) then
    raise exception 'Forbidden' using errcode='42501';
  end if;
  if p_id is null or p_plan is null or jsonb_typeof(p_plan)<>'array'
    or octet_length(p_plan::text)>32768 then
    raise exception 'Invalid workflow' using errcode='22023';
  end if;
  if jsonb_array_length(p_plan) not between 1 and 8 then
    raise exception 'Invalid workflow length' using errcode='22023';
  end if;
  -- A workflow is an ordered DAG: references may only point to prior nodes.
  for node in select value from jsonb_array_elements(p_plan) loop
    if jsonb_typeof(node)<>'object' then
      raise exception 'Invalid workflow node' using errcode='22023';
    end if;
    node_id:=node->>'id';
    dependency:=node->>'from_node';
    if jsonb_typeof(node->'id') is distinct from 'string'
      or node_id !~ '^[a-z][a-z0-9_-]{0,39}$' or node_id=any(identifiers)
      or jsonb_typeof(node->'tool') is distinct from 'string'
      or node->>'tool' not in ('text_stats','sha256','json_keys')
      or (node-'id'-'tool'-'input'-'from_node')<>'{}'::jsonb then
      raise exception 'Invalid workflow node' using errcode='22023';
    end if;
    if node ? 'input' then
      if node ? 'from_node' or jsonb_typeof(node->'input') is distinct from 'string'
        or octet_length(node->>'input')>8192 then
        raise exception 'Invalid workflow input' using errcode='22023';
      end if;
    elsif jsonb_typeof(node->'from_node') is distinct from 'string'
      or not dependency=any(identifiers) then
      raise exception 'Invalid workflow dependency' using errcode='22023';
    end if;
    identifiers:=array_append(identifiers,node_id);
  end loop;
  perform pg_advisory_xact_lock(hashtextextended(p_id::text,0));
  select * into r from private.tool_workflow_runs where id=p_id;
  if found then
    if (r.workspace_id,r.actor_id,r.plan) is distinct from (p_workspace,actor,p_plan) then
      raise exception 'Workflow conflict' using errcode='23505';
    end if;
    select * into strict j from private.durable_jobs where id=p_id;
    return private.job_projection(j);
  end if;
  perform pg_advisory_xact_lock(hashtextextended(p_workspace::text||actor::text,3));
  if (select count(*) from private.tool_workflow_runs
      where workspace_id=p_workspace and actor_id=actor and created_at>clock_timestamp()-interval '1 hour')>=20
    or (select count(*) from private.durable_jobs
        where workspace_id=p_workspace and actor_id=actor and kind='workflow_run'
          and state in ('queued','running'))>=4 then
    raise exception 'Workflow capacity reached' using errcode='22023';
  end if;
  perform private.enqueue_durable_job_impl(p_id,p_workspace,actor,'workflow_run',p_id,
    clock_timestamp()+interval '5 minutes',3);
  insert into private.tool_workflow_runs(id,workspace_id,actor_id,plan)
    values(p_id,p_workspace,actor,p_plan);
  select * into strict j from private.durable_jobs where id=p_id;
  return private.job_projection(j);
end $$;
revoke all on function private.submit_tool_workflow_impl(uuid,uuid,jsonb) from public,anon,authenticated,service_role;
grant execute on function private.submit_tool_workflow_impl(uuid,uuid,jsonb) to authenticated;
create function public.submit_tool_workflow(p_id uuid,p_workspace uuid,p_plan jsonb)
returns jsonb language sql security invoker set search_path='' as $$
  select private.submit_tool_workflow_impl(p_id,p_workspace,p_plan)
$$;
revoke all on function public.submit_tool_workflow(uuid,uuid,jsonb) from public,anon,authenticated,service_role;
grant execute on function public.submit_tool_workflow(uuid,uuid,jsonb) to authenticated;

create function private.read_tool_workflow_impl(p_id uuid,p_workspace uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); j private.durable_jobs%rowtype;
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor) then
    raise exception 'Forbidden' using errcode='42501';
  end if;
  select q.* into j from private.durable_jobs q join private.tool_workflow_runs r on r.id=q.id
    where q.id=p_id and q.workspace_id=p_workspace and q.actor_id=actor and q.kind='workflow_run'
      and r.workspace_id=q.workspace_id and r.actor_id=q.actor_id;
  if not found then raise exception 'Forbidden' using errcode='42501'; end if;
  return private.job_projection(j);
end $$;
revoke all on function private.read_tool_workflow_impl(uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function private.read_tool_workflow_impl(uuid,uuid) to authenticated;
create function public.read_tool_workflow(p_id uuid,p_workspace uuid)
returns jsonb language sql security invoker set search_path='' as $$
  select private.read_tool_workflow_impl(p_id,p_workspace)
$$;
revoke all on function public.read_tool_workflow(uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function public.read_tool_workflow(uuid,uuid) to authenticated;

create function private.read_tool_workflow_context_impl(p_id uuid,p_worker uuid,p_fence bigint)
returns jsonb language plpgsql security definer set search_path='' as $$
declare j private.durable_jobs%rowtype; r private.tool_workflow_runs%rowtype;
begin
  select * into j from private.durable_jobs where id=p_id for update;
  if not found or j.kind<>'workflow_run' or j.resource_id<>j.id or j.state<>'running'
    or j.worker_id is distinct from p_worker or j.fence is distinct from p_fence
    or j.lease_until<=clock_timestamp() or j.deadline<=clock_timestamp()
    or j.cancel_requested_at is not null or not private.job_actor_allowed(j.workspace_id,j.actor_id) then
    raise exception 'Lease lost' using errcode='42501';
  end if;
  select * into r from private.tool_workflow_runs
    where id=p_id and workspace_id=j.workspace_id and actor_id=j.actor_id;
  if not found then raise exception 'Workflow unavailable' using errcode='42501'; end if;
  return jsonb_build_object('id',r.id,'workspace_id',r.workspace_id,'actor_id',r.actor_id,'plan',r.plan);
end $$;
revoke all on function private.read_tool_workflow_context_impl(uuid,uuid,bigint) from public,anon,authenticated,service_role;
grant execute on function private.read_tool_workflow_context_impl(uuid,uuid,bigint) to service_role;
create function public.read_tool_workflow_context(p_id uuid,p_worker uuid,p_fence bigint)
returns jsonb language sql security invoker set search_path='' as $$
  select private.read_tool_workflow_context_impl(p_id,p_worker,p_fence)
$$;
revoke all on function public.read_tool_workflow_context(uuid,uuid,bigint) from public,anon,authenticated,service_role;
grant execute on function public.read_tool_workflow_context(uuid,uuid,bigint) to service_role;
commit;
