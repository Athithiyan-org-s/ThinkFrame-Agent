-- Emit content-free governance audit events for graph plan binding,
-- operation/node authorizations, revocations, cancellations, budget limit
-- changes, and immutable revision acceptances. Existing execution, locking,
-- authorization, and replay semantics remain authoritative and unchanged.
begin;

create function private.record_graph_audit_event(
  p_workspace uuid,
  p_actor uuid,
  p_event_type text,
  p_metadata jsonb default '{}'::jsonb
) returns void language plpgsql security definer set search_path='' as $body$
begin
  if p_workspace is null or coalesce(p_event_type, '') !~ '^graph\.[a-z0-9_]{1,64}$' then
    raise exception 'Invalid graph audit event' using errcode='22023';
  end if;
  insert into public.audit_events(actor_user_id, workspace_id, event_type, metadata)
  values (p_actor, p_workspace, p_event_type, coalesce(p_metadata, '{}'::jsonb));
end
$body$;
revoke all on function private.record_graph_audit_event(uuid, uuid, text, jsonb)
  from public, anon, authenticated, service_role;

alter function public.review_route_graph(uuid, uuid, boolean, text)
  rename to review_route_graph_before_audit;
alter function public.review_route_graph_before_audit(uuid, uuid, boolean, text) set schema private;
revoke all on function private.review_route_graph_before_audit(uuid, uuid, boolean, text)
  from public, anon, authenticated, service_role;

create function public.review_route_graph(
  p_workspace uuid, p_root uuid, p_bind boolean default false, p_digest text default null
) returns jsonb language plpgsql security definer set search_path='' as $body$
declare
  actor uuid := auth.uid();
  was_bound boolean;
  result jsonb;
begin
  if p_bind is not true then
    return private.review_route_graph_before_audit(p_workspace, p_root, p_bind, p_digest);
  end if;
  if actor is not null and private.job_actor_allowed(p_workspace, actor) then
    select (r.graph_plan is not null) into was_bound
      from private.route_roots r
      join private.durable_jobs j on j.id = r.root_id
      where r.root_id = p_root and j.workspace_id = p_workspace and j.actor_id = actor
        and j.kind = 'local_chat' and r.graph_requested
      for update of r;
  end if;
  result := private.review_route_graph_before_audit(p_workspace, p_root, p_bind, p_digest);
  if was_bound is false and result->>'state' = 'bound' then
    perform private.record_graph_audit_event(
      p_workspace,
      actor,
      'graph.plan_bound',
      jsonb_build_object(
        'root_id', p_root,
        'graph_digest', result->>'graph_digest',
        'graph_revision', result->'graph_revision',
        'node_count', jsonb_array_length(coalesce(result->'nodes', '[]'::jsonb))
      )
    );
  end if;
  return result;
end
$body$;
revoke all on function public.review_route_graph(uuid, uuid, boolean, text)
  from public, anon, authenticated, service_role;
grant execute on function public.review_route_graph(uuid, uuid, boolean, text) to authenticated;

alter function public.authorize_graph_nodes(uuid, uuid, text, text[], boolean)
  rename to authorize_graph_nodes_before_audit;
alter function public.authorize_graph_nodes_before_audit(uuid, uuid, text, text[], boolean) set schema private;
revoke all on function private.authorize_graph_nodes_before_audit(uuid, uuid, text, text[], boolean)
  from public, anon, authenticated, service_role;

create function public.authorize_graph_nodes(
  p_workspace uuid, p_root uuid, p_graph_digest text, p_nodes text[], p_consent boolean
) returns jsonb language plpgsql security definer set search_path='' as $body$
declare
  actor uuid := auth.uid();
  before_count integer;
  result jsonb;
  newly_granted jsonb;
begin
  if actor is not null and private.job_actor_allowed(p_workspace, actor) then
    select jsonb_array_length(r.graph_authorizations) into before_count
      from private.route_roots r
      join private.durable_jobs j on j.id = r.root_id
      where r.root_id = p_root and j.workspace_id = p_workspace and j.actor_id = actor
        and j.kind = 'local_chat' and r.graph_requested
      for update of r;
  end if;
  result := private.authorize_graph_nodes_before_audit(p_workspace, p_root, p_graph_digest, p_nodes, p_consent);
  if before_count is not null then
    select coalesce(jsonb_agg(value->>'node' order by ordinal), '[]'::jsonb) into newly_granted
      from private.route_roots r,
        lateral jsonb_array_elements(r.graph_authorizations) with ordinality as items(value, ordinal)
      where r.root_id = p_root and ordinal > before_count;
    if jsonb_array_length(newly_granted) > 0 then
      perform private.record_graph_audit_event(
        p_workspace,
        actor,
        'graph.nodes_authorized',
        jsonb_build_object(
          'root_id', p_root,
          'graph_digest', p_graph_digest,
          'nodes', newly_granted,
          'grant_count', jsonb_array_length(newly_granted)
        )
      );
    end if;
  end if;
  return result;
