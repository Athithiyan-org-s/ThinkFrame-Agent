-- Price a local graph operation against both reservation ledgers. Review
-- signs this snapshot. Admission independently enforces current capacity.
alter function public.review_graph_model_operation(uuid,uuid,text,text,uuid,jsonb,integer,integer)
 rename to review_model_before_local_budget;
alter function public.review_model_before_local_budget(uuid,uuid,text,text,uuid,jsonb,integer,integer)
 set schema private;
revoke all on function private.review_model_before_local_budget(uuid,uuid,text,text,uuid,jsonb,integer,integer)
 from public,anon,authenticated,service_role;
create function public.review_graph_model_operation(
 p_workspace uuid,p_root uuid,p_graph_digest text,p_node text,p_request_id uuid,
 p_selection jsonb,p_seconds integer,p_delay integer
) returns jsonb language plpgsql security definer set search_path='' as $$
declare response jsonb; review jsonb; t private.route_roots%rowtype; b private.local_prompt_budgets%rowtype;
 budget jsonb; prior jsonb;
begin
 response:=private.review_model_before_local_budget(p_workspace,p_root,p_graph_digest,p_node,
   p_request_id,p_selection,p_seconds,p_delay);
 if p_selection->>'action' is distinct from 'local' then return response; end if;
 select * into strict t from private.route_roots where root_id=p_root and graph_digest=p_graph_digest;
 select * into b from private.local_prompt_budgets where root_id=p_root;
 budget:=jsonb_build_object('revision',t.resource_budget_revision,
   'input_limit',coalesce(b.input_limit,65536),'input_reserved',coalesce(b.input_reserved,0),
   'output_limit',coalesce(b.output_limit,5120),'output_reserved',greatest(t.local_output_reserved,coalesce(b.output_reserved,0)));
 review:=response->'review'||jsonb_build_object('local_budget',budget,'graph_revision',t.graph_revision);
 if p_node=private.graph_final_node_id(t.graph_plan) then
   select jsonb_agg(jsonb_build_object('source_revision',h->'previous_revision',
     'source_graph_digest',h->'previous_graph_digest','binding',h->'continuation') order by i)
     into prior from jsonb_array_elements(t.graph_revisions) with ordinality x(h,i) where h ? 'continuation';
   if prior is not null then
     review:=review||jsonb_build_object('continuation_lineage',prior);
   end if;
 end if;
 if octet_length(review::text)>16384 then
   raise exception 'Exact operation exceeds review capacity' using errcode='22023';
 end if;
 return response||jsonb_build_object('review',review,'review_digest',private.graph_model_payload_digest(review));
end $$;
revoke all on function public.review_graph_model_operation(uuid,uuid,text,text,uuid,jsonb,integer,integer)
 from public,anon,authenticated,service_role;
grant execute on function public.review_graph_model_operation(uuid,uuid,text,text,uuid,jsonb,integer,integer)
 to authenticated;
