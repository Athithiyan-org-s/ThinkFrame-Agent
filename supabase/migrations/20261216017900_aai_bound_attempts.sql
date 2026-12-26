-- Persist only the plan/claim relationship and execution facts. The plan,
-- existing queue and step ledger remain authoritative for the actual work.
begin;
create table private.aai_bound_attempts (
  job_id uuid not null references private.durable_jobs(id) on delete cascade,
  job_fence bigint not null,
  worker_id uuid not null,
  attempt integer not null check(attempt between 1 and 5),
  plan_id uuid not null unique references private.aai_structured_plans(plan_id) on delete cascade,
  objective_version integer not null check(objective_version between 1 and 16),
  initial_width integer not null check(initial_width between 1 and 4),
  started_at timestamptz not null default clock_timestamp(),
  primary key(job_id,job_fence)
);
create table private.aai_bound_steps (
  plan_id uuid not null references private.aai_bound_attempts(plan_id) on delete cascade,
  step_id text not null check(step_id ~ '^[a-z][a-z0-9_-]{0,31}$'),
  position integer not null check(position between 1 and 12),
  agent_id text,
  capability text check(capability in ('text_stats','sha256','line_diff')),
  retry_at timestamptz,
  receipt uuid unique,
  primary key(plan_id,step_id),
  unique(plan_id,position),
  check ((agent_id is null)=(capability is null))
);
alter table private.aai_bound_attempts enable row level security;
alter table private.aai_bound_steps enable row level security;
revoke all on private.aai_bound_attempts,private.aai_bound_steps from public,anon,authenticated,service_role;

create function public.bind_aai_attempt(p_id uuid,p_worker uuid,p_fence bigint,p_plan uuid,p_width integer)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  j private.durable_jobs%rowtype; claim jsonb; p private.aai_structured_plans%rowtype;
  d jsonb; s jsonb; assignee text; pos integer:=0; previous text[]:='{}';