end
$body$;
revoke all on function public.authorize_graph_nodes(uuid, uuid, text, text[], boolean)
  from public, anon, authenticated, service_role;
grant execute on function public.authorize_graph_nodes(uuid, uuid, text, text[], boolean) to authenticated;

alter function public.authorize_graph_model_operation(uuid, uuid, text, text, uuid, text, jsonb, boolean, boolean)
  rename to authorize_graph_model_before_audit;
alter function public.authorize_graph_model_before_audit(uuid, uuid, text, text, uuid, text, jsonb, boolean, boolean)
  set schema private;
revoke all on function private.authorize_graph_model_before_audit(uuid, uuid, text, text, uuid, text, jsonb, boolean, boolean)
  from public, anon, authenticated, service_role;

create function public.authorize_graph_model_operation(
  p_workspace uuid, p_root uuid, p_graph_digest text, p_node text, p_request_id uuid,
  p_review_digest text, p_contract jsonb, p_consent boolean, p_context_transfer_consent boolean default false
) returns jsonb language plpgsql security definer set search_path='' as $body$
declare
  actor uuid := auth.uid();
  before_count integer;
  result jsonb;
  new_grant jsonb;
begin
  if actor is not null and private.job_actor_allowed(p_workspace, actor) then
    select jsonb_array_length(r.graph_authorizations) into before_count
      from private.route_roots r
      join private.durable_jobs j on j.id = r.root_id
      where r.root_id = p_root and r.graph_digest = p_graph_digest and r.graph_requested
        and j.workspace_id = p_workspace and j.actor_id = actor
      for update of r;
  end if;
  result := private.authorize_graph_model_before_audit(
    p_workspace, p_root, p_graph_digest, p_node, p_request_id, p_review_digest,
    p_contract, p_consent, p_context_transfer_consent
  );
  if before_count is not null then
    select value into new_grant
      from private.route_roots r,
        lateral jsonb_array_elements(r.graph_authorizations) with ordinality as items(value, ordinal)
      where r.root_id = p_root and ordinal > before_count and value->>'request_id' = p_request_id::text
      order by ordinal desc limit 1;
    if found then
      perform private.record_graph_audit_event(
        p_workspace,
        actor,
        'graph.model_authorized',
        jsonb_build_object(
          'root_id', p_root,
          'node', p_node,
          'request_id', p_request_id,
          'action', new_grant->>'action',
          'model_id', new_grant#>>'{selection,model_id}',
          'graph_digest', p_graph_digest,
          'grant_digest', new_grant->>'grant_digest',
          'review_digest', p_review_digest,
          'context_transfer_consent', coalesce((new_grant->'context_transfer_consent')::boolean, false)
        )
      );
    end if;
  end if;
  return result;
end
$body$;
revoke all on function public.authorize_graph_model_operation(uuid, uuid, text, text, uuid, text, jsonb, boolean, boolean)
  from public, anon, authenticated, service_role;
grant execute on function public.authorize_graph_model_operation(uuid, uuid, text, text, uuid, text, jsonb, boolean, boolean)
  to authenticated;

alter function public.authorize_graph_media_operation(uuid, uuid, text, text, uuid, text, jsonb, boolean)
  rename to authorize_graph_media_before_audit;
alter function public.authorize_graph_media_before_audit(uuid, uuid, text, text, uuid, text, jsonb, boolean)
  set schema private;
revoke all on function private.authorize_graph_media_before_audit(uuid, uuid, text, text, uuid, text, jsonb, boolean)
  from public, anon, authenticated, service_role;

create function public.authorize_graph_media_operation(
  p_workspace uuid, p_root uuid, p_graph_digest text, p_node text, p_request_id uuid,
  p_review_digest text, p_contract jsonb, p_consent boolean
) returns jsonb language plpgsql security definer set search_path='' as $body$
declare
  actor uuid := auth.uid();
  before_count integer;
  result jsonb;
  new_grant jsonb;
