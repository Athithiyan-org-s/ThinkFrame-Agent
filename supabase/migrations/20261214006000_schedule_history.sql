begin;
-- Structural activity only. A cursor is valid only within the caller's schedule.
create index workflow_occurrence_order on private.workflow_trigger_receipts(schedule_id,created_at desc,job_id desc);
create function private.schedule_history_impl(p_workspace uuid,p_id uuid,p_before uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare actor uuid:=auth.uid(); cutoff timestamptz; response jsonb;
begin
  if actor is null or private.job_actor_allowed(p_workspace,actor) is not true or
      not exists(select from private.workflow_schedules where id=p_id and workspace_id=p_workspace and actor_id=actor) then
    raise exception 'Schedule unavailable' using errcode='42501';
  end if;
  if p_before is not null then
    select created_at into cutoff from private.workflow_trigger_receipts where schedule_id=p_id and job_id=p_before;
    if not found then raise exception 'History cursor unavailable' using errcode='22023'; end if;
  end if;
  with page as (
    select e.* from private.workflow_trigger_receipts e
      join private.durable_jobs j on j.id=e.job_id and j.resource_id=j.id and j.kind='workflow_run'
        and j.workspace_id=p_workspace and j.actor_id=actor
      where e.schedule_id=p_id and (p_before is null or (e.created_at,e.job_id)<(cutoff,p_before))
      order by e.created_at desc,e.job_id desc limit 11
  ), events as (
    select * from page order by created_at desc,job_id desc limit 10
  ), edges as (
    select job_id root,'workflow' kind,0 ordinal,job_id retained,'queued' outcome from events
    union all
    select job_id,'objective',1,retained_objective,objective_outcome from events where objective_outcome is not null
    union all
    select e.job_id,'answer_tool',2,t.id,e.answer_outcome from events e
      left join private.tool_workflow_runs t on t.id=e.answer_job and t.answer_source=e.retained_objective
        and t.workspace_id=p_workspace and t.actor_id=actor where e.answer_outcome is not null
    union all
    select e.job_id,'branch',b.ordinal+1,b.retained,b.outcome from events e
      join private.schedule_branches b on b.occurrence=e.job_id
  ), details as (
    select root,jsonb_agg(jsonb_build_object(
      'kind',edges.kind,'ordinal',ordinal,'job_id',j.id,'outcome',outcome,
      'state',case when outcome='queued' then coalesce(j.state::text,'removed') end,
      'cancel_requested',j.cancel_requested_at is not null)
      order by ordinal) steps
    from edges left join private.durable_jobs j on j.id=edges.retained and j.resource_id=j.id
      and j.workspace_id=p_workspace and j.actor_id=actor and j.kind in ('workflow_run','local_chat')
    group by root
  )
  select jsonb_build_object('id',p_id,'workspace_id',p_workspace,'actor_id',actor,
    'before',p_before,'more',(select count(*)>10 from page),
    'events',coalesce(jsonb_agg(jsonb_build_object('job_id',e.job_id,'created_at',e.created_at,
      'steps',d.steps) order by e.created_at desc,e.job_id desc),'[]'::jsonb))
    into response from events e join details d on d.root=e.job_id;
  return response;
end $$;

create function public.schedule_history(p_workspace uuid,p_id uuid,p_before uuid)
returns jsonb language sql stable security invoker set search_path='' as $$
  select private.schedule_history_impl(p_workspace,p_id,p_before)
$$;
revoke all on function private.schedule_history_impl(uuid,uuid,uuid),public.schedule_history(uuid,uuid,uuid)
  from public,anon,authenticated,service_role;
grant execute on function private.schedule_history_impl(uuid,uuid,uuid),public.schedule_history(uuid,uuid,uuid)
  to authenticated;
commit;
