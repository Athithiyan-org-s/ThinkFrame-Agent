-- Declining an unapproved successor uses the owner-confirmed node cancellation.
-- Already granted nodes retain the distinct revocation/cancellation history.
create function private.audit_continuation_decline() returns trigger
language plpgsql security definer set search_path='' as $$
declare node_id text:=private.graph_final_node_id(new.graph_plan); decision jsonb;
begin
 if new.graph_revisions-> -1#>>'{continuation,successor}' is distinct from node_id
    or exists(select 1 from jsonb_array_elements(new.graph_authorizations) g
      where g->>'node'=node_id and g->>'graph_digest'=new.graph_digest)
    or exists(select 1 from private.route_legs where root_id=new.root_id and graph_node=node_id)
 then return null; end if;
 select c into decision from jsonb_array_elements(new.graph_cancellations) with ordinality x(c,i)
   where i>jsonb_array_length(old.graph_cancellations) and c->>'node'=node_id
     and c->>'graph_digest'=new.graph_digest and c->>'branch_root'=node_id;
 if found then
   perform private.record_graph_audit_event((decision->>'workspace_id')::uuid,(decision->>'actor_id')::uuid,
     'graph.continuation_authorization_denied',jsonb_build_object('root_id',new.root_id,
       'graph_digest',new.graph_digest,'graph_revision',new.graph_revision,'node',node_id,
       'proposal_id',new.graph_revisions-> -1->'proposal_id','reason','owner_cancelled_before_grant'));
 end if;
 return null;
end $$;
revoke all on function private.audit_continuation_decline() from public,anon,authenticated,service_role;
create trigger continuation_decline after update of graph_cancellations on private.route_roots
 for each row when (jsonb_array_length(new.graph_cancellations)>jsonb_array_length(old.graph_cancellations))
 execute function private.audit_continuation_decline();

create function private.audit_graph_prompt_recovery() returns trigger
language plpgsql security definer set search_path='' as $$
declare leg private.route_legs%rowtype; j private.durable_jobs%rowtype;
begin
 select * into leg from private.route_legs where id=new.run_id and graph_node is not null;
 if not found then return null; end if;
 select * into strict j from private.durable_jobs where id=leg.id;
 perform private.record_graph_audit_event(j.workspace_id,j.actor_id,'graph.prompt_recovery_started',
   jsonb_build_object('root_id',leg.root_id,'node',leg.graph_node,'request_id',new.run_id,
     'attempt',j.attempt,'prior_fence',old.fence,'fence',new.fence,'prompt_digest',new.prompt_digest));
 return null;
end $$;
revoke all on function private.audit_graph_prompt_recovery() from public,anon,authenticated,service_role;
create trigger graph_prompt_recovery after update of attempt_history on private.local_prompt_reservations
 for each row when (new.node='answer' and new.attempt_history is distinct from old.attempt_history
   and new.attempt_history-> -1->>'event'='pre_dispatch_recovered')
 execute function private.audit_graph_prompt_recovery();
