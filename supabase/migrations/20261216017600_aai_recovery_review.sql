-- AAI-07/09. Resolve the exact trigger referenced by a finished job. Never
-- select the latest trigger by timestamp, which could belong to a prior lease.
begin;
alter function public.objective_tool_review(uuid,uuid,integer) rename to tool_review_before_recovery;
alter function public.tool_review_before_recovery(uuid,uuid,integer) set schema private;
revoke all on function private.tool_review_before_recovery(uuid,uuid,integer)
  from public,anon,authenticated,service_role;
create function public.objective_tool_review(p_workspace uuid,p_id uuid,p_version integer)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  info jsonb; proposal jsonb; actor uuid:=auth.uid();
begin
  info:=private.tool_review_before_recovery(p_workspace,p_id,p_version);
  if info#>>'{request,job_state}' is distinct from 'succeeded'
    or info#>>'{request,execution_status}' is distinct from 'executed'
    or info#>'{request,execution_success}' is distinct from 'false'::jsonb then
    return info;
  end if;
  select jsonb_build_object('version',t.context->'version','retained',t.context->'retained',
           'actions',t.context->'actions','blocked',t.context->'blocked')
    into proposal
    from private.durable_jobs j
    join private.aai_replan_triggers t on t.id::text=j.result#>>'{execution,evaluation,recovery,trigger_id}'
      and t.workspace_id=j.workspace_id and t.actor_id=j.actor_id
      and t.plan_id::text=j.result->>'plan_id' and t.resolved_at is null
    join private.aai_structured_plans p on p.workspace_id=j.workspace_id and p.actor_id=j.actor_id
      and p.objective_id=j.resource_id and p.plan_id=t.plan_id and p.status='validated'
    where j.id=(info#>>'{request,job_id}')::uuid and j.resource_id=p_id
      and j.actor_id=actor and j.workspace_id=p_workspace and j.kind='team_run' and j.state='succeeded'
      and j.result#>>'{execution,evaluation,recovery,state}'='review'
      and t.context->>'objective_id'=p_id::text
      and t.context->'version'=info#>'{request,objective_version}'
      and jsonb_array_length(p.steps) between 1 and 12
      and jsonb_typeof(t.context->'receipts')='object'
      and (select count(*) from jsonb_object_keys(t.context->'receipts'))=jsonb_array_length(p.steps)
      and not exists (
        select from jsonb_array_elements(p.steps) s
        where not exists (
          select from private.aai_execution_steps e
          where e.id::text=t.context->'receipts'->>(s->>'id')
            and e.step_id=s->>'id' and e.plan_id=p.plan_id
            and e.workspace_id=p_workspace and e.actor_id=actor
            and case
              when t.context->'retained' ? e.step_id then e.status='completed'
              when t.context->'blocked' ? e.step_id then e.status='skipped' and e.error='DEPENDENCY_BLOCKED'
              when t.context->'actions' ? e.step_id then e.status in ('failed','skipped')
              else false end
        )
      );
  return info||jsonb_build_object('recovery',proposal);
end $$;
revoke all on function public.objective_tool_review(uuid,uuid,integer) from public,anon,authenticated,service_role;
grant execute on function public.objective_tool_review(uuid,uuid,integer) to authenticated;
commit;
