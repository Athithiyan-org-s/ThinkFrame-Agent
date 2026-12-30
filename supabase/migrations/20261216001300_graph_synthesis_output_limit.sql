-- A released local answer with a length finish remains retained, but it did
-- not finish generating. Keep the job and receipt unchanged.
alter function private.review_route_graph_before_audit(uuid,uuid,boolean,text)
  rename to review_route_graph_before_synthesis_limit;

create function private.review_route_graph_before_audit(
  p_workspace uuid,p_root uuid,p_bind boolean default false,p_digest text default null
) returns jsonb language plpgsql security definer set search_path='' as $body$
declare report jsonb; final_node jsonb;
begin
  report:=private.review_route_graph_before_synthesis_limit(p_workspace,p_root,p_bind,p_digest);
  if report->>'state' is distinct from 'bound'
    or coalesce(report->>'objective_state','') not in ('completed','partially_completed') then
    return report;
  end if;
  select node into final_node from jsonb_array_elements(report->'nodes') node
    where node->>'id'=report->>'final_node_id' and node->>'state'='released';
  if found and exists(
    select 1 from private.route_legs leg join private.durable_jobs job on job.id=leg.id
      where leg.root_id=p_root and leg.graph_node=final_node->>'id' and leg.id=(final_node->>'job_id')::uuid
        and job.workspace_id=p_workspace and job.actor_id=auth.uid() and job.kind='local_chat'
        and job.state='succeeded' and job.result->>'finish_reason'='length'
  ) then
    return report||jsonb_build_object('objective_state','partially_completed','synthesis_output_limited',true);
  end if;
  return report;
end
$body$;
revoke all on function private.review_route_graph_before_audit(uuid,uuid,boolean,text)
  from public,anon,authenticated,service_role;
