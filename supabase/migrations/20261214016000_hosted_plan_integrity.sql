-- Forward repair of the optional hosted plan checkpoint. A checkpoint is
-- advisory; the Python reader re-derives it from independently released
-- evidence. No grant, new queue, budget authority or provider call is created.
begin;
alter table private.gemini_objective_plans drop constraint if exists gemini_objective_plans_plan_digest_check;
update private.gemini_objective_plans set plan_digest=encode(sha256(convert_to(plan::text,'UTF8')),'hex');
alter table private.gemini_objective_plans add constraint gemini_objective_plans_plan_digest_check
  check(plan_digest ~ '^[0-9a-f]{64}$');
create or replace function private.gemini_objective_plan_impl(
  p_workspace uuid,p_root uuid,p_action text,p_revision integer,
  p_manifest_digest text,p_manifest jsonb,p_plan jsonb
) returns jsonb
language plpgsql security definer set search_path='' as $$
declare
  v_actor uuid := auth.uid();
  v_run private.gemini_chat_runs%rowtype;
  v_job private.durable_jobs%rowtype;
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
    where r.id=p_root and j.workspace_id=p_workspace and j.actor_id=v_actor
      and j.kind='gemini_chat' and j.state='succeeded'
      and r.expires_at>clock_timestamp()
    for share of r,j;
  else
    select r.* into v_run
    from private.gemini_chat_runs r
    join private.durable_jobs j on j.id=r.id
    where r.id=p_root and j.workspace_id=p_workspace and j.actor_id=v_actor
      and j.kind='gemini_chat' and j.state='succeeded'
      and r.expires_at>clock_timestamp()
    for update of r,j;
  end if;
  if not found then
    raise exception 'Objective unavailable' using errcode='42501';
  end if;
  select * into strict v_job from private.durable_jobs where id=p_root;
  if private.gemini_chat_projection(v_job,v_run)->>'answer_state' is distinct from 'available' then
    raise exception 'Released planner evidence required' using errcode='42501';
  end if;
  if p_manifest is null or jsonb_typeof(p_manifest) is distinct from 'object'
     or p_manifest->>'schema' is distinct from 'thinkframe.objective.v1'
     or p_manifest->>'root' is distinct from p_root::text
     or p_manifest->>'node' is not distinct from 'answer'
     or p_manifest is distinct from v_run.prompt::jsonb
     or p_manifest_digest is distinct from encode(sha256(convert_to(v_run.prompt,'UTF8')),'hex') then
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
    if jsonb_array_length(p_plan->'tasks') > (
      case when p_manifest->>'node' = 'plan' then 2 else 3 end
    ) then
      raise exception 'Objective plan exceeds specialist limit' using errcode='22023';
    end if;
    if exists (
      select 1 from jsonb_array_elements(p_plan->'tasks') as task(value)
      where jsonb_typeof(task.value) is distinct from 'object'
        or (task.value - 'id' - 'role' - 'objective' - 'after') <> '{}'::jsonb
        or coalesce(task.value->>'id','') !~ '^[a-z][a-z0-9_-]{0,23}$'
        or task.value->>'id' in ('answer','plan')
        or jsonb_typeof(task.value->'objective') is distinct from 'string'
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
        p_root,p_workspace,v_actor,1,p_manifest_digest,p_manifest,p_plan,encode(sha256(convert_to(p_plan::text,'UTF8')),'hex')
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
        -- Revisions are append-only: never change or remove a prior assignment.
        if v_state.revision<>p_revision
          or jsonb_array_length(p_plan->'tasks')<>jsonb_array_length(v_state.plan->'tasks')+1
          or exists(select 1 from jsonb_array_elements(v_state.plan->'tasks') with ordinality as previous(task,position)
            where (p_plan->'tasks'->((previous.position-1)::int)) is distinct from previous.task) then
          raise exception 'Objective plan revision conflict' using errcode='40001';
        end if;
        update private.gemini_objective_plans set
          plan=p_plan,plan_digest=encode(sha256(convert_to(p_plan::text,'UTF8')),'hex'),revision=revision+1,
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


commit;
