-- A completed first job need not close an objective graph.
begin;
alter function public.objective_intake(uuid,uuid,text,jsonb,uuid,integer) rename to objective_intake_before_graph_activity;
alter function public.objective_intake_before_graph_activity(uuid,uuid,text,jsonb,uuid,integer) set schema private;
revoke all on function private.objective_intake_before_graph_activity(uuid,uuid,text,jsonb,uuid,integer)
  from public,anon,authenticated,service_role;

create function public.objective_intake(p_workspace uuid,p_id uuid,p_operation text,p_data jsonb,p_request uuid,p_version integer)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare result jsonb; activity jsonb;
begin
  result:=private.objective_intake_before_graph_activity(p_workspace,p_id,p_operation,p_data,p_request,p_version);
  if jsonb_typeof(result->'execution')='object' then
    select jsonb_build_object('graph_revision',r.graph_revision,'graph_digest',r.graph_digest,
      'graph_open',r.stopped_at is null and r.expires_at>clock_timestamp() and i.expires_at>clock_timestamp()
        and i.cancelled_at is null and i.erased_at is null,
      'graph_nodes',jsonb_array_length(r.graph_plan->'tasks'),
      'graph_active',(select count(*) from private.route_legs l join private.durable_jobs j on j.id=l.id
        where l.root_id=i.id and j.workspace_id=i.workspace_id and j.actor_id=i.actor_id and j.state in ('queued','running')),
      'graph_attempts',r.revision)
    into activity from private.objective_intakes i join private.route_roots r on r.root_id=i.id
      where i.id=p_id and i.workspace_id=p_workspace and i.actor_id=auth.uid() and i.admitted_proposal is not null
        and r.graph_requested and r.graph_revision>0;
    if found then result:=jsonb_set(result,'{execution}',(result->'execution')||activity); end if;
  end if;
  return result;
end
$body$;
revoke all on function public.objective_intake(uuid,uuid,text,jsonb,uuid,integer) from public,anon,authenticated,service_role;
grant execute on function public.objective_intake(uuid,uuid,text,jsonb,uuid,integer) to authenticated;
commit;
