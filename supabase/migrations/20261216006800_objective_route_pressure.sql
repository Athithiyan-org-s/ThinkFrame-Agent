-- Retained 24-hour proposal cohort, never one row per candidate or graph node.
begin;
alter function public.worker_pressure(text) rename to worker_pressure_before_intake_routes;
alter function public.worker_pressure_before_intake_routes(text) set schema private;
revoke all on function private.worker_pressure_before_intake_routes(text) from public,anon,authenticated,service_role;
create function public.worker_pressure(p_kind text) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare base jsonb; routes jsonb;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode='42501';
  end if;
  base:=private.worker_pressure_before_intake_routes(p_kind);
  if p_kind is distinct from 'local_chat' then return base; end if;
  select jsonb_build_object(
    'objective_hosted_eligible',count(*) filter(where p.plan#>>'{capabilities,gemini}'='eligible_requires_transfer_consent'),
    'objective_hosted_unavailable',count(*) filter(where p.plan#>>'{capabilities,gemini}'='unavailable'),
    'objective_hosted_restricted',count(*) filter(where p.plan#>>'{capabilities,gemini}' in
      ('source_transfer_review_required','authorization_unavailable','privacy_restricted')),
    'objective_hosted_admitted',count(*) filter(where j.kind='gemini_chat'),
    'objective_hosted_uncertain',count(*) filter(where j.kind='gemini_chat' and private.graph_revision_job_unresolved(j.id)),
    'objective_graph_proposed',count(*) filter(where jsonb_typeof(p.plan->'route_graph')='object'),
    'objective_graph_admitted',count(*) filter(where r.graph_requested and r.graph_revision>0),
    'objective_graph_revised',count(*) filter(where r.graph_requested and r.graph_revision>1),
    'objective_graph_blocked',count(*) filter(where p.plan->'blockers' ? 'graph_operation_review_required'),
    'objective_budget_rejected',count(*) filter(where p.plan->'blockers' ? 'aggregate_output_exceeded'),
    'objective_admission_history_missing',count(*) filter(where i.admitted_proposal=p.proposal_id and j.id is null)
  ) into routes from private.objective_plan_revisions p
    join private.objective_intakes i on i.id=p.objective_id
    left join private.durable_jobs j on j.id=i.id and i.admitted_proposal=p.proposal_id
      and j.workspace_id=i.workspace_id and j.actor_id=i.actor_id
    left join private.route_roots r on r.root_id=j.id
    where p.created_at>=statement_timestamp()-interval '24 hours';
  return base||routes;
end
$body$;
revoke all on function public.worker_pressure(text) from public,anon,authenticated,service_role;
grant execute on function public.worker_pressure(text) to service_role;
commit;
