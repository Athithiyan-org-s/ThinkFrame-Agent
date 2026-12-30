-- Persist validated hosted objective plans independently of planner response retention.
-- durable_jobs remains the sole execution and claim ledger.
begin;

create table private.gemini_objective_plans (
  root_id uuid primary key references private.durable_jobs(id) on delete cascade,
  workspace_id uuid not null references public.workspaces(id) on delete cascade,
  actor_id uuid not null references auth.users(id) on delete cascade,
  revision integer not null check (revision between 1 and 2147483646),
  manifest_digest text not null check (manifest_digest ~ '^[0-9a-f]{64}$'),
  manifest jsonb not null check (jsonb_typeof(manifest) = 'object'),
  plan jsonb not null check (jsonb_typeof(plan) = 'object'),
  plan_digest text not null check (plan_digest ~ '^[0-9a-f]{32}$'),
  created_at timestamptz not null default clock_timestamp(),
  updated_at timestamptz not null default clock_timestamp()
);
create index gemini_objective_plans_actor_idx
  on private.gemini_objective_plans(workspace_id,actor_id,updated_at desc);

alter table private.gemini_objective_plans enable row level security;
alter table private.gemini_objective_plans force row level security;
revoke all on private.gemini_objective_plans from public,anon,authenticated,service_role;

create function private.gemini_objective_plan_impl(
  p_workspace uuid,p_root uuid,p_action text,p_revision integer,
  p_manifest_digest text,p_manifest jsonb,p_plan jsonb
) returns jsonb
language plpgsql security definer set search_path='' as $$
declare
  v_actor uuid := auth.uid();
  v_run private.gemini_chat_runs%rowtype;
  v_state private.gemini_objective_plans%rowtype;
  v_count integer;
  v_unique integer;
  v_cycle boolean;
