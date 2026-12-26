-- Existing revoke leaves admitted jobs intact. Halt explicitly includes
-- cancellation requests for this actor's retained schedule descendants.
begin;
create function private.halt_workflow_schedule_impl(
    p_workspace uuid,p_id uuid,p_revision integer,p_consent boolean
) returns jsonb language plpgsql security definer set search_path='' as $$
declare
  actor uuid:=auth.uid();
  s private.workflow_schedules%rowtype;
  target uuid;
  requested integer:=0;
  changed boolean;
begin
  if actor is null or p_consent is distinct from true or p_revision is null or p_revision<1
     or private.job_actor_allowed(p_workspace,actor) is not true then
    raise exception 'Forbidden' using errcode='42501';
  end if;
  -- The event, objective, tool and branch dispatchers all take this lock.
  select * into s from private.workflow_schedules
    where id=p_id and workspace_id=p_workspace and actor_id=actor for update;
  if not found then raise exception 'Forbidden' using errcode='42501'; end if;
  changed:=s.state<>'revoked';
  if s.revision<>p_revision and (changed or s.revision<>p_revision::bigint+1) then
    raise exception 'Schedule changed' using errcode='40001';
  end if;
  if changed then
    update private.workflow_schedules set state='revoked',next_at=null,
      revision=revision+1,last_outcome='revoked' where id=s.id returning * into s;
  end if;

  for target in
    with events as (
      select job_id,retained_objective,objective_job,answer_job
      from private.workflow_trigger_receipts where schedule_id=s.id
    ), related as (
      select job_id as id from events
      union all select retained_objective from events where retained_objective=objective_job
      union all select b.retained from events e join private.schedule_branches b
        on b.occurrence=e.job_id and b.retained=b.dispatched
      union all select t.id from events e join private.tool_workflow_runs t
        on t.id=e.answer_job and t.answer_source=e.retained_objective
          and t.workspace_id=p_workspace and t.actor_id=actor
    )
    select j.id from private.durable_jobs j
      where j.id in (select id from related) and j.resource_id=j.id
        and j.actor_id=actor and j.workspace_id=p_workspace
        and j.kind in ('workflow_run','local_chat') and j.state in ('queued','running')
        and j.cancel_requested_at is null order by j.id for update
  loop
    perform private.cancel_durable_job_impl(target,p_workspace);
    requested:=requested+1;
  end loop;
  if changed or requested>0 then
    insert into public.audit_events(actor_user_id,workspace_id,event_type,metadata)
      values(actor,p_workspace,'workflow.schedule.halted',
        jsonb_build_object('schedule_id',s.id,'revision',s.revision,'cancellations',requested));
  end if;
  return private.workflow_schedule_projection(s);
end $$;
revoke all on function private.halt_workflow_schedule_impl(uuid,uuid,integer,boolean)
  from public,anon,authenticated,service_role;
grant execute on function private.halt_workflow_schedule_impl(uuid,uuid,integer,boolean) to authenticated;
create function public.halt_workflow_schedule(
    p_workspace uuid,p_id uuid,p_revision integer,p_consent boolean
) returns jsonb language sql security invoker set search_path='' as $$
  select private.halt_workflow_schedule_impl(p_workspace,p_id,p_revision,p_consent)
$$;
revoke all on function public.halt_workflow_schedule(uuid,uuid,integer,boolean)
  from public,anon,authenticated,service_role;
grant execute on function public.halt_workflow_schedule(uuid,uuid,integer,boolean) to authenticated;
commit;
