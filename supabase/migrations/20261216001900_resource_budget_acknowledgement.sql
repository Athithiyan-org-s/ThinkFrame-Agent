-- Resolve only the exact last change. Never apply a second configuration.
create function public.read_graph_budget_acknowledgement(
 p_workspace uuid,p_root uuid,p_expected integer,p_digest text,p_limits jsonb
) returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); receipt jsonb;
begin
 if actor is null or not private.job_actor_allowed(p_workspace,actor) then
   raise exception 'Forbidden' using errcode='42501';
 end if;
 select r.resource_budget_history-> -1 into receipt from private.route_roots r
 join private.durable_jobs j on j.id=r.root_id
 where r.root_id=p_root and j.actor_id=actor and j.workspace_id=p_workspace
   and r.resource_budget_revision=p_expected+1 for share of r;
 if receipt is null or p_expected not between 0 and 63 or p_digest is null or p_limits is null
   or not receipt @> jsonb_build_object('actor_id',actor,'workspace_id',p_workspace,
     'root_id',p_root,'previous_revision',p_expected,'revision',p_expected+1,'previous_digest',p_digest)
   or receipt->'requested_limits' is distinct from p_limits then
   raise exception 'Exact budget acknowledgement unavailable' using errcode='40001';
 end if;
 return public.read_graph_resource_usage(p_workspace,p_root);
end $$;
revoke all on function public.read_graph_budget_acknowledgement(uuid,uuid,integer,text,jsonb)
 from public,anon,authenticated,service_role;
grant execute on function public.read_graph_budget_acknowledgement(uuid,uuid,integer,text,jsonb) to authenticated;
