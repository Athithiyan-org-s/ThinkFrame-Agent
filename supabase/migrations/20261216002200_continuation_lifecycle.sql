-- A deleted prior part may already have lost its own grant payload. Match
-- successor lineage independently of the original grant's retention state.
create or replace function private.erase_graph_models_before_source_delete() returns trigger
language plpgsql security definer set search_path='' as $$
declare target uuid;
begin
 for target in select r.root_id from private.route_roots r where r.graph_requested and (
   exists(select 1 from jsonb_array_elements(r.graph_revisions) h
     where h#>>'{continuation,receipt,job_id}'=old.id::text)
   or exists(select 1 from jsonb_array_elements(r.graph_authorizations) g
      where g->>'action' in ('local','gemini') and g->>'payload_erased_at' is null
        and (g->>'request_id'=old.id::text or r.root_id=old.id
          or exists(select 1 from jsonb_array_elements(g->'sources') s where s->>'id'=old.id::text))))
   order by r.root_id loop
   perform private.erase_graph_model_payloads(target,old.id);
 end loop;
 return old;
end $$;

create function private.audit_continuation_lifecycle() returns trigger
language plpgsql security definer set search_path='' as $$
declare item jsonb; idx integer; metadata jsonb; binding jsonb; j private.durable_jobs%rowtype;
begin
 select * into j from private.durable_jobs where id=new.root_id;
 if not found then return null; end if;
 for item,idx in select value,ordinality::integer-1 from jsonb_array_elements(new.graph_proposals) with ordinality
    where value ? 'continuation' loop
   binding:=item->'continuation';
   metadata:=jsonb_build_object('root_id',new.root_id,'proposal_id',item->'id',
     'node',binding->'successor','previous_node',binding->'node','previous_job',binding#>'{receipt,job_id}',
     'graph_digest',item->'new_graph_digest','graph_revision',item->'revision');
   if idx>=jsonb_array_length(old.graph_proposals) then
     perform private.record_graph_audit_event(j.workspace_id,j.actor_id,'graph.continuation_requested',metadata);
   elsif old.graph_proposals->idx->>'payload_erased_at' is null and item->>'payload_erased_at' is not null
      and (item->>'expires_at')::timestamptz<=clock_timestamp()
      and not exists(select 1 from jsonb_array_elements(new.graph_revisions) h where h->>'proposal_id'=item->>'id') then
     perform private.record_graph_audit_event(j.workspace_id,j.actor_id,'graph.continuation_expired',metadata);
   end if;
   if new.graph_revision>old.graph_revision and new.graph_revisions-> -1->>'proposal_id'=item->>'id' then
     perform private.record_graph_audit_event(j.workspace_id,j.actor_id,'graph.successor_created',metadata);
     perform private.record_graph_audit_event(j.workspace_id,j.actor_id,'graph.continuation_authorization_required',metadata);
   end if;
 end loop;
 return null;
end $$;
revoke all on function private.audit_continuation_lifecycle() from public,anon,authenticated,service_role;
create trigger continuation_lifecycle after update of graph_proposals,graph_revision on private.route_roots
 for each row when (new.graph_proposals is distinct from old.graph_proposals or new.graph_revision<>old.graph_revision)
 execute function private.audit_continuation_lifecycle();
