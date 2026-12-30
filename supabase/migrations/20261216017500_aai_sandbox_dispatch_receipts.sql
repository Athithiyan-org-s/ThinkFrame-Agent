-- A socket write can outlive the worker that attempted it. Persist the
-- one-way boundary under the current claim, with no private input text.
begin;
create table private.aai_sandbox_dispatches (
  job_id uuid not null references private.durable_jobs(id) on delete cascade,
  job_fence bigint not null,
  worker_id uuid not null,
  plan_id uuid not null,
  step_id text not null check (step_id ~ '^[a-z][a-z0-9_-]{0,31}$'),
  invocation_id uuid not null unique,
  capability text not null check (capability in ('text_stats','line_diff','sha256')),
  recorded_at timestamptz not null default clock_timestamp(),
  primary key(job_id,step_id)
);
alter table private.aai_sandbox_dispatches enable row level security;
revoke all on private.aai_sandbox_dispatches from public,anon,authenticated,service_role;

create function public.begin_aai_sandbox_dispatch(p_id uuid,p_worker uuid,p_fence bigint,p_plan uuid,
  p_step text,p_invocation uuid,p_capability text,p_input_digest text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  j private.durable_jobs%rowtype; claimed jsonb; op jsonb; step jsonb; outcome text;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Forbidden' using errcode='42501'; end if;
  select * into j from private.durable_jobs where id=p_id for update;
  claimed:=public.read_claimed_aai_objective(p_id,p_worker,p_fence);
  if claimed is null or p_invocation is null or p_plan is null
     or private.workspace_feature_allowed(j.workspace_id,'tools') is not true
     or private.entitlement_dispatch_allowed(p_id,p_worker,p_fence) is not true
     or private.evaluate_capability_eligibility(p_id,j.workspace_id,j.actor_id,p_capability)->'eligible'
          is distinct from 'true'::jsonb then
    raise exception 'Tool authorization unavailable' using errcode='42501';
  end if;
  select d->'operation' into op from jsonb_array_elements(claimed#>'{intake,deliverables}') d
    where d->>'id'=p_step and not (d ? 'when');
  if op->>'action' is distinct from 'tool' or op->>'tool' is distinct from p_capability
    or op->>'input' is null or encode(sha256(convert_to(op->>'input','UTF8')),'hex') is distinct from p_input_digest
    or not exists(select from private.aai_execution_fences f where f.job_id=p_id and f.worker_id=p_worker
        and f.job_fence=p_fence and f.execution_id=p_plan and f.workspace_id=j.workspace_id
        and f.actor_id=j.actor_id and f.resource_id='capability:'||p_capability and f.released_at is null) then
    raise exception 'Tool scope changed' using errcode='42501';
  end if;
  select s into step from private.aai_structured_plans p
    cross join lateral jsonb_array_elements(p.steps) s
    where p.workspace_id=j.workspace_id and p.actor_id=j.actor_id and p.objective_id=j.resource_id
      and p.plan_id=p_plan and p.status='validated' and s->>'id'=p_step and s->>'source'='rust'
      and s->'executable'='true'::jsonb and s->>'capability'=p_capability and s#>'{arguments,operation}'=op
      and exists(select from private.aai_plan_validations v where v.plan_id=p_plan and v.valid
        and v.workspace_id=j.workspace_id and v.actor_id=j.actor_id);
  if not found or jsonb_typeof(step->'depends_on') is distinct from 'array' or exists(
    select from jsonb_array_elements_text(step->'depends_on') parent
      where not exists(select from private.aai_execution_steps e
        join private.aai_sandbox_dispatches d on d.plan_id=e.plan_id and d.step_id=e.step_id
        where d.job_id=p_id and d.job_fence=p_fence and d.worker_id=p_worker
          and e.workspace_id=j.workspace_id and e.actor_id=j.actor_id and e.plan_id=p_plan
          and e.step_id=parent and e.status='completed' and e.capability=d.capability)
  ) then raise exception 'Step or dependency unavailable' using errcode='42501'; end if;
  if j.effect_started_at is null then
    outcome:=private.mark_durable_job_effect_impl(p_id,p_worker,p_fence);
    if outcome is distinct from 'MARKED' then
      raise exception 'Dispatch marker refused' using errcode='42501'; end if;
  elsif not exists(select from private.aai_sandbox_dispatches d where d.job_id=p_id and d.job_fence=p_fence
                    and d.worker_id=p_worker and d.plan_id=p_plan) then
    raise exception 'Earlier dispatch unresolved' using errcode='23505';
  end if;
  if public.read_claimed_aai_objective(p_id,p_worker,p_fence) is distinct from claimed then
    raise exception 'Lease changed' using errcode='42501'; end if;
  -- A duplicate invocation never grants another write, even on the same lease.
  insert into private.aai_sandbox_dispatches(job_id,job_fence,worker_id,plan_id,step_id,invocation_id,capability)
    values(p_id,p_fence,p_worker,p_plan,p_step,p_invocation,p_capability);
  return jsonb_build_object('job',p_id,'worker',p_worker,'fence',p_fence,'plan',p_plan,
                            'step',p_step,'invocation',p_invocation,'capability',p_capability);
end $$;
revoke all on function public.begin_aai_sandbox_dispatch(uuid,uuid,bigint,uuid,text,uuid,text,text)
  from public,anon,authenticated,service_role;
grant execute on function public.begin_aai_sandbox_dispatch(uuid,uuid,bigint,uuid,text,uuid,text,text) to service_role;

-- An acknowledged marker is not proof that the socket was written or the step completed.
alter function public.objective_tool_review(uuid,uuid,integer) rename to tool_review_without_dispatches;
alter function public.tool_review_without_dispatches(uuid,uuid,integer) set schema private;
revoke all on function private.tool_review_without_dispatches(uuid,uuid,integer) from public,anon,authenticated,service_role;
create function public.objective_tool_review(p_workspace uuid,p_id uuid,p_version integer)
returns jsonb language plpgsql security definer set search_path='' as $$
declare result jsonb; markers integer; outcomes integer;
begin
  result:=private.tool_review_without_dispatches(p_workspace,p_id,p_version);
  select count(*),count(*) filter(where exists(
    select from private.aai_execution_steps e where e.plan_id=d.plan_id and e.step_id=d.step_id
      and e.actor_id=auth.uid() and e.workspace_id=p_workspace and e.capability=d.capability
      and e.status in ('completed','failed')))
    into markers,outcomes from private.aai_sandbox_dispatches d
    join private.durable_jobs j on j.id=d.job_id and j.workspace_id=p_workspace
      and j.actor_id=auth.uid() and j.kind='team_run' and j.resource_id=p_id
    where d.job_id=(result#>>'{request,job_id}')::uuid;
  return result||jsonb_build_object('dispatch_markers',markers,'recorded_steps',outcomes);
end $$;
revoke all on function public.objective_tool_review(uuid,uuid,integer) from public,anon,authenticated,service_role;
grant execute on function public.objective_tool_review(uuid,uuid,integer) to authenticated;
commit;
