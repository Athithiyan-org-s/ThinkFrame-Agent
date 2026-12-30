-- One observation per retained proposal, independent of the number of affected nodes.
begin;
create or replace function public.worker_pressure(p_kind text) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare base jsonb; metrics jsonb;
begin
  if auth.role() is distinct from 'service_role' then raise exception 'Forbidden' using errcode='42501'; end if;
  base:=private.pressure_before_review_observations(p_kind);
  if p_kind is distinct from 'local_chat' then return base; end if;
  select jsonb_build_object(
    'objective_contract_rejected',count(*) filter(where plan->'blockers' ? 'operation_type_incompatible'),
    'objective_groups_offered',count(*) filter(where plan#>>'{compaction,method}'='complete_local_groups_v1'),
    'objective_groups_selected',count(*) filter(where exists(select from jsonb_array_elements(plan->'sources') src
      where src->>'assigned_to' is not null)),
    'objective_citation_selected',count(*) filter(where exists(select from jsonb_array_elements(plan->'sources') src
      where src#>>'{retrieval,receipt_id}' is not null)),
    'objective_listener_stale',count(*) filter(where exists(select from jsonb_array_elements(plan->'routes') route
      where route#>>'{workload,state}'='stale')),
    'objective_conditional_review',count(*) filter(where exists(select from jsonb_array_elements(plan->'requirements') req
      where req ? 'when')),
    'objective_ambiguous_sources',(select count(*) from private.objective_intakes where created_at>=statement_timestamp()-interval '24 hours'
      and 'source_evidence'=any(clarification_ids) and erased_at is null),
    'objective_interpreted',count(*) filter(where plan ? 'interpretation'),
    'objective_specialist_unavailable',count(*) filter(where plan->'blockers' ? 'hosted_specialist_review_unavailable'),
    'objective_index_observed',count(*) filter(where plan#>>'{capabilities,registry,index,state}'='observed'),
    'objective_index_unknown',count(*) filter(where plan#>>'{capabilities,registry,index,state}'='unknown'),
    'objective_connector_unknown',count(*) filter(where plan#>>'{capabilities,registry,connectors,state}'='unknown'),
    'objective_storage_rejected',count(*) filter(where plan->'blockers' ? 'artifact_storage_ceiling_exceeded'),
    'objective_resource_review',count(*) filter(where plan->'blockers' ?| array['resource_review_required','hosted_specialist_budget_exceeded','media_capacity_unavailable']),
    'objective_compaction_offered',count(*) filter(where plan ? 'compaction'),
    'objective_source_rejected',count(*) filter(where plan->'blockers' ?| array['exact_source_review_required','exact_media_source_review_required','referenced_evidence_unavailable']),
    'objective_incompatible',count(*) filter(where plan->'blockers' ?| array['required_work_depends_on_optional_output','explicit_tool_contract_required','graph_operation_review_required','operation_type_incompatible','required_local_evidence_graph_missing'])
  ) into metrics from private.objective_plan_revisions where created_at>=statement_timestamp()-interval '24 hours';
  return base||metrics;
end
$body$;
revoke all on function public.worker_pressure(text) from public,anon,authenticated,service_role;
grant execute on function public.worker_pressure(text) to service_role;
commit;
