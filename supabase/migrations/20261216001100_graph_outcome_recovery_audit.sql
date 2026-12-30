-- Report existing graph job transitions, not inferred provider effects or releases.
create function private.audit_graph_job_outcome()
returns trigger language plpgsql security definer set search_path='' as $body$
declare leg private.route_legs%rowtype; decision private.route_decisions%rowtype; revision integer;
begin
  select * into leg from private.route_legs where id=new.id and graph_node is not null;
  if not found then return null; end if;
  select * into strict decision from private.route_decisions where id=leg.id;
  select (entry->>'revision')::integer into revision
    from private.route_roots r cross join lateral jsonb_array_elements(r.graph_revisions) entry
    where r.root_id=leg.root_id and entry->>'graph_digest'=decision.graph_operation_review->>'graph_digest';
  perform private.record_graph_audit_event(new.workspace_id,new.actor_id,'graph.node_outcome',
    jsonb_strip_nulls(jsonb_build_object(
      'root_id',leg.root_id,'node',leg.graph_node,'admission_revision',leg.revision,
      'graph_revision',revision,'graph_digest',decision.graph_operation_review->>'graph_digest',
      'request_id',new.id,'kind',new.kind,'attempt',new.attempt,'fence',new.fence,
      'review_digest',decision.graph_review_digest,'grant_digest',decision.graph_authorization_digest,
      'previous_state',old.state,'state',new.state,'finished_at',new.finished_at,
      'reason',case when new.error_code ~ '^[A-Z][A-Z0-9_]{0,63}$' then new.error_code end,
      'accounting_pending',case when new.kind='gemini_chat' and new.result->>'answer_state'='accounting_pending'
        then true end
    )));
  return null;
end
$body$;
revoke all on function private.audit_graph_job_outcome() from public,anon,authenticated,service_role;

create trigger graph_job_outcome_audit after update of state on private.durable_jobs
  for each row when (old.state is distinct from new.state
    and new.state in ('succeeded','failed','cancelled','reconciliation_required'))
  execute function private.audit_graph_job_outcome();

-- An already observed decision does not append to graph_observations.
create function private.audit_graph_adaptation_observation()
returns trigger language plpgsql security definer set search_path='' as $body$
declare job private.durable_jobs%rowtype; observation jsonb; proposal_reason text;
begin
  select * into strict job from private.durable_jobs where id=new.root_id;
  for observation in select value from jsonb_array_elements(new.graph_observations) with ordinality item(value,position)
    where position>jsonb_array_length(old.graph_observations)
  loop
    select proposal->>'reason' into proposal_reason from jsonb_array_elements(new.graph_proposals) proposal
      where proposal->>'id'=observation->>'proposal_id';
    perform private.record_graph_audit_event(job.workspace_id,job.actor_id,'graph.recovery_observed',
      jsonb_strip_nulls(jsonb_build_object(
        'root_id',new.root_id,'graph_revision',observation->'revision','graph_digest',observation->'graph_digest',
        'observation_digest',observation->'digest','request_id',observation->'controller_id',
        'fence',observation->'fence','observed_at',observation->'created_at',
        'state',observation->'outcome','proposal_id',observation->'proposal_id','reason',proposal_reason
      )));
  end loop;
  return null;
end
$body$;
revoke all on function private.audit_graph_adaptation_observation() from public,anon,authenticated,service_role;

create trigger graph_adaptation_observation_audit after update of graph_observations on private.route_roots
  for each row when (jsonb_array_length(new.graph_observations)>jsonb_array_length(old.graph_observations))
  execute function private.audit_graph_adaptation_observation();