begin
  if auth.role() is distinct from 'service_role' then raise exception 'Forbidden' using errcode='42501'; end if;
  select * into j from private.durable_jobs where id=p_id for update;
  claim:=public.read_claimed_aai_objective(p_id,p_worker,p_fence);
  select * into p from private.aai_structured_plans where plan_id=p_plan
    and workspace_id=j.workspace_id and actor_id=j.actor_id and objective_id=j.resource_id
    and status='validated' for share;
  if not found or claim is null or j.effect_started_at is not null
    or jsonb_array_length(p.steps) not between 1 and 12
    or jsonb_array_length(p.steps) is distinct from jsonb_array_length(claim#>'{intake,deliverables}')
    or not exists(select from private.aai_plan_validations v where v.plan_id=p_plan and v.valid
      and v.workspace_id=j.workspace_id and v.actor_id=j.actor_id)
    or not exists(select from private.aai_plan_revisions r where r.plan_id=p_plan and r.revision_number=1
      and r.workspace_id=j.workspace_id and r.actor_id=j.actor_id and r.steps=p.steps and r.dependencies=p.dependencies)
    or not exists(select from private.aai_root_budgets b where b.plan_id=p_plan and b.workspace_id=j.workspace_id
      and b.actor_id=j.actor_id and b.total_tokens=p.total_estimated_tokens
      and b.total_vram_mb=p.total_estimated_vram_mb and b.allocated_tokens+b.shared_reserve_tokens=b.total_tokens
      and b.allocated_vram_mb+b.shared_reserve_vram_mb=b.total_vram_mb)
    or exists(select from private.aai_execution_steps e where e.plan_id=p_plan)
    then raise exception 'Unconfirmed execution plan' using errcode='42501'; end if;
  insert into private.aai_bound_attempts(job_id,job_fence,worker_id,attempt,plan_id,objective_version,initial_width)
    values(p_id,p_fence,p_worker,j.attempt,p_plan,(claim->>'version')::integer,p_width);
  for s in select value from jsonb_array_elements(p.steps) loop
    d:=claim#>'{intake,deliverables}'->pos;
    pos:=pos+1;
    if s->>'id' is distinct from d->>'id' or s->'depends_on' is distinct from coalesce(d->'after','[]'::jsonb)
      or p.dependencies->(s->>'id') is distinct from s->'depends_on'
      or exists(select from jsonb_array_elements_text(s->'depends_on') parent where not(parent=any(previous)))
      or s#>'{arguments,required}' is distinct from coalesce(d->'required','true'::jsonb)
      or s#>'{arguments,operation}' is distinct from coalesce(d->'operation','null'::jsonb)
      or s#>'{arguments,outcome}' is distinct from d->'outcome'
      or s#>'{arguments,completion}' is distinct from d->'completion' then
      raise exception 'Changed objective step' using errcode='23505';
    end if;
    previous:=array_append(previous,s->>'id');
    assignee:=(select a.agent_id from private.aai_agent_identities a where a.plan_id=p_plan
      and a.actor_id=j.actor_id and a.workspace_id=j.workspace_id and s->>'id'=any(a.assigned_steps)
      and a.role=s->>'capability' and a.capabilities=array[a.role]
      and a.budget_tokens>=(s->>'estimated_tokens')::integer and a.budget_vram_mb>=(s->>'estimated_vram_mb')::integer);
    if s->'executable'='true'::jsonb then
      if assignee is null or s->>'source' is distinct from 'rust' or d ? 'when'
        or d#>>'{operation,action}' is distinct from 'tool'
        or d#>>'{operation,tool}' is distinct from s->>'capability' then
        raise exception 'Invalid tool assignment' using errcode='42501'; end if;
    elsif s->'executable' is distinct from 'false'::jsonb or d->'required' is distinct from 'false'::jsonb
      or s->>'capability' is not null or s->>'source' is distinct from 'unavailable' then
      raise exception 'Missing required assignment' using errcode='42501';
    end if;
    insert into private.aai_bound_steps(plan_id,step_id,position,agent_id,capability)
      values(p_plan,s->>'id',pos,assignee,s->>'capability');
  end loop;
  return jsonb_build_object('job',p_id,'fence',p_fence,'plan',p_plan,'steps',pos,'width',p_width);
end $$;
revoke all on function public.bind_aai_attempt(uuid,uuid,bigint,uuid,integer) from public,anon,authenticated,service_role;
grant execute on function public.bind_aai_attempt(uuid,uuid,bigint,uuid,integer) to service_role;

create function private.require_aai_attempt() returns trigger
language plpgsql security definer set search_path='' as $$
declare a private.aai_bound_attempts%rowtype; slot private.aai_bound_steps%rowtype; claim jsonb;
begin
  select * into a from private.aai_bound_attempts where plan_id=new.plan_id;
  if not found then
    if tg_table_name='aai_sandbox_dispatches' then raise exception 'Unbound dispatch' using errcode='42501'; end if;
    return new;
  end if;
  perform 1 from private.durable_jobs where id=a.job_id for share;
  claim:=public.read_claimed_aai_objective(a.job_id,a.worker_id,a.job_fence);
  select * into slot from private.aai_bound_steps where plan_id=a.plan_id and step_id=new.step_id for update;
  if not found or claim is null or slot.receipt is not null
    or a.objective_version is distinct from (claim->>'version')::int
    or coalesce(slot.capability,'') is distinct from new.capability then
    raise exception 'Step no longer writable' using errcode='42501'; end if;
  if tg_table_name='aai_sandbox_dispatches' then
    if (a.job_id,a.worker_id,a.job_fence) is distinct from (new.job_id,new.worker_id,new.job_fence)
      or (claim#>>'{intake,deadline}')::timestamptz<=clock_timestamp()
      or exists(select from jsonb_array_elements_text(claim#>'{intake,deliverables}'->(slot.position-1)->'after') k
        where not exists(select from private.aai_bound_steps parent
          join private.aai_execution_steps e on e.id=parent.receipt and e.status='completed'
          join private.aai_sandbox_dispatches d on d.outcome_id=e.id and d.job_id=a.job_id
          where parent.plan_id=a.plan_id and parent.step_id=k)) then
      raise exception 'Dispatch scope changed' using errcode='42501'; end if;
  else
    if new.workspace_id::text is distinct from claim->>'workspace_id' or new.actor_id::text is distinct from claim->>'actor_id'
      or new.agent_id is distinct from coalesce(slot.agent_id,'') or new.status not in ('completed','failed','skipped')
      or (new.status='completed' and slot.agent_id is null) then
      raise exception 'Invalid step receipt' using errcode='42501'; end if;
    update private.aai_bound_steps set receipt=new.id where plan_id=a.plan_id and step_id=slot.step_id;
  end if;
  return new;
end $$;
revoke all on function private.require_aai_attempt() from public,anon,authenticated,service_role;
create trigger require_aai_dispatch_attempt before insert on private.aai_sandbox_dispatches
  for each row execute function private.require_aai_attempt();
create trigger require_aai_step_attempt before insert on private.aai_execution_steps
  for each row execute function private.require_aai_attempt();
commit;
