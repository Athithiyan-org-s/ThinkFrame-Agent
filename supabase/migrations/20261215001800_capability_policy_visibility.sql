-- Additional execution restrictions in the existing discovery projection.
-- This never grants execution, removes hardware occupancy or reads credentials.
-- Depends on013 workspace entitlement definitions and017 bounded video
-- operation readiness. Every historical identity is preserved.
begin;

alter function public.compute_availability(uuid) rename to compute_availability_before_entitlement_visibility;
alter function public.compute_availability_before_entitlement_visibility(uuid) set schema private;
revoke all on function private.compute_availability_before_entitlement_visibility(uuid) from public,anon,authenticated,service_role;

create function public.compute_availability(p_workspace uuid)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare report jsonb; policy jsonb; state text; features jsonb:='{}'::jsonb; feature text;
  denied jsonb; listeners jsonb:='[]'::jsonb; listener jsonb; route jsonb; reason text; kind text;
begin
  -- The existing projection checks current membership, role and caller scope.
  report:=private.compute_availability_before_entitlement_visibility(p_workspace);
  policy:=private.entitlement_subscription(p_workspace);
  state:=private.entitlement_effective_state(policy,clock_timestamp());
  foreach feature in array private.entitlement_feature_keys() loop
    features:=features||jsonb_build_object(feature,private.workspace_feature_allowed(p_workspace,feature));
  end loop;
  select coalesce(jsonb_agg(to_jsonb(value) order by value),'[]'::jsonb) into denied from (
    select jsonb_array_elements_text(report->'denied') value
    union
    select execution_kind from (values
      ('chat_response','chat'),('comparison','comparisons'),('agent_run','agents'),('team_run','agents'),
      ('knowledge_ingest','knowledge'),('workflow_run','workflows'),('local_chat','local_inference'),
      ('gemini_chat','gemini_inference'),('local_speech','speech'),('neural_media','media')
    ) required(execution_kind,capability) where features->capability is distinct from 'true'::jsonb
  ) restricted;
  for listener in select value from jsonb_array_elements(report->'listeners') loop
    route:=listener->'route'; reason:=null;
    feature:=case when route->>'device'='cpu' then 'cpu_compute' else 'gpu_compute' end;
    kind:=case when route->>'mode'='registered' then 'local_chat' else 'neural_media' end;
    if state not in ('unmanaged','active','renewal_due') then reason:='WORKSPACE_SUBSCRIPTION_INACTIVE';
    elsif features->feature is distinct from 'true'::jsonb or denied ? kind then
      reason:='WORKSPACE_EXECUTION_RESTRICTED';
    end if;
    -- Physical availability/context remain factual. Policy is an independent
    -- eligibility dimension, not fake telemetry or an execution authorization.
    listeners:=listeners||jsonb_build_array(listener||jsonb_build_object(
      'policy_allowed',reason is null,'policy_reason',reason));
  end loop;
  return report||jsonb_build_object('denied',denied,'listeners',listeners,'execution_policy',
    jsonb_build_object('schema','thinkframe.execution-discovery-policy.v1','state',state,
      'revision',policy->'revision','features',features,'execution_granted',false,
      'scope','additional_workspace_restrictions'));
end
$body$;
revoke all on function public.compute_availability(uuid) from public,anon,authenticated,service_role;
grant execute on function public.compute_availability(uuid) to authenticated;

create or replace function public.read_neural_operation_capabilities(p_workspace uuid)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare actor uuid:=auth.uid(); capacity jsonb; routes jsonb;
begin
  capacity:=public.compute_availability(p_workspace);
  if actor is null or capacity->>'actor_id' is distinct from actor::text
    or capacity->>'workspace_id' is distinct from p_workspace::text then
    raise exception 'Caller compute scope required' using errcode='42501'; end if;
  select coalesce(jsonb_agg(jsonb_build_object('route',l->'route','operation','video_intervals_ctc_v1',
      'ready',not(capacity->'denied' ? 'neural_media') and l->'policy_allowed'='true'::jsonb
        and private.video_operation_ready(p_workspace,l->'route'),'observed',l->'observed')),'[]'::jsonb) into routes
    from jsonb_array_elements(capacity->'listeners') l where l#>>'{route,family}'='video-understanding';
  return jsonb_build_object('workspace_id',p_workspace,'actor_id',actor,'routes',routes);
end
$body$;
revoke all on function public.read_neural_operation_capabilities(uuid) from public,anon,authenticated,service_role;
grant execute on function public.read_neural_operation_capabilities(uuid) to authenticated;

-- Replanning uses the same policy-filtered capability facts. Keep the original
-- observation/released-evidence logic and rebind its digest after filtering;
-- an alternative model remains metadata, never an execution grant.
alter function private.graph_adaptation_observation(uuid,uuid,uuid,jsonb)
  rename to graph_adaptation_before_capability_policy;
revoke all on function private.graph_adaptation_before_capability_policy(uuid,uuid,uuid,jsonb)
  from public,anon,authenticated,service_role;
create function private.graph_adaptation_observation(p_workspace uuid,p_actor uuid,p_root uuid,p_graph jsonb)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare result jsonb; capacity jsonb; local_routes jsonb; hosted_routes jsonb;
begin
  if auth.uid() is distinct from p_actor then raise exception 'Adaptation caller scope changed' using errcode='42501'; end if;
  result:=private.graph_adaptation_before_capability_policy(p_workspace,p_actor,p_root,p_graph)-'digest';
  capacity:=public.compute_availability(p_workspace);
  select coalesce(jsonb_agg(candidate order by ordinal),'[]'::jsonb) into local_routes
    from jsonb_array_elements(result->'capabilities'->'local') with ordinality ordered(candidate,ordinal)
    where capacity#>'{execution_policy,features,agents}'='true'::jsonb and not(capacity->'denied' ? 'local_chat')
      and exists(select 1 from jsonb_array_elements(capacity->'listeners') listener
        where listener->'route'=candidate->'route' and listener->'policy_allowed'='true'::jsonb);
  hosted_routes:=case when capacity#>'{execution_policy,features,agents}'='true'::jsonb
    and not(capacity->'denied' ? 'gemini_chat') then result->'capabilities'->'gemini' else '[]'::jsonb end;
  result:=result||jsonb_build_object('capabilities',jsonb_build_object('local',local_routes,'gemini',hosted_routes));
  return result||jsonb_build_object('digest',private.graph_model_payload_digest(result));
end
$body$;
revoke all on function private.graph_adaptation_observation(uuid,uuid,uuid,jsonb)
  from public,anon,authenticated,service_role;

commit;
