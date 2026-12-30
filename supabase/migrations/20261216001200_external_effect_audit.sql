-- Expose durable objective-bound external actions through the existing
-- workspace-admin audit feed without exposing a destination or payload.
create function private.audit_objective_external_effect()
returns trigger language plpgsql security definer set search_path='' as $body$
declare event_type text; previous_state text; actor uuid;
begin
  if tg_op='INSERT' then
    event_type:='graph.external_effect_requested';
    actor:=auth.uid();
  elsif old.receipt_id is null and new.receipt_id is not null then
    event_type:='graph.external_effect_reconciled';
    previous_state:=old.state;
  elsif old.state is distinct from new.state then
    event_type:='graph.external_effect_state_changed';
    previous_state:=old.state;
    if new.state in ('approved','rejected','queued','revoked') then actor:=auth.uid(); end if;
  else
    return null;
  end if;
  perform private.record_graph_audit_event(new.workspace_id,actor,event_type,
    jsonb_strip_nulls(jsonb_build_object(
      'request_id',new.id,'objective_id',new.objective_id,'node',new.agent_id,
      'author_id',new.author,'reviewer_id',new.reviewer,'artifact_id',new.artifact,
      'artifact_revision',new.revision,'binding_digest',new.binding_digest,
      'action',coalesce(new.external_action,'deliver_artifact_v1'),'configuration_revision',new.action_config,
      'previous_state',previous_state,'state',new.state,'expires_at',new.expires_at,
      'receipt_id',new.receipt_id,'receipt_digest',new.receipt_digest,
      'receipt_outcome',new.receipt_outcome,'receipt_observed_at',new.receipt_observed_at
    )));
  return null;
end
$body$;
revoke all on function private.audit_objective_external_effect() from public,anon,authenticated,service_role,thinkframe_delivery;

create trigger objective_external_effect_audit after insert or update of state,receipt_id on private.artifact_dispatches
  for each row when (new.objective_id is not null)
  execute function private.audit_objective_external_effect();
