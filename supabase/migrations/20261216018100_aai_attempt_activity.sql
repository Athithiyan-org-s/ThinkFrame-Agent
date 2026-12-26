-- The caller sees only the current request's execution metadata.
-- Omit all private reasoning, credentials, inputs and worker identifiers.
begin;
alter function public.objective_tool_review(uuid,uuid,integer) rename to tool_review_before_activity;
alter function public.tool_review_before_activity(uuid,uuid,integer) set schema private;
revoke all on function private.tool_review_before_activity(uuid,uuid,integer) from public,anon,authenticated,service_role;
create function public.objective_tool_review(p_workspace uuid,p_id uuid,p_version integer)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  info jsonb; activity jsonb; actor uuid:=auth.uid();
begin
  info:=private.tool_review_before_activity(p_workspace,p_id,p_version);
  if info#>>'{request,job_id}' is null then return info; end if;
  select jsonb_build_object('job_id',j.id,'plan_id',a.plan_id,'attempt',j.attempt,'version',a.objective_version,
    'started_at',a.started_at,'deadline',j.deadline,'finished_at',j.finished_at,'width',a.initial_width,
    'steps',(select jsonb_agg(jsonb_build_object(
        'id',s.step_id,'after',p.dependencies->s.step_id,'agent',s.agent_id,'tool',s.capability,
        'required',p.steps->(s.position-1)#>'{arguments,required}',
        'retry',s.retry_at is not null,'marked',d.job_id is not null,
        'status',e.status,'duration_ms',e.execution_time_ms,'tokens',e.tokens_used,'vram_mb',e.vram_used_mb
      ) order by s.position)
      from private.aai_bound_steps s
      left join private.aai_sandbox_dispatches d on d.job_id=j.id and d.job_fence=a.job_fence
        and d.step_id=s.step_id and d.plan_id=s.plan_id
      left join private.aai_execution_steps e on e.id=s.receipt and e.plan_id=s.plan_id
        and e.step_id=s.step_id and e.workspace_id=j.workspace_id and e.actor_id=j.actor_id
        and (d.job_id is null or d.outcome_id=e.id)
      where s.plan_id=a.plan_id),
    'events',(select coalesce(jsonb_agg(jsonb_build_object('state',h.state,'at',h.occurred_at,'attempt',h.attempt)
         order by h.id),'[]'::jsonb) from
         (select ev.id,ev.state,ev.occurred_at,ev.attempt from private.durable_job_events ev
            where ev.job_id=j.id order by ev.id desc limit 20) h))
    into activity from private.durable_jobs j
    join private.aai_bound_attempts a on a.job_id=j.id and a.job_fence=j.fence and a.attempt=j.attempt
    join private.aai_structured_plans p on p.plan_id=a.plan_id and p.workspace_id=j.workspace_id
      and p.actor_id=j.actor_id and p.objective_id=j.resource_id
    where j.id=(info#>>'{request,job_id}')::uuid and j.kind='team_run'
      and j.actor_id=actor and j.workspace_id=p_workspace and j.resource_id=p_id
      and j.state=info#>>'{request,job_state}' and a.objective_version=(info#>>'{request,objective_version}')::int
      and (j.state<>'succeeded' or j.result->>'plan_id'=a.plan_id::text);
  return info||jsonb_build_object('activity',activity);
end $$;
revoke all on function public.objective_tool_review(uuid,uuid,integer) from public,anon,authenticated,service_role;
grant execute on function public.objective_tool_review(uuid,uuid,integer) to authenticated;
commit;
