-- Operator-attested local embeddings on the existing document/worker ledgers.
-- Requires 009 canonical payload digests and 024 source/retention fencing.
-- Existing vectors and original migration identities are not rewritten. An
-- author-requested reindex atomically replaces the current vector version; an
-- operator may select an earlier independently approved manifest and explicitly
-- reindex for rollback. No old revision-only vector is relabelled as attested.
begin;

create function private.semantic_vector_digest(p_vectors jsonb) returns text
language plpgsql immutable strict set search_path='' as $body$
declare row_value jsonb; item jsonb; component real; payload bytea; count_rows integer; vals real[];
begin
  if jsonb_typeof(p_vectors) is distinct from 'array' or octet_length(p_vectors::text)>750000 then
    raise exception 'Invalid semantic vector batch' using errcode='22023'; end if;
  count_rows:=jsonb_array_length(p_vectors);
  if count_rows not between 1 and 64 then raise exception 'Invalid semantic vector count' using errcode='22023'; end if;
  payload:=int4send(count_rows)||int4send(256);
  for row_value in select rows.entry from jsonb_array_elements(p_vectors) rows(entry) loop
    if jsonb_typeof(row_value) is distinct from 'array' or jsonb_array_length(row_value)<>256 then
      raise exception 'Invalid semantic vector dimension' using errcode='22023'; end if;
    vals:='{}'::real[];
    for item in select elements.element from jsonb_array_elements(row_value) elements(element) loop
      if jsonb_typeof(item) is distinct from 'number' then
        raise exception 'Invalid semantic vector component' using errcode='22023'; end if;
      component:=(item#>>'{}')::real;
      if component='NaN'::real or component='Infinity'::real or component='-Infinity'::real or abs(component)>1.01 then
        raise exception 'Invalid semantic vector component' using errcode='22023'; end if;
      if component=0 then component:=0::real; end if;
      vals:=array_append(vals,component);
      payload:=payload||float4send(component);
    end loop;
    if extensions.vector_norm(vals::extensions.vector(256)) not between 0.99 and 1.01 then
      raise exception 'Semantic vector is not normalized' using errcode='22023'; end if;
  end loop;
  return encode(sha256(payload),'hex');
end
$body$;
revoke all on function private.semantic_vector_digest(jsonb) from public,anon,authenticated,service_role;

create function private.finish_attested_knowledge_ingest_impl(
  p_id uuid,p_worker uuid,p_fence bigint,p_revision text,p_vectors jsonb,p_evidence jsonb
) returns text language plpgsql security definer set search_path='' as $body$
declare
  j private.durable_jobs%rowtype; d private.knowledge_documents%rowtype; request jsonb; scope jsonb;
  texts jsonb; text_digests jsonb; expected integer; affected integer; outcome text; stamp timestamptz;
  evidence_keys text[]:=array['schema','version','manifest_sha256','model_revision','dimensions','kind','scope',
    'request_digest','text_digests','vectors_digest','input_tokens','created_at'];
begin
  if auth.role() is distinct from 'service_role' then raise exception 'Service role required' using errcode='42501'; end if;
  if jsonb_typeof(p_evidence) is distinct from 'object' or octet_length(p_evidence::text)>16384
    or not(p_evidence ?& evidence_keys) or p_evidence-evidence_keys<>'{}'::jsonb
    or p_evidence->>'schema' is distinct from 'thinkframe.semantic-evidence.v2'
    or p_evidence->>'kind' is distinct from 'document' or p_evidence->'dimensions' is distinct from '256'::jsonb
    or coalesce(p_evidence->>'manifest_sha256','') !~ '^[0-9a-f]{64}$'
    or coalesce(p_evidence->>'model_revision','') !~ '^[0-9a-f]{40}$'
    or p_evidence->>'version' is distinct from 'egemma256v2:'||(p_evidence->>'manifest_sha256')
    or coalesce(p_evidence->>'request_digest','') !~ '^[0-9a-f]{64}$'
    or coalesce(p_evidence->>'vectors_digest','') !~ '^[0-9a-f]{64}$'
    or coalesce(p_revision,'') !~ '^[0-9a-f]{64}$' then
    raise exception 'Invalid attested semantic evidence' using errcode='22023'; end if;
  j:=private.knowledge_job_allowed(p_id,p_worker,p_fence);
  select * into d from private.knowledge_documents where id=j.resource_id and workspace_id=j.workspace_id
    and author_id=j.actor_id and expires_at>clock_timestamp() for update;
  if not found or d.revision is distinct from p_revision or not private.knowledge_document_integrity(d.id) then
    raise exception 'Knowledge source changed before attested publication' using errcode='42501'; end if;
  scope:=jsonb_build_object('job_id',j.id,'workspace_id',j.workspace_id,'actor_id',j.actor_id,
    'document_id',d.id,'source_revision',d.revision,'worker_id',p_worker,'fence',p_fence);
  if p_evidence->'scope' is distinct from scope then
    raise exception 'Attested embedding lease or source mismatch' using errcode='42501'; end if;
  if jsonb_typeof(p_evidence->'created_at') is distinct from 'string' then
    raise exception 'Invalid embedding timestamp' using errcode='22023'; end if;
  begin stamp:=(p_evidence->>'created_at')::timestamptz;
  exception when invalid_datetime_format or datetime_field_overflow then
    raise exception 'Invalid embedding timestamp' using errcode='22023'; end;
  if not isfinite(stamp) or stamp<j.created_at-interval '30 seconds'
    or stamp<clock_timestamp()-interval '2 minutes' or stamp>clock_timestamp()+interval '30 seconds' then
    raise exception 'Embedding evidence expired' using errcode='42501'; end if;
  select count(*),jsonb_agg(content order by ordinal),
      jsonb_agg(encode(sha256(convert_to(content,'UTF8')),'hex') order by ordinal)
    into expected,texts,text_digests from private.knowledge_chunks where document_id=d.id;
  if expected not between 1 and 64 or p_evidence->'text_digests' is distinct from text_digests
    or jsonb_typeof(p_evidence->'input_tokens') is distinct from 'array'
    or jsonb_array_length(p_evidence->'input_tokens')<>expected then
    raise exception 'Attested embedding source batch changed' using errcode='42501'; end if;
  if exists(select 1 from jsonb_array_elements(p_evidence->'input_tokens') tokens(value)
    where case when jsonb_typeof(tokens.value)='number' and tokens.value::text ~ '^[1-9][0-9]{0,3}$'
      then (tokens.value::text)::integer>2048 else true end) then
    raise exception 'Invalid loaded-tokenizer evidence' using errcode='22023'; end if;
  request:=jsonb_build_object('schema','thinkframe.semantic-request.v2','version',p_evidence->>'version',
    'manifest_sha256',p_evidence->>'manifest_sha256','model_revision',p_evidence->>'model_revision',
    'kind','document','scope',scope,'texts',texts);
  if p_evidence->>'request_digest' is distinct from private.graph_model_payload_digest(request)
    or p_evidence->>'vectors_digest' is distinct from private.semantic_vector_digest(p_vectors)
    or jsonb_array_length(p_vectors)<>expected then
    raise exception 'Attested embedding request or vector mismatch' using errcode='42501'; end if;
  -- The original source-integrity, membership, lease, cancellation and atomic
  -- terminal-state contract remains authoritative. No separate ingestion job.
  outcome:=private.finish_knowledge_ingest_impl(p_id,p_worker,p_fence,p_revision,p_vectors);
  if outcome is distinct from 'SUCCEEDED' then raise exception 'Attested semantic commit unavailable' using errcode='42501'; end if;
  update private.knowledge_chunks set embedding_version=p_evidence->>'version'
    where document_id=d.id and embedding is not null;
  get diagnostics affected=row_count;
  if affected<>expected then raise exception 'Invalid semantic vector publication' using errcode='22023'; end if;
  -- Retain content-free provenance in the existing durable receipt. No prompt,
  -- source text, model path, credential or extra user execution grant is saved.
  update private.durable_jobs set result=result||jsonb_build_object('embedding',jsonb_build_object(
    'evidence',p_evidence,'evidence_digest',private.graph_model_payload_digest(p_evidence),'committed_at',clock_timestamp()))
    where id=j.id and workspace_id=j.workspace_id and actor_id=j.actor_id
      and state='succeeded' and fence=p_fence and result->>'revision'=p_revision;
  if not found then raise exception 'Semantic receipt publication lost' using errcode='42501'; end if;
  return outcome;
end
$body$;
revoke all on function private.finish_attested_knowledge_ingest_impl(uuid,uuid,bigint,text,jsonb,jsonb)
  from public,anon,authenticated,service_role;
grant execute on function private.finish_attested_knowledge_ingest_impl(uuid,uuid,bigint,text,jsonb,jsonb) to service_role;
create function public.finish_attested_knowledge_ingest(
  p_id uuid,p_worker uuid,p_fence bigint,p_revision text,p_vectors jsonb,p_evidence jsonb
) returns text language sql security invoker set search_path='' as $body$
  select private.finish_attested_knowledge_ingest_impl(p_id,p_worker,p_fence,p_revision,p_vectors,p_evidence)
$body$;
revoke all on function public.finish_attested_knowledge_ingest(uuid,uuid,bigint,text,jsonb,jsonb)
  from public,anon,authenticated,service_role;
grant execute on function public.finish_attested_knowledge_ingest(uuid,uuid,bigint,text,jsonb,jsonb) to service_role;

-- The historical implementation and receipts remain intact. Old workers must
-- be explicitly upgraded; revision-only evidence cannot publish new semantic
-- vectors. Deterministic offline embeddings keep their own separate entrypoint.
revoke all on function public.finish_semantic_knowledge_ingest(uuid,uuid,bigint,text,jsonb,text),
  private.finish_semantic_knowledge_ingest_impl(uuid,uuid,bigint,text,jsonb,text)
  from public,anon,authenticated,service_role;

commit;