begin
  if v_actor is null or private.job_actor_allowed(p_workspace,v_actor) is not true then
    raise exception 'Forbidden' using errcode='42501';
  end if;
  if p_action='read' then
    select r.* into v_run
    from private.gemini_chat_runs r
    join private.durable_jobs j on j.id=r.id
    where r.id=p_root and r.workspace_id=p_workspace and r.actor_id=v_actor
      and r.expires_at>clock_timestamp()
    for share of r,j;
  else
    select r.* into v_run
    from private.gemini_chat_runs r
    join private.durable_jobs j on j.id=r.id
    where r.id=p_root and r.workspace_id=p_workspace and r.actor_id=v_actor
      and r.expires_at>clock_timestamp()
    for update of r,j;
  end if;
  if not found then
    raise exception 'Objective unavailable' using errcode='42501';
  end if;
  if p_manifest is null or jsonb_typeof(p_manifest) is distinct from 'object'
     or p_manifest is distinct from v_run.prompt::jsonb
     or p_manifest_digest is null or p_manifest_digest !~ '^[0-9a-f]{64}$' then
    raise exception 'Objective manifest changed' using errcode='40001';
  end if;

  if p_action='read' then
    select * into v_state from private.gemini_objective_plans
      where root_id=p_root and workspace_id=p_workspace and actor_id=v_actor;
    if not found then return null; end if;
    if v_state.manifest_digest<>p_manifest_digest or v_state.manifest is distinct from p_manifest then
      raise exception 'Objective plan binding changed' using errcode='40001';
    end if;
  elsif p_action='save' then
    if v_run.objective_stopped_at is not null then
      raise exception 'Objective stopped' using errcode='40001';
    end if;
    if p_revision is null or p_revision<0 or p_plan is null
       or jsonb_typeof(p_plan) is distinct from 'object'
       or not (p_plan ? 'tasks') or (p_plan - 'tasks') <> '{}'::jsonb
       or jsonb_typeof(p_plan->'tasks') is distinct from 'array' then
      raise exception 'Invalid objective plan' using errcode='22023';
    end if;
    if jsonb_array_length(p_plan->'tasks')>3 then
      raise exception 'Objective plan exceeds specialist limit' using errcode='22023';
    end if;
    if exists (
      select 1 from jsonb_array_elements(p_plan->'tasks') as task(value)
      where jsonb_typeof(task.value) is distinct from 'object'
        or (task.value - 'id' - 'role' - 'objective' - 'after') <> '{}'::jsonb
        or coalesce(task.value->>'id','') !~ '^[a-z][a-z0-9_-]{0,23}$'
        or task.value->>'id'='answer'
        or coalesce(task.value->>'role','') not in ('analyze','outline','compose','critique')
        or length(btrim(coalesce(task.value->>'objective',''))) not between 1 and 220
        or jsonb_typeof(task.value->'after') is distinct from 'array'
        or case when jsonb_typeof(task.value->'after')='array'
                then jsonb_array_length(task.value->'after')>2 else false end
    ) then
      raise exception 'Invalid objective task' using errcode='22023';
    end if;
    select count(*),count(distinct value->>'id')
      into v_count,v_unique from jsonb_array_elements(p_plan->'tasks');
    if v_count<>v_unique then
      raise exception 'Duplicate objective task' using errcode='22023';
    end if;
    if exists (
      select 1
      from jsonb_array_elements(p_plan->'tasks') as task(value)
      cross join lateral jsonb_array_elements_text(task.value->'after') as dependency(value)
      where dependency.value !~ '^[a-z][a-z0-9_-]{0,23}$'
        or dependency.value=task.value->>'id'
        or not exists (
          select 1 from jsonb_array_elements(p_plan->'tasks') as target(value)
          where target.value->>'id'=dependency.value
        )
    ) then
      raise exception 'Invalid objective dependency' using errcode='22023';
    end if;
    with recursive edges(source,target) as (
      select task.value->>'id',dependency.value
      from jsonb_array_elements(p_plan->'tasks') as task(value)
      cross join lateral jsonb_array_elements_text(task.value->'after') as dependency(value)
    ), reach(source,target) as (
      select source,target from edges
      union
      select reach.source,edges.target from reach join edges on edges.source=reach.target
    )
    select exists(select 1 from reach where source=target) into v_cycle;
    if v_cycle then
      raise exception 'Cyclic objective plan' using errcode='22023';
    end if;

    if p_revision=0 then
      insert into private.gemini_objective_plans(
        root_id,workspace_id,actor_id,revision,manifest_digest,manifest,plan,plan_digest
      ) values(
        p_root,p_workspace,v_actor,1,p_manifest_digest,p_manifest,p_plan,md5(p_plan::text)
      ) on conflict(root_id) do nothing
      returning * into v_state;
      if not found then
        select * into v_state from private.gemini_objective_plans
          where root_id=p_root for update;
        if not found or v_state.manifest_digest<>p_manifest_digest
           or v_state.manifest is distinct from p_manifest or v_state.plan is distinct from p_plan then
          raise exception 'Objective plan revision conflict' using errcode='40001';
        end if;
      end if;
    else
      select * into v_state from private.gemini_objective_plans
        where root_id=p_root for update;
      if not found or v_state.manifest_digest<>p_manifest_digest
         or v_state.manifest is distinct from p_manifest then
        raise exception 'Objective plan unavailable' using errcode='40001';
      end if;
      if v_state.plan is distinct from p_plan then
        if v_state.revision<>p_revision then
          raise exception 'Objective plan revision conflict' using errcode='40001';
        end if;
        update private.gemini_objective_plans set
          plan=p_plan,plan_digest=md5(p_plan::text),revision=revision+1,
          updated_at=clock_timestamp()
        where root_id=p_root returning * into v_state;
      end if;
    end if;
  else
    raise exception 'Invalid objective plan action' using errcode='22023';
  end if;

  return jsonb_build_object(
    'root_id',v_state.root_id,'workspace_id',v_state.workspace_id,'actor_id',v_state.actor_id,
    'revision',v_state.revision,'manifest_digest',v_state.manifest_digest,
    'manifest',v_state.manifest,'plan',v_state.plan,'plan_digest',v_state.plan_digest
  );
end $$;

revoke all on function private.gemini_objective_plan_impl(uuid,uuid,text,integer,text,jsonb,jsonb)
  from public,anon,authenticated,service_role;
grant usage on schema private to authenticated;
grant execute on function private.gemini_objective_plan_impl(uuid,uuid,text,integer,text,jsonb,jsonb)
  to authenticated;

create function public.gemini_objective_plan(
  p_workspace uuid,p_root uuid,p_action text,p_revision integer,
  p_manifest_digest text,p_manifest jsonb,p_plan jsonb
) returns jsonb
language sql security invoker set search_path='' as $$
  select private.gemini_objective_plan_impl(
    p_workspace,p_root,p_action,p_revision,p_manifest_digest,p_manifest,p_plan
  )
$$;
revoke all on function public.gemini_objective_plan(uuid,uuid,text,integer,text,jsonb,jsonb)
  from public,anon,service_role;
grant execute on function public.gemini_objective_plan(uuid,uuid,text,integer,text,jsonb,jsonb)
  to authenticated;
commit;
