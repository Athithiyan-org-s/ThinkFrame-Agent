-- AAI-04/06/07/08. Use the durable request and job ledgers, including
-- requests submitted outside the dashboard with a different request UUID.
begin;
create index if not exists aai_objective_request_history on private.aai_execution_requests
  (workspace_id,actor_id,objective_id,created_at desc,id);

create function public.objective_tool_review(p_workspace uuid,p_id uuid,p_version integer)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  a uuid:=auth.uid(); contract jsonb; request_id uuid; request_row jsonb; permissions jsonb;
begin
  if a is null or private.job_actor_allowed(p_workspace,a) is not true then
    raise exception 'Workspace unavailable' using errcode='42501';
  end if;
  select i.intake into contract from private.objective_intakes i
    where i.workspace_id=p_workspace and i.actor_id=a and i.id=p_id and i.version=p_version
      and i.erased_at is null and i.cancelled_at is null and i.expires_at>clock_timestamp()
      and i.admitted_proposal is null for share;
  if not found then raise exception 'Objective changed' using errcode='23505'; end if;
  select r.id into request_id from private.aai_execution_requests r
    where r.workspace_id=p_workspace and r.actor_id=a and r.objective_id=p_id
    order by (r.status in ('pending','dispatched')) desc, r.created_at desc, r.id limit 1;
  if found then
    request_row:=private.read_aai_execution_requests_impl(p_workspace,request_id,1);
    if request_row is null then raise exception 'Request changed' using errcode='23505'; end if;
  end if;
  select coalesce(jsonb_object_agg(g.capability,g.expires_at),'{}'::jsonb) into permissions
    from private.aai_sandbox_permissions g join public.workspace_members m
      on m.workspace_id=g.workspace_id and m.user_id=g.granted_by and m.role='owner' and m.status='active'
    where g.workspace_id=p_workspace and g.expires_at>clock_timestamp()
      and exists(select from jsonb_array_elements(contract->'deliverables') d
                 where d#>>'{operation,action}'='tool' and d#>>'{operation,tool}'=g.capability);
  return jsonb_build_object('workspace_id',p_workspace,'actor_id',a,'id',p_id,'version',p_version,
      'workers',public.aai_worker_availability(p_workspace),'permissions',permissions,
      'owner',private.has_workspace_role(p_workspace,array['owner']) is true,
      'request',request_row-array['config','dispatch_error','job_error','result']);
end $$;
revoke all on function public.objective_tool_review(uuid,uuid,integer) from public,anon,authenticated,service_role;
grant execute on function public.objective_tool_review(uuid,uuid,integer) to authenticated;

-- Cancellation must name the same objective and request the caller reviewed.
-- Permit stopping an older revision even after the intake has moved on.
create function public.cancel_objective_tool_run(p_workspace uuid,p_id uuid,p_request uuid,p_version integer)
returns text language plpgsql security definer set search_path='' as $$
declare a uuid:=auth.uid();
begin
  if a is null or private.job_actor_allowed(p_workspace,a) is not true then
    raise exception 'Workspace unavailable' using errcode='42501';
  end if;
  perform 1 from private.aai_execution_requests r
    where r.id=p_request and r.workspace_id=p_workspace and r.actor_id=a and r.objective_id=p_id
      and r.objective_version=p_version for update;
  if not found then raise exception 'Run changed' using errcode='23505'; end if;
  return private.cancel_aai_execution_request_impl(p_workspace,p_request);
end $$;
revoke all on function public.cancel_objective_tool_run(uuid,uuid,uuid,integer) from public,anon,authenticated,service_role;
grant execute on function public.cancel_objective_tool_run(uuid,uuid,uuid,integer) to authenticated;

-- Intake admission and request submission both lock the objective. Do not
-- allow the same objective to start a second execution path while work is live.
create function private.guard_objective_tool_admission() returns trigger
language plpgsql security definer set search_path='' as $$
begin
  if tg_table_name='aai_execution_requests' then
    perform 1 from private.objective_intakes i where i.id=new.objective_id
      and i.workspace_id=new.workspace_id and i.actor_id=new.actor_id and i.version=new.objective_version
      and i.admitted_proposal is null and i.cancelled_at is null and i.erased_at is null
      and i.expires_at>clock_timestamp() for update;
    if not found then raise exception 'Review current objective' using errcode='23505'; end if;
  elsif exists(
    select from private.aai_execution_requests r left join private.durable_jobs j
      on j.id=r.job_id and j.actor_id=r.actor_id and j.workspace_id=r.workspace_id
        and j.kind='team_run' and j.resource_id=r.objective_id
    where r.objective_id=new.id and r.workspace_id=new.workspace_id and r.actor_id=new.actor_id
      and (r.status='pending' or (r.status='dispatched'
        and (j.id is null or j.state not in ('succeeded','cancelled','failed'))))
  ) then raise exception 'Resolve the current tool run before launch' using errcode='23505';
  end if;
  return new;
end $$;
revoke all on function private.guard_objective_tool_admission() from public,anon,authenticated,service_role;
create trigger guard_reviewed_tool_request before insert on private.aai_execution_requests
  for each row execute function private.guard_objective_tool_admission();
create trigger guard_other_objective_admission before update of admitted_proposal on private.objective_intakes
  for each row when (old.admitted_proposal is null and new.admitted_proposal is not null)
  execute function private.guard_objective_tool_admission();
commit;
