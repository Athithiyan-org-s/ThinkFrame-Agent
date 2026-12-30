-- Read the current continuation gate and remaining reservation headroom together.
begin;
alter function public.record_interpretation_structure(uuid,uuid,integer,text) rename to record_interpretation_before_review_state;
revoke all on function public.record_interpretation_before_review_state(uuid,uuid,integer,text)
  from public,anon,authenticated,service_role;
create function public.record_interpretation_structure(p_workspace uuid,p_id uuid,p_version integer,p_digest text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  result jsonb;
  projection jsonb;
  review_state text:='operation_review_required';
begin
  result:=public.record_interpretation_before_review_state(p_workspace,p_id,p_version,p_digest);
  if result='{}'::jsonb then return result; end if;
  select jsonb_build_object('graph_revision',t.graph_revision,'graph_digest',t.graph_digest,
    'local_input_remaining',b.input_limit-b.input_reserved,
    'local_output_remaining',least(b.output_limit-b.output_reserved,b.output_limit-t.local_output_reserved),
    'hosted_remaining',case when i.intake->>'privacy'='review_hosted' then
      least(t.hosted_limit,coalesce((i.intake#>>'{ceilings,hosted_tokens}')::integer,t.hosted_limit))-t.hosted_reserved end,
    'operation_admitted',exists(select from private.route_legs l where l.root_id=p_id and l.graph_node='work_1'),
    'final_released',exists(select from private.route_legs l where l.root_id=p_id
      and l.graph_node=t.graph_plan#>>'{tasks,-1,id}' and private.route_release(p_workspace,auth.uid(),l.id) is not null))
    into projection from private.objective_intakes i
    join private.route_roots t on t.root_id=i.id
    join private.local_prompt_budgets b on b.root_id=i.id
    where i.id=p_id and i.workspace_id=p_workspace and i.actor_id=auth.uid() and i.version=p_version
      and i.intake->'continue_after_interpretation'='true'::jsonb and t.graph_requested
    for share of t,b;
  if not found then return result; end if;
  begin
    perform private.require_interpretation_release(p_id);
    if projection->'final_released'='true'::jsonb then review_state:='final_released';
    elsif projection->'operation_admitted'='true'::jsonb then review_state:='execution_admitted';
    end if;
  exception when insufficient_privilege then
    review_state:=case when result->'needs_clarification'='true'::jsonb and projection->>'graph_revision'='1'
      then 'clarification_required' else 'continuation_unavailable' end;
  end;
  return result||jsonb_build_object('continuation',projection||jsonb_build_object('state',review_state));
end $$;
revoke all on function public.record_interpretation_structure(uuid,uuid,integer,text) from public,anon,authenticated,service_role;
grant execute on function public.record_interpretation_structure(uuid,uuid,integer,text) to authenticated;
commit;
