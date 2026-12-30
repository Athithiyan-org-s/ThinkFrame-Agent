-- Store a one-way proof in the same transaction as vector publication. Keep
-- the public job result shape, including attestation, unchanged.
alter table private.durable_jobs add column knowledge_publication_digest text
 check(knowledge_publication_digest is null or knowledge_publication_digest ~ '^[0-9a-f]{64}$');

create function private.knowledge_publication_hash(
 p_id uuid,p_worker uuid,p_fence bigint,p_revision text,p_vectors jsonb,p_evidence jsonb
) returns text language sql immutable set search_path='' as $$
 select encode(sha256(convert_to(jsonb_build_array(p_id,p_worker,p_fence,p_revision,p_vectors,p_evidence)::text,'UTF8')),'hex')
$$;
revoke all on function private.knowledge_publication_hash(uuid,uuid,bigint,text,jsonb,jsonb)
 from public,anon,authenticated,service_role;

create function public.publish_knowledge_batch(
 p_id uuid,p_worker uuid,p_fence bigint,p_revision text,p_vectors jsonb,p_evidence jsonb default null
) returns text language plpgsql security definer set search_path='' as $$
declare code text;
begin
 if auth.role() is distinct from 'service_role' then raise exception 'Forbidden' using errcode='42501'; end if;
 if p_evidence is null then
   code:=private.finish_knowledge_ingest_impl(p_id,p_worker,p_fence,p_revision,p_vectors);
 else
   code:=private.finish_attested_knowledge_ingest_impl(p_id,p_worker,p_fence,p_revision,p_vectors,p_evidence);
 end if;
 if code is distinct from 'SUCCEEDED' then raise exception 'Publication unavailable' using errcode='40001'; end if;
 update private.durable_jobs set knowledge_publication_digest=private.knowledge_publication_hash(
   p_id,p_worker,p_fence,p_revision,p_vectors,p_evidence)
 where id=p_id and fence=p_fence and state='succeeded' and result->>'revision'=p_revision
   and knowledge_publication_digest is null;
 if not found then raise exception 'Publication changed' using errcode='40001'; end if;
 return code;
end $$;

create function public.confirm_knowledge_batch(
 p_id uuid,p_worker uuid,p_fence bigint,p_revision text,p_vectors jsonb,p_document uuid,p_workspace uuid,
 p_actor uuid,p_evidence jsonb default null
) returns boolean language plpgsql security definer set search_path='' as $$
begin
 if auth.role() is distinct from 'service_role' or octet_length(p_vectors::text)>750000
    or octet_length(coalesce(p_evidence::text,''))>131072 then
   raise exception 'Forbidden' using errcode='42501';
 end if;
 return exists(select 1 from private.durable_jobs j where j.id=p_id and j.state='succeeded'
   and j.workspace_id=p_workspace and j.actor_id=p_actor and j.resource_id=p_document and j.fence=p_fence
   and j.result->>'document_id'=p_document::text and j.result->>'revision'=p_revision
   and j.knowledge_publication_digest=private.knowledge_publication_hash(
     p_id,p_worker,p_fence,p_revision,p_vectors,p_evidence));
end $$;
revoke all on function public.publish_knowledge_batch(uuid,uuid,bigint,text,jsonb,jsonb),
 public.confirm_knowledge_batch(uuid,uuid,bigint,text,jsonb,uuid,uuid,uuid,jsonb) from public,anon,authenticated,service_role;
grant execute on function public.publish_knowledge_batch(uuid,uuid,bigint,text,jsonb,jsonb),
 public.confirm_knowledge_batch(uuid,uuid,bigint,text,jsonb,uuid,uuid,uuid,jsonb) to service_role;
