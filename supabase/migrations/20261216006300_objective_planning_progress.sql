-- Batch 02. Project recoverable evaluation identity without exposing lease fences.
begin;
alter function public.objective_plan_review(uuid,uuid,text,uuid,integer,jsonb,text)
  rename to objective_plan_review_before_progress;
alter function public.objective_plan_review_before_progress(uuid,uuid,text,uuid,integer,jsonb,text) set schema private;
revoke all on function private.objective_plan_review_before_progress(uuid,uuid,text,uuid,integer,jsonb,text)
  from public,anon,authenticated,service_role;
create function public.objective_plan_review(p_workspace uuid,p_id uuid,p_operation text,
    p_proposal uuid,p_version integer,p_plan jsonb,p_digest text) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare result jsonb; evaluations jsonb; seen_at timestamptz:=clock_timestamp();
begin
  result:=private.objective_plan_review_before_progress(p_workspace,p_id,p_operation,p_proposal,p_version,p_plan,p_digest);
  select coalesce(jsonb_agg(jsonb_build_object(
    'proposal_id',a.proposal_id,'intake_version',a.intake_version,'started_at',a.started_at,
    'finished_at',a.finished_at,'state',case
      when i.cancelled_at is not null then 'cancelled'
      when i.erased_at is not null or i.expires_at<=seen_at then 'expired'
      when a.intake_version<>i.version then 'superseded'
      when a.state='running' and a.started_at<=seen_at-interval '30 seconds' then 'interrupted'
      else a.state end,
    'retryable',i.cancelled_at is null and i.erased_at is null and i.expires_at>seen_at
      and i.admitted_proposal is null and a.intake_version=i.version and a.recoveries<3
      and (a.state in ('unavailable','invalid','authorization_blocked')
        or (a.state='running' and a.started_at<=seen_at-interval '30 seconds'))
    ) order by a.started_at desc,a.proposal_id),'[]'::jsonb)
    into evaluations
    from private.objective_planning_attempts a
    join private.objective_intakes i on i.id=a.objective_id
    where a.objective_id=p_id and i.workspace_id=p_workspace and i.actor_id=auth.uid();
  return result||jsonb_build_object('evaluations',evaluations);
end
$body$;
revoke all on function public.objective_plan_review(uuid,uuid,text,uuid,integer,jsonb,text)
  from public,anon,authenticated,service_role;
grant execute on function public.objective_plan_review(uuid,uuid,text,uuid,integer,jsonb,text) to authenticated;
commit;
