-- Unit 117. Project replacement review under the graph owner scope; never
-- allow graph eligibility to appear as standalone replacement permission.
begin;
create function public.graph_neural_replacement_statuses(p_workspace uuid,p_root uuid,p_jobs uuid[])
returns jsonb language plpgsql security definer set search_path='' as $body$
declare actor uuid:=auth.uid(); tree private.route_roots%rowtype; leg record; reason_value text;
  result jsonb:='[]'::jsonb; activation_blockers jsonb;
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor) or p_jobs is null
    or cardinality(p_jobs)>15 or array_position(p_jobs,null) is not null then
    raise exception 'Exact graph replacement status scope required' using errcode='42501';
  end if;
  select r.* into tree from private.route_roots r join private.durable_jobs j on j.id=r.root_id
    where r.root_id=p_root and j.workspace_id=p_workspace and j.actor_id=actor and r.graph_requested;
  if not found then raise exception 'Graph replacement status unavailable' using errcode='42501'; end if;
  activation_blockers:=private.graph_revision_activation_blockers(p_root);
  for leg in select l.id,l.graph_node,j.state
    from private.route_legs l join private.durable_jobs j on j.id=l.id
    where l.root_id=p_root and l.id=any(p_jobs) and j.workspace_id=p_workspace and j.actor_id=actor
      and j.kind='neural_media' and l.graph_node is not null
  loop
    if leg.state not in ('failed','cancelled','reconciliation_required') then
      result:=result||jsonb_build_array(jsonb_build_object('job_id',leg.id,'state','not_applicable','reason',null));
    elsif activation_blockers='[]'::jsonb and private.graph_neural_replacement_evidence(
       p_root,leg.graph_node,p_workspace,actor) is not null then
      result:=result||jsonb_build_array(jsonb_build_object('job_id',leg.id,'state','review_required','reason','awaiting_review'));
    else
      reason_value:=private.neural_replacement_blocker(leg.id);
      result:=result||jsonb_build_array(jsonb_build_object('job_id',leg.id,'state','blocked',
        'reason',coalesce(reason_value,'evaluation_unavailable')));
    end if;
  end loop;
  return result;
end
$body$;
revoke all on function public.graph_neural_replacement_statuses(uuid,uuid,uuid[])
  from public,anon,authenticated,service_role;
grant execute on function public.graph_neural_replacement_statuses(uuid,uuid,uuid[]) to authenticated;
commit;
