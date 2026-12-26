begin;

-- Preserve the existing caller-RLS document and memory functions. New execution
-- RPCs bind the document to the queue's current lease and authenticated owner.
create function private.queue_knowledge_ingest_impl(p_id uuid,p_workspace uuid,p_title text,
  p_visibility text,p_media_type text,p_chunks text[])
returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); j private.durable_jobs%rowtype; d private.knowledge_documents%rowtype;
  document uuid; revision_hash text;
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor) then
    raise exception 'Forbidden' using errcode='42501';
  end if;
  if p_id is null or p_chunks is null or array_ndims(p_chunks) is distinct from 1
    or cardinality(p_chunks) not between 1 and 64 or pg_column_size(p_chunks)>65536
    or octet_length(array_to_string(p_chunks,''))>32768 then
    raise exception 'Invalid bounded document' using errcode='22023';
  end if;
  revision_hash:=encode(extensions.digest(convert_to(array_to_string(p_chunks,''),'UTF8'),'sha256'),'hex');
  perform pg_advisory_xact_lock(hashtextextended(p_id::text,0));
  select * into j from private.durable_jobs where id=p_id;
  if found then
    if (j.workspace_id,j.actor_id,j.kind) is distinct from (p_workspace,actor,'knowledge_ingest') then
      raise exception 'Job conflict' using errcode='23505';
    end if;
    select * into d from private.knowledge_documents where id=j.resource_id and workspace_id=p_workspace and author_id=actor;
    if not found or (d.title,d.visibility,d.media_type,d.revision) is distinct from
      (p_title,p_visibility,p_media_type,revision_hash) then
      raise exception 'Document conflict' using errcode='23505';
    end if;
    return jsonb_build_object('id',j.id,'document_id',d.id,'state',j.state);
  end if;
  -- Serialize new per-author documents to bound outstanding work.
  perform pg_advisory_xact_lock(hashtextextended(p_workspace::text||actor::text,1));
  if (select count(*) from private.knowledge_documents where workspace_id=p_workspace and author_id=actor)>=100 then
    raise exception 'Document limit reached' using errcode='22023';
  end if;
  document:=public.register_knowledge_document(p_workspace,p_title,p_visibility,p_media_type,p_chunks);
  perform private.enqueue_durable_job_impl(p_id,p_workspace,actor,'knowledge_ingest',document,
    clock_timestamp()+interval '5 minutes',3);
  return jsonb_build_object('id',p_id,'document_id',document,'state','queued');
end $$;
revoke all on function private.queue_knowledge_ingest_impl(uuid,uuid,text,text,text,text[]) from public,anon,authenticated,service_role;
grant execute on function private.queue_knowledge_ingest_impl(uuid,uuid,text,text,text,text[]) to authenticated;
create function public.queue_knowledge_ingest(p_id uuid,p_workspace uuid,p_title text,p_visibility text,p_media_type text,p_chunks text[])
returns jsonb language sql security invoker set search_path='' as $$
  select private.queue_knowledge_ingest_impl(p_id,p_workspace,p_title,p_visibility,p_media_type,p_chunks)
$$;
revoke all on function public.queue_knowledge_ingest(uuid,uuid,text,text,text,text[]) from public,anon,authenticated,service_role;
grant execute on function public.queue_knowledge_ingest(uuid,uuid,text,text,text,text[]) to authenticated;

create function private.list_knowledge_ingests_impl(p_workspace uuid)
returns jsonb language sql stable security definer set search_path='' as $$
  select coalesce(jsonb_agg(row_data order by created_at desc),'[]'::jsonb)
  from (select j.created_at,jsonb_build_object('id',j.id,'document_id',j.resource_id,'state',j.state) row_data
    from private.durable_jobs j join private.knowledge_documents d on d.id=j.resource_id
    where j.workspace_id=p_workspace and j.actor_id=auth.uid() and j.kind='knowledge_ingest'
      and private.job_actor_allowed(j.workspace_id,j.actor_id)
      and d.workspace_id=j.workspace_id and d.author_id=j.actor_id and d.expires_at>now()
    order by j.created_at desc limit 100) bounded
$$;
revoke all on function private.list_knowledge_ingests_impl(uuid) from public,anon,authenticated,service_role;
grant execute on function private.list_knowledge_ingests_impl(uuid) to authenticated;
create function public.list_knowledge_ingests(p_workspace uuid)
returns jsonb language sql stable security invoker set search_path='' as $$ select private.list_knowledge_ingests_impl(p_workspace) $$;
revoke all on function public.list_knowledge_ingests(uuid) from public,anon,authenticated,service_role;
grant execute on function public.list_knowledge_ingests(uuid) to authenticated;

create function private.knowledge_job_allowed(p_id uuid,p_worker uuid,p_fence bigint)
returns private.durable_jobs language plpgsql security definer set search_path='' as $$
declare j private.durable_jobs%rowtype;
begin
  select * into j from private.durable_jobs where id=p_id for update;
  if not found or j.kind<>'knowledge_ingest' or j.state<>'running'
    or j.worker_id is distinct from p_worker or j.fence is distinct from p_fence
    or j.lease_until<=clock_timestamp() or j.deadline<=clock_timestamp()
    or j.cancel_requested_at is not null or not private.job_actor_allowed(j.workspace_id,j.actor_id) then
    raise exception 'Lease lost' using errcode='42501';
  end if;
  return j;
