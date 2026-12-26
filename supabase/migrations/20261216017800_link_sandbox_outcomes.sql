-- A confirmed Rust outcome belongs to a single step of a live attempt.
-- No backfill from names or timestamps. Historical rows have no inferred link.
begin;
alter table private.aai_sandbox_dispatches add column outcome_id uuid unique;

create function private.link_sandbox_outcome() returns trigger
language plpgsql security definer set search_path='' as $$
declare
  d private.aai_sandbox_dispatches%rowtype; claim jsonb;
begin
  select * into d from private.aai_sandbox_dispatches
    where plan_id=new.plan_id and step_id=new.step_id;
  if not found then
    if new.status='completed' and exists(
      select from private.aai_structured_plans p cross join lateral jsonb_array_elements(p.steps) s
      where p.plan_id=new.plan_id and s->>'id'=new.step_id and s->>'source'='rust'
    ) then raise exception 'Missing sandbox dispatch' using errcode='42501'; end if;
    return new;
  end if;
  perform 1 from private.durable_jobs where id=d.job_id for share;
  claim:=public.read_claimed_aai_objective(d.job_id,d.worker_id,d.job_fence);
  if claim is null or claim->>'actor_id' is distinct from new.actor_id::text
    or claim->>'workspace_id' is distinct from new.workspace_id::text
    or new.status not in ('failed','completed') or d.capability<>new.capability
    or (new.status='completed' and (new.result is null or new.error is not null))
    or (new.status='failed' and (new.result is not null or new.error is null))
    or not exists(
      select from private.aai_execution_fences f
      join private.aai_structured_plans p on p.plan_id=f.execution_id
        and p.workspace_id=f.workspace_id and p.actor_id=f.actor_id
      cross join lateral jsonb_array_elements(p.steps) s
      where f.job_id=d.job_id and f.worker_id=d.worker_id and f.job_fence=d.job_fence
        and f.execution_id=d.plan_id and f.resource_id='capability:'||d.capability
        and f.released_at is null and p.workspace_id=new.workspace_id and p.actor_id=new.actor_id
        and p.objective_id::text=claim->>'id' and p.status='validated'
        and s->>'id'=d.step_id and s->'arguments'=new.arguments and s->>'capability'=d.capability
    ) then raise exception 'Sandbox receipt scope changed' using errcode='42501';
  end if;
  update private.aai_sandbox_dispatches set outcome_id=new.id
    where job_id=d.job_id and step_id=d.step_id and outcome_id is null;
  if not found then raise exception 'Outcome already recorded' using errcode='23505'; end if;
  return new;
end $$;
create unique index aai_dispatch_step_binding on private.aai_sandbox_dispatches(plan_id,step_id);
revoke all on function private.link_sandbox_outcome() from public,anon,authenticated,service_role;
create trigger link_sandbox_outcome after insert on private.aai_execution_steps
  for each row execute function private.link_sandbox_outcome();

-- Build all counts and labels from one snapshot, including a worker that
-- disappeared mid-wave. Omit invocation, lease, output and content details.
create or replace function private.tool_review_before_recovery(p_workspace uuid,p_id uuid,p_version integer)
returns jsonb language plpgsql security definer set search_path='' as $$
declare info jsonb; timeline jsonb; markers integer; outcomes integer;
begin
  info:=private.tool_review_without_dispatches(p_workspace,p_id,p_version);
  select count(*),count(e.id),coalesce(jsonb_agg(jsonb_build_object(
      'step',d.step_id,'capability',d.capability,'marked_at',d.recorded_at,
      'outcome',coalesce(e.status,'unconfirmed'),'duration_ms',e.execution_time_ms
    ) order by d.recorded_at,d.step_id),'[]'::jsonb)
    into markers,outcomes,timeline from private.aai_sandbox_dispatches d
    join private.durable_jobs j on j.id=d.job_id and j.workspace_id=p_workspace
      and j.actor_id=auth.uid() and j.kind='team_run' and j.resource_id=p_id
    left join private.aai_execution_steps e on e.id=d.outcome_id and e.plan_id=d.plan_id
      and e.step_id=d.step_id and e.actor_id=j.actor_id and e.workspace_id=j.workspace_id
      and e.capability=d.capability and e.status in ('completed','failed')
    where d.job_id=(info#>>'{request,job_id}')::uuid;
  return info||jsonb_build_object('dispatch_markers',markers,'recorded_steps',outcomes,'timeline',timeline);
end $$;
revoke all on function private.tool_review_before_recovery(uuid,uuid,integer)
  from public,anon,authenticated,service_role;
commit;