begin
  if actor is not null and private.job_actor_allowed(p_workspace, actor) then
    select jsonb_array_length(r.graph_authorizations) into before_count
      from private.route_roots r
      join private.durable_jobs j on j.id = r.root_id
      where r.root_id = p_root and r.graph_digest = p_graph_digest and r.graph_requested
        and j.workspace_id = p_workspace and j.actor_id = actor
      for update of r;
  end if;
  result := private.authorize_graph_media_before_audit(
    p_workspace, p_root, p_graph_digest, p_node, p_request_id, p_review_digest, p_contract, p_consent
  );
  if before_count is not null then
    select value into new_grant
      from private.route_roots r,
        lateral jsonb_array_elements(r.graph_authorizations) with ordinality as items(value, ordinal)
      where r.root_id = p_root and ordinal > before_count and value->>'request_id' = p_request_id::text
      order by ordinal desc limit 1;
    if found then
      perform private.record_graph_audit_event(
        p_workspace,
        actor,
        'graph.media_authorized',
        jsonb_build_object(
          'root_id', p_root,
          'node', p_node,
          'request_id', p_request_id,
          'family', new_grant#>>'{selection,route,family}',
          'prompt', new_grant#>>'{selection,prompt}',
          'graph_digest', p_graph_digest,
          'grant_digest', new_grant->>'grant_digest',
          'review_digest', p_review_digest
        )
      );
    end if;
  end if;
  return result;
end
$body$;
revoke all on function public.authorize_graph_media_operation(uuid, uuid, text, text, uuid, text, jsonb, boolean)
  from public, anon, authenticated, service_role;
grant execute on function public.authorize_graph_media_operation(uuid, uuid, text, text, uuid, text, jsonb, boolean)
  to authenticated;

alter function public.revoke_graph_node_authorization(uuid, uuid, text, text, boolean)
  rename to revoke_graph_node_before_audit;
alter function public.revoke_graph_node_before_audit(uuid, uuid, text, text, boolean) set schema private;
revoke all on function private.revoke_graph_node_before_audit(uuid, uuid, text, text, boolean)
  from public, anon, authenticated, service_role;

create function public.revoke_graph_node_authorization(
  p_workspace uuid, p_root uuid, p_graph_digest text, p_node text, p_consent boolean
) returns jsonb language plpgsql security definer set search_path='' as $body$
declare
  actor uuid := auth.uid();
  result jsonb;
begin
  result := private.revoke_graph_node_before_audit(p_workspace, p_root, p_graph_digest, p_node, p_consent);
  if result->>'state' = 'revoked' then
    perform private.record_graph_audit_event(
      p_workspace,
      actor,
      'graph.authorization_revoked',
      jsonb_build_object(
        'root_id', p_root,
        'node', p_node,
        'graph_digest', p_graph_digest,
        'job_id', result->'job_id',
        'job_state', result->'job_state'
      )
    );
  end if;
  return result;
end
$body$;
revoke all on function public.revoke_graph_node_authorization(uuid, uuid, text, text, boolean)
  from public, anon, authenticated, service_role;
grant execute on function public.revoke_graph_node_authorization(uuid, uuid, text, text, boolean) to authenticated;

alter function public.cancel_reviewed_graph_nodes(uuid, uuid, text, text, boolean, boolean)
  rename to cancel_reviewed_graph_before_audit;
alter function public.cancel_reviewed_graph_before_audit(uuid, uuid, text, text, boolean, boolean) set schema private;
revoke all on function private.cancel_reviewed_graph_before_audit(uuid, uuid, text, text, boolean, boolean)
  from public, anon, authenticated, service_role;

create function public.cancel_reviewed_graph_nodes(
  p_workspace uuid, p_root uuid, p_graph_digest text, p_node text, p_branch boolean, p_consent boolean
) returns jsonb language plpgsql security definer set search_path='' as $body$
declare
  actor uuid := auth.uid();
  before_count integer;
  result jsonb;
  new_cancelled jsonb;
begin
  if actor is not null and private.job_actor_allowed(p_workspace, actor) then
    select jsonb_array_length(r.graph_cancellations) into before_count
      from private.route_roots r
      join private.durable_jobs j on j.id = r.root_id
      where r.root_id = p_root and j.workspace_id = p_workspace and j.actor_id = actor
        and r.graph_requested and r.graph_digest = p_graph_digest
      for update of r;
  end if;
  result := private.cancel_reviewed_graph_before_audit(
    p_workspace, p_root, p_graph_digest, p_node, p_branch, p_consent
  );
  if before_count is not null then
    select coalesce(jsonb_agg(value->>'node' order by ordinal), '[]'::jsonb) into new_cancelled
      from private.route_roots r,
        lateral jsonb_array_elements(r.graph_cancellations) with ordinality as items(value, ordinal)
      where r.root_id = p_root and ordinal > before_count;
    if jsonb_array_length(new_cancelled) > 0 then
      perform private.record_graph_audit_event(
        p_workspace,
        actor,
        'graph.nodes_cancelled',
        jsonb_build_object(
          'root_id', p_root,
          'graph_node', p_node,
          'graph_digest', p_graph_digest,
          'operation', result->>'operation',
          'cancelled_nodes', new_cancelled
        )
      );
    end if;
  end if;
  return result;