end $$;
revoke all on function private.knowledge_job_allowed(uuid,uuid,bigint) from public,anon,authenticated,service_role;

create function private.read_knowledge_ingest_impl(p_id uuid,p_worker uuid,p_fence bigint)
returns jsonb language plpgsql security definer set search_path='' as $$
declare j private.durable_jobs%rowtype; d private.knowledge_documents%rowtype; chunks jsonb;
begin
  j:=private.knowledge_job_allowed(p_id,p_worker,p_fence);
  select * into d from private.knowledge_documents where id=j.resource_id and workspace_id=j.workspace_id
    and author_id=j.actor_id and expires_at>clock_timestamp() for update;
  if not found then raise exception 'Document unavailable' using errcode='42501'; end if;
  select jsonb_agg(jsonb_build_object('ordinal',c.ordinal,'content',c.content) order by c.ordinal)
    into chunks from private.knowledge_chunks c where c.document_id=d.id;
  if chunks is null or jsonb_array_length(chunks)>64 or octet_length(chunks::text)>115000 then
    raise exception 'Invalid stored chunks' using errcode='22023';
  end if;
  return jsonb_build_object('document_id',d.id,'revision',d.revision,'chunks',chunks);
end $$;
revoke all on function private.read_knowledge_ingest_impl(uuid,uuid,bigint) from public,anon,authenticated,service_role;
grant execute on function private.read_knowledge_ingest_impl(uuid,uuid,bigint) to service_role;
create function public.read_knowledge_ingest(p_id uuid,p_worker uuid,p_fence bigint)
returns jsonb language sql security invoker set search_path='' as $$ select private.read_knowledge_ingest_impl(p_id,p_worker,p_fence) $$;
revoke all on function public.read_knowledge_ingest(uuid,uuid,bigint) from public,anon,authenticated,service_role;
grant execute on function public.read_knowledge_ingest(uuid,uuid,bigint) to service_role;

-- Atomic and idempotent full-document embedding commit. A stale worker may not
-- add or overwrite a vector, even if it still has the input bytes.
create function private.finish_knowledge_ingest_impl(p_id uuid,p_worker uuid,p_fence bigint,p_revision text,p_vectors jsonb)
returns text language plpgsql security definer set search_path='' as $$
declare j private.durable_jobs%rowtype; d private.knowledge_documents%rowtype;
  item jsonb; outcome text; v_index integer:=0; v_count integer; needle extensions.vector(256); vals real[];
begin
  j:=private.knowledge_job_allowed(p_id,p_worker,p_fence);
  select * into d from private.knowledge_documents where id=j.resource_id and workspace_id=j.workspace_id
    and author_id=j.actor_id and expires_at>clock_timestamp() for update;
  if not found or d.revision is distinct from p_revision then raise exception 'Document unavailable' using errcode='42501'; end if;
  select count(*) into v_count from private.knowledge_chunks where document_id=d.id;
  if p_vectors is null or jsonb_typeof(p_vectors)<>'array' or octet_length(p_vectors::text)>750000
    or v_count not between 1 and 64 or jsonb_array_length(p_vectors)<>v_count then
    raise exception 'Invalid vector batch' using errcode='22023';
  end if;
  for item in select value from jsonb_array_elements(p_vectors) loop
    if jsonb_typeof(item)<>'array' or jsonb_array_length(item)<>256
      or exists(select 1 from jsonb_array_elements(item) a(value) where jsonb_typeof(a.value)<>'number') then
      raise exception 'Invalid vector' using errcode='22023';
    end if;
    select array_agg(x.value::real order by x.n) into vals from jsonb_array_elements_text(item) with ordinality x(value,n);
    needle:=vals::extensions.vector(256);
    if extensions.vector_norm(needle)=0 then
      update private.knowledge_chunks set embedding=null,embedding_version=null where document_id=d.id and ordinal=v_index;
    else
      update private.knowledge_chunks set embedding=needle,embedding_version='offline-hashed-terms-v1'
        where document_id=d.id and ordinal=v_index;
    end if;
    if not found then raise exception 'Missing document ordinal' using errcode='22023'; end if;
    v_index:=v_index+1;
  end loop;
  -- Mark the same job complete in the same transaction as all vector writes.
  outcome:=private.finish_durable_job_impl(p_id,p_worker,p_fence,'succeeded',
    jsonb_build_object('document_id',d.id,'revision',d.revision,'chunk_count',v_count),null);
  if outcome<>'SUCCEEDED' then raise exception 'Lease lost at commit' using errcode='42501'; end if;
  return outcome;
end $$;
revoke all on function private.finish_knowledge_ingest_impl(uuid,uuid,bigint,text,jsonb) from public,anon,authenticated,service_role;
grant execute on function private.finish_knowledge_ingest_impl(uuid,uuid,bigint,text,jsonb) to service_role;
create function public.finish_knowledge_ingest(p_id uuid,p_worker uuid,p_fence bigint,p_revision text,p_vectors jsonb)
returns text language sql security invoker set search_path='' as $$ select private.finish_knowledge_ingest_impl(p_id,p_worker,p_fence,p_revision,p_vectors) $$;
revoke all on function public.finish_knowledge_ingest(uuid,uuid,bigint,text,jsonb) from public,anon,authenticated,service_role;
grant execute on function public.finish_knowledge_ingest(uuid,uuid,bigint,text,jsonb) to service_role;
commit;
