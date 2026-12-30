begin;

-- A new service-only entry point reuses the existing fenced, atomic commit.
-- Its version change is in the same transaction as the vector and terminal job
-- writes. The legacy offline entry point and all caller RLS policies stay intact.
create function private.finish_semantic_knowledge_ingest_impl(
  p_id uuid,p_worker uuid,p_fence bigint,p_revision text,p_vectors jsonb,p_version text
) returns text language plpgsql security definer set search_path='' as $$
declare j private.durable_jobs%rowtype; outcome text; affected integer; expected integer;
begin
  if p_version is null or p_version !~ '^embeddinggemma-300m-256:[0-9a-f]{40}$' then
    raise exception 'Invalid semantic model revision' using errcode='22023';
  end if;
  j:=private.knowledge_job_allowed(p_id,p_worker,p_fence);
  select count(*) into expected from private.knowledge_chunks where document_id=j.resource_id;
  outcome:=private.finish_knowledge_ingest_impl(p_id,p_worker,p_fence,p_revision,p_vectors);
  if outcome<>'SUCCEEDED' then raise exception 'Semantic commit unavailable' using errcode='42501'; end if;
  update private.knowledge_chunks set embedding_version=p_version
    where document_id=j.resource_id and embedding is not null;
  get diagnostics affected = row_count;
  if affected<>expected or affected<1 then raise exception 'Invalid semantic vector batch' using errcode='22023'; end if;
  return outcome;
end $$;
revoke all on function private.finish_semantic_knowledge_ingest_impl(uuid,uuid,bigint,text,jsonb,text)
  from public,anon,authenticated,service_role;
grant execute on function private.finish_semantic_knowledge_ingest_impl(uuid,uuid,bigint,text,jsonb,text) to service_role;
create function public.finish_semantic_knowledge_ingest(
  p_id uuid,p_worker uuid,p_fence bigint,p_revision text,p_vectors jsonb,p_version text
) returns text language sql security invoker set search_path='' as $$
  select private.finish_semantic_knowledge_ingest_impl(p_id,p_worker,p_fence,p_revision,p_vectors,p_version)
$$;
revoke all on function public.finish_semantic_knowledge_ingest(uuid,uuid,bigint,text,jsonb,text)
  from public,anon,authenticated,service_role;
grant execute on function public.finish_semantic_knowledge_ingest(uuid,uuid,bigint,text,jsonb,text) to service_role;
commit;
