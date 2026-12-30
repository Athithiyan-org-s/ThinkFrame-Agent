-- Keep the original lease checks. Send hashes, never a second copy of private text.
alter function public.read_graph_model_authorization(uuid,uuid,bigint) rename to read_graph_grant_before_parts;
alter function public.read_graph_grant_before_parts(uuid,uuid,bigint) set schema private;
revoke all on function private.read_graph_grant_before_parts(uuid,uuid,bigint)
 from public,anon,authenticated,service_role;

create function public.read_graph_model_authorization(p_id uuid,p_worker uuid,p_fence bigint)
returns jsonb language plpgsql security definer set search_path='' as $$
declare contract jsonb; parts jsonb; digests jsonb; tree private.route_roots%rowtype;
begin
 contract:=private.read_graph_grant_before_parts(p_id,p_worker,p_fence);
 if contract->>'action' is distinct from 'local' then return contract; end if;
 select * into strict tree from private.route_roots where root_id=(contract->>'root_id')::uuid;
 if contract->>'node' is distinct from private.graph_final_node_id(tree.graph_plan) then return contract; end if;
 parts:=private.synthesis_history((contract->>'workspace_id')::uuid,(contract->>'actor_id')::uuid,tree.root_id);
 if parts is null then raise exception 'Prior release lost' using errcode='42501'; end if;
 if parts='[]'::jsonb then return contract; end if;
 select jsonb_agg(p->'digest' order by i) into digests from jsonb_array_elements(parts) with ordinality x(p,i);
 return contract||jsonb_build_object('prior_output_digests',digests);
end $$;
revoke all on function public.read_graph_model_authorization(uuid,uuid,bigint) from public,anon,authenticated,service_role;
grant execute on function public.read_graph_model_authorization(uuid,uuid,bigint) to service_role;

create function private.audit_synthesis_dispatch() returns trigger
language plpgsql security definer set search_path='' as $$
declare j private.durable_jobs%rowtype; l private.route_legs%rowtype; tree private.route_roots%rowtype;
 event_name text;
begin
 select * into l from private.route_legs where id=new.run_id and graph_node is not null;
 if not found then return null; end if;
 select * into strict tree from private.route_roots where root_id=l.root_id;
 if l.graph_node is distinct from private.graph_final_node_id(tree.graph_plan) then return null; end if;
 select * into strict j from private.durable_jobs where id=new.run_id;
 event_name:=case new.dispatch_state when 'dispatched' then 'graph.synthesis_dispatch_started'
   when 'settled' then 'graph.synthesis_usage_settled'
   when 'uncertain' then 'graph.synthesis_dispatch_interrupted' end;
 if event_name is not null then
   perform private.record_graph_audit_event(j.workspace_id,j.actor_id,event_name,
     jsonb_strip_nulls(jsonb_build_object('root_id',tree.root_id,'node',l.graph_node,
       'request_id',j.id,'graph_digest',tree.graph_digest,'graph_revision',tree.graph_revision,
       'attempt',j.attempt,'fence',new.fence,'prompt_digest',new.prompt_digest,
       'input_tokens',new.input_tokens,'output_limit',new.output_tokens,
       'actual_output_tokens',new.actual_output_tokens,'state',new.dispatch_state)));
 end if;
 return null;
end $$;
revoke all on function private.audit_synthesis_dispatch() from public,anon,authenticated,service_role;
create trigger synthesis_dispatch_transition after update of dispatch_state on private.local_prompt_reservations
 for each row when (new.node='answer' and new.dispatch_state is distinct from old.dispatch_state)
 execute function private.audit_synthesis_dispatch();
