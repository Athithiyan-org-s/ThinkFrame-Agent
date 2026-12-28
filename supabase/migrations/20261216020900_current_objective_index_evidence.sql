-- An attestation belongs to one completed publication. A newer success
-- supersedes it even when the document or model version string is unchanged.
begin;

create or replace function private.citation_index(w uuid,d uuid,v text,rev text,m text) returns text
language sql security definer set search_path='' as $$
  with latest as materialized (
    select j.id,j.actor_id,j.fence,j.result
    from private.durable_jobs j join private.knowledge_documents doc
      on doc.id=j.resource_id and doc.workspace_id=j.workspace_id and doc.author_id=j.actor_id
    where doc.id=d and doc.workspace_id=w and doc.revision=rev and doc.expires_at>clock_timestamp()
      and j.kind='knowledge_ingest' and j.state='succeeded'
    order by j.finished_at desc,j.id desc limit 1
  ), attested as (
    select id,actor_id,fence,result#>'{embedding,evidence}' as evidence,
      result#>>'{embedding,evidence_digest}' as digest
    from latest where result->>'document_id'=d::text and result->>'revision'=rev
  ), stored as (
    -- pgvector's binary format starts with dimension and reserved int16s.
    -- Hash the ordered float32 bytes after that header using the same batch
    -- framing as private.semantic_vector_digest, without a JSON round trip.
    select encode(sha256(int4send(count(*)::int)||int4send(256)||
      string_agg(substr(extensions.vector_send(embedding),5),''::bytea order by ordinal)),'hex') as digest
    from private.knowledge_chunks where document_id=d
    having count(*) between 1 and 64 and count(*)=count(embedding)
       and count(*)=count(*) filter(where embedding_version=v)
  )
  select a.digest from attested a cross join stored s
    where a.evidence->>'version'=v and a.evidence->>'model_revision'=m
      and a.evidence->>'schema'='thinkframe.semantic-evidence.v2'
      and a.evidence->>'kind'='document' and a.evidence->'dimensions'='256'::jsonb
      and a.evidence->'scope' @> jsonb_build_object('job_id',a.id,'workspace_id',w,'actor_id',a.actor_id,
        'document_id',d,'source_revision',rev,'fence',a.fence)
      and a.digest=private.graph_model_payload_digest(a.evidence)
      and a.evidence->>'vectors_digest'=s.digest
      and not exists(select from private.durable_job_events e
        where e.job_id=a.id and e.reason='KNOWLEDGE_INDEX_INVALIDATED')
$$;
revoke all on function private.citation_index(uuid,uuid,text,text,text) from public,anon,authenticated,service_role;

create or replace function private.objective_group_context(p_workspace uuid,p_actor uuid,p_sources jsonb,p_prompt text)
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
      or not exists(select from private.knowledge_documents doc
        where doc.id=(s->>'id')::uuid and doc.workspace_id=p_workspace
          and doc.revision=s->>'version' and doc.expires_at>clock_timestamp()
          and (doc.author_id=p_actor or doc.visibility='workspace') for share)
      or private.citation_index(p_workspace,(s->>'id')::uuid,provenance->>'embedding_version',
        s->>'version',provenance->>'model_revision') is null
    ) then raise exception 'Re-select a current attested citation' using errcode='42501'; end if;
  end loop;
  return private.objective_before_retrieval(p_workspace,p_actor,p_sources,p_prompt);
end
$body$;
revoke all on function private.objective_group_context(uuid,uuid,jsonb,text) from public,anon,authenticated,service_role;

create or replace function public.objective_index_readiness(p_workspace uuid,p_version text,p_revision text,p_documents uuid[])
returns jsonb language plpgsql security definer set search_path='' as $body$
declare actor uuid:=auth.uid(); snapshot jsonb;
begin
  if actor is null or not coalesce(private.job_actor_allowed(p_workspace,actor),false)
    or private.workspace_feature_allowed(p_workspace,'knowledge') is not true
    or p_documents is null or cardinality(p_documents)>12 then
    raise exception 'Knowledge inventory unavailable' using errcode='42501';
  end if;
  with visible as materialized (
    select d.id,d.revision from private.knowledge_documents d
    where d.workspace_id=p_workspace and d.expires_at>clock_timestamp()
      and (d.author_id=actor or d.visibility='workspace')
      and (cardinality(p_documents)=0 or d.id=any(p_documents))
    order by d.created_at desc,d.id limit 33
  ), sample as (
    select v.*,private.knowledge_document_integrity(v.id) as current_source,
      exists(select from private.durable_jobs j where j.workspace_id=p_workspace and j.resource_id=v.id
        and j.kind='knowledge_ingest' and j.state in ('queued','running','reconciliation_required')) as pending,
      private.citation_index(p_workspace,v.id,p_version,v.revision,p_revision) is not null as attested
    from (select * from visible limit 32) v
  ), coverage as (
    select s.id,s.pending,s.current_source,s.attested,count(c.ordinal) as chunks,
      count(c.ordinal) filter(where c.terms is not null) as lexical,
      count(c.ordinal) filter(where c.embedding_version=p_version and c.embedding is not null) as vectors
      from sample s left join private.knowledge_chunks c on c.document_id=s.id
      group by s.id,s.pending,s.current_source,s.attested
  )
  select jsonb_build_object('actor_id',actor,'workspace_id',p_workspace,'sampled',(select count(*)>32 from visible),
    'documents',count(*),'pending',count(*) filter(where pending),
    'text',count(*) filter(where current_source and chunks>0 and chunks=lexical),
    'vector',count(*) filter(where current_source and not pending and attested and chunks>0 and chunks=vectors),
    'hybrid',count(*) filter(where current_source and not pending and attested and chunks>0 and chunks=vectors and chunks=lexical))
    into snapshot from coverage;
  return snapshot;
end
$body$;
revoke all on function public.objective_index_readiness(uuid,text,text,uuid[]) from public,anon,authenticated,service_role;
grant execute on function public.objective_index_readiness(uuid,text,text,uuid[]) to authenticated;
commit;
