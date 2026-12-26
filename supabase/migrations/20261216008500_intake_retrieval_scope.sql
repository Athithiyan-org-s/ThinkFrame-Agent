-- Retrieval metadata is advisory. Never authorize evidence on the strength of a ranking.
begin;
alter function private.objective_local_knowledge(uuid,uuid,jsonb,text) rename to objective_before_retrieval;
create function private.objective_local_knowledge(p_workspace uuid,p_actor uuid,p_sources jsonb,p_prompt text)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare s jsonb; provenance jsonb;
begin
  for s in select value from jsonb_array_elements(p_sources) where value ? 'retrieval' loop
    provenance:=s->'retrieval';
    if s->>'kind' is distinct from 'document' or coalesce(provenance->>'method','') not in ('text','vector','hybrid')
      or coalesce(provenance->>'query_digest','') !~ '^[a-f0-9]{64}$' then
      raise exception 'Invalid citation provenance' using errcode='22023';
    end if;
    if provenance->>'collection' is not null then
      perform 1 from private.knowledge_filing where actor_id=p_actor and workspace_id=p_workspace
        and document_id=(s->>'id')::uuid and collection=provenance->>'collection' for share;
      if not found then raise exception 'Collection membership changed' using errcode='42501'; end if;
    end if;
    if provenance->>'method' in ('vector','hybrid') and (
      coalesce(provenance->>'embedding_version','') !~ '^egemma256v2:[0-9a-f]{64}$'
      or coalesce(provenance->>'request_digest','') !~ '^[a-f0-9]{64}$'
      or coalesce(provenance->>'vectors_digest','') !~ '^[a-f0-9]{64}$'
      or not exists(select from private.knowledge_chunks c join private.durable_jobs j on j.resource_id=c.document_id
        where c.document_id=(s->>'id')::uuid and c.ordinal=(s->>'ordinal')::integer
        and c.embedding is not null and c.embedding_version=provenance->>'embedding_version'
        and j.workspace_id=p_workspace and j.kind='knowledge_ingest' and j.state='succeeded'
        and j.result->>'revision'=s->>'version'
        and j.result#>>'{embedding,evidence,version}'=c.embedding_version
        and j.result#>>'{embedding,evidence,model_revision}'=provenance->>'model_revision'
        and j.result#>>'{embedding,evidence_digest}'=private.graph_model_payload_digest(j.result#>'{embedding,evidence}'))
    ) then raise exception 'Re-select a current attested citation' using errcode='42501'; end if;
  end loop;
  return private.objective_before_retrieval(p_workspace,p_actor,p_sources,p_prompt);
end
$body$;
revoke all on function private.objective_local_knowledge(uuid,uuid,jsonb,text) from public,anon,authenticated,service_role;
commit;