end
$body$;
revoke all on function public.cancel_reviewed_graph_nodes(uuid, uuid, text, text, boolean, boolean)
  from public, anon, authenticated, service_role;
grant execute on function public.cancel_reviewed_graph_nodes(uuid, uuid, text, text, boolean, boolean)
  to authenticated;

alter function public.accept_graph_revision(uuid, uuid, text, uuid, text, boolean)
  rename to accept_graph_revision_before_audit;
alter function public.accept_graph_revision_before_audit(uuid, uuid, text, uuid, text, boolean) set schema private;
revoke all on function private.accept_graph_revision_before_audit(uuid, uuid, text, uuid, text, boolean)
  from public, anon, authenticated, service_role;

create function public.accept_graph_revision(
  p_workspace uuid, p_root uuid, p_graph_digest text, p_proposal uuid, p_proposal_digest text, p_consent boolean
) returns jsonb language plpgsql security definer set search_path='' as $body$
declare
  actor uuid := auth.uid();
  before_revision integer;
  result jsonb;
  accepted_entry jsonb;
begin
  if actor is not null and private.job_actor_allowed(p_workspace, actor) then
    select r.graph_revision into before_revision
      from private.route_roots r
      join private.durable_jobs j on j.id = r.root_id
      where r.root_id = p_root and j.workspace_id = p_workspace and j.actor_id = actor
      for update of r;
  end if;
  result := private.accept_graph_revision_before_audit(
    p_workspace, p_root, p_graph_digest, p_proposal, p_proposal_digest, p_consent
  );
  if before_revision is not null and (result->>'graph_revision')::integer > before_revision then
    select h into accepted_entry
      from private.route_roots r, lateral jsonb_array_elements(r.graph_revisions) h
      where r.root_id = p_root and h->>'proposal_id' = p_proposal::text
      limit 1;
    perform private.record_graph_audit_event(
      p_workspace,
      actor,
      'graph.revision_accepted',
      jsonb_build_object(
        'root_id', p_root,
        'proposal_id', p_proposal,
        'proposal_digest', p_proposal_digest,
        'previous_revision', result->'previous_revision',
        'graph_revision', result->'graph_revision',
        'previous_graph_digest', p_graph_digest,
        'graph_digest', result->>'graph_digest',
        'reason', accepted_entry->>'reason',
        'partial_result', coalesce((accepted_entry->'partial_result')::boolean, false),
        'replacements', coalesce(accepted_entry->'replacements', '{}'::jsonb),
        'execution_authorized', false
      )
    );
  end if;
  return result;
end
$body$;
revoke all on function public.accept_graph_revision(uuid, uuid, text, uuid, text, boolean)
  from public, anon, authenticated, service_role;
grant execute on function public.accept_graph_revision(uuid, uuid, text, uuid, text, boolean) to authenticated;

alter function public.configure_graph_resource_limits(uuid, uuid, integer, text, jsonb, boolean)
  rename to configure_graph_resource_limits_before_audit;
alter function public.configure_graph_resource_limits_before_audit(uuid, uuid, integer, text, jsonb, boolean)
  set schema private;
revoke all on function private.configure_graph_resource_limits_before_audit(uuid, uuid, integer, text, jsonb, boolean)
  from public, anon, authenticated, service_role;

create function public.configure_graph_resource_limits(
  p_workspace uuid, p_root uuid, p_expected integer, p_digest text, p_limits jsonb, p_consent boolean
) returns jsonb language plpgsql security definer set search_path='' as $body$
declare
  actor uuid := auth.uid();
  before_revision integer;
  result jsonb;
begin
  if actor is not null and private.job_actor_allowed(p_workspace, actor) then
    select r.resource_budget_revision into before_revision
      from private.route_roots r
      join private.durable_jobs j on j.id = r.root_id
      where r.root_id = p_root and j.workspace_id = p_workspace and j.actor_id = actor
      for update of r;
  end if;
  result := private.configure_graph_resource_limits_before_audit(
    p_workspace, p_root, p_expected, p_digest, p_limits, p_consent
  );
  if before_revision is not null and (result->>'revision')::integer > before_revision then
    perform private.record_graph_audit_event(
      p_workspace,
      actor,
      'graph.root_budget_configured',
      jsonb_build_object(
        'root_id', p_root,
        'previous_revision', p_expected,
        'revision', result->'revision',
        'limits', p_limits
      )
    );
  end if;
  return result;
end
$body$;
revoke all on function public.configure_graph_resource_limits(uuid, uuid, integer, text, jsonb, boolean)
  from public, anon, authenticated, service_role;
grant execute on function public.configure_graph_resource_limits(uuid, uuid, integer, text, jsonb, boolean)
  to authenticated;

commit;
