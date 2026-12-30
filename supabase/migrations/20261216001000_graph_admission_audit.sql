-- The same immutable route leg is shared by interactive and automatic admission.
-- Defer the audit read until the caller has attached the exact decision and
-- reservations, and commit the event in the same transaction as admission.
create function private.audit_graph_leg_admission()
returns trigger language plpgsql security definer set search_path='' as $body$
declare
  leg private.route_legs%rowtype;
  job private.durable_jobs%rowtype;
  decision private.route_decisions%rowtype;
  tree private.route_roots%rowtype;
  prompt private.local_prompt_reservations%rowtype;
begin
  select * into leg from private.route_legs where id=new.id;
  if not found then return null; end if;
  select * into strict job from private.durable_jobs where id=leg.id;
  select * into strict decision from private.route_decisions where id=leg.id;
  select r.* into strict tree from private.route_roots r join private.durable_jobs root_job on root_job.id=r.root_id
    where r.root_id=leg.root_id and root_job.workspace_id=job.workspace_id and root_job.actor_id=job.actor_id;
  select * into prompt from private.local_prompt_reservations where run_id=leg.id and node='answer';

  perform private.record_graph_audit_event(job.workspace_id,job.actor_id,'graph.node_admitted',
    jsonb_strip_nulls(jsonb_build_object(
      'root_id',leg.root_id,'graph_revision',tree.graph_revision,
      'graph_digest',coalesce(decision.graph_operation_review->>'graph_digest',tree.graph_digest),
      'node',leg.graph_node,'request_id',job.id,'kind',job.kind,
      'admission_revision',leg.revision,'decision_digest',decision.decision,
      'review_digest',decision.graph_review_digest,'grant_digest',decision.graph_authorization_digest,
      'state',job.state,'available_at',job.available_at,'deadline',job.deadline,
      'reservation',jsonb_build_object(
        'gemini_total_tokens',nullif(leg.hosted_tokens,0),
        'local_input_tokens',prompt.input_tokens,'local_output_tokens',nullif(leg.local_output,0),
        'media_wall_seconds',nullif(leg.media_wall_seconds_reserved,0),
        'media_cpu_seconds',nullif(leg.media_cpu_seconds_reserved,0),
        'media_storage_bytes',nullif(leg.media_storage_bytes_reserved,0)
      )))
  );
  return null;
end
$body$;
revoke all on function private.audit_graph_leg_admission() from public,anon,authenticated,service_role;

create constraint trigger graph_leg_admission_audit after insert on private.route_legs
  deferrable initially deferred for each row when (new.graph_node is not null)
  execute function private.audit_graph_leg_admission();
