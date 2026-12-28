begin;

-- Keep the lifetime resource key for every other kind. Retain completed
-- embeddings and their job receipts while serializing new work per document.
create unique index durable_jobs_exclusive_resource
  on private.durable_jobs(workspace_id,actor_id,kind,resource_id)
  where kind <> 'knowledge_ingest' or state in ('queued','running','reconciliation_required');
create index durable_jobs_document_history
  on private.durable_jobs(workspace_id,resource_id,created_at desc)
  where kind='knowledge_ingest';
alter table private.durable_jobs
  drop constraint durable_jobs_workspace_id_actor_id_kind_resource_id_key;

-- Preserve the signatures, ACLs, actor checks, advisory locks and limits.
create or replace function private.queue_knowledge_ingest_impl(p_id uuid,p_workspace uuid,p_title text,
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
    if exists (select from private.durable_job_events where job_id=p_id and reason='KNOWLEDGE_REINDEX')
      or (j.workspace_id,j.actor_id,j.kind) is distinct from (p_workspace,actor,'knowledge_ingest') then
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

create or replace function private.queue_knowledge_reindex_impl(p_id uuid,p_workspace uuid,p_document uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); j private.durable_jobs%rowtype; d private.knowledge_documents%rowtype;
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor) then
    raise exception 'Forbidden' using errcode='42501';
  end if;
  if p_id is null or p_document is null then raise exception 'Invalid reindex' using errcode='22023'; end if;
  perform pg_advisory_xact_lock(hashtextextended(p_id::text,0));
  select * into d from private.knowledge_documents
    where id=p_document and workspace_id=p_workspace and author_id=actor and expires_at>clock_timestamp()
    for update;
  if not found then raise exception 'Document unavailable' using errcode='42501'; end if;
  select * into j from private.durable_jobs where id=p_id;
  if found then
    if not exists (select from private.durable_job_events where job_id=p_id and reason='KNOWLEDGE_REINDEX')
      or (j.workspace_id,j.actor_id,j.kind,j.resource_id) is distinct from (p_workspace,actor,'knowledge_ingest',p_document) then
      raise exception 'Job conflict' using errcode='23505';
    end if;
    return jsonb_build_object('id',j.id,'document_id',d.id,'state',j.state);
  end if;
  perform pg_advisory_xact_lock(hashtextextended(p_workspace::text||actor::text,4));
  if exists(select 1 from private.durable_jobs where kind='knowledge_ingest' and resource_id=d.id
    and workspace_id=p_workspace and state in ('queued','running','reconciliation_required')) then
    raise exception 'Document already queued' using errcode='23505';
  end if;
  if (select count(*) from private.knowledge_chunks where document_id=d.id) not between 1 and 64
    or (select count(*) from private.durable_jobs where workspace_id=p_workspace and actor_id=actor
      and kind='knowledge_ingest' and created_at>clock_timestamp()-interval '1 hour')>=100 then
    raise exception 'Reindex limit reached' using errcode='22023';
  end if;
  perform private.enqueue_durable_job_impl(p_id,p_workspace,actor,'knowledge_ingest',d.id,
    clock_timestamp()+interval '5 minutes',3);
  -- This marker commits with the job. Both operations share the worker kind,
  -- but an initial upload must never acknowledge a rebuild or vice versa.
  select * into strict j from private.durable_jobs where id=p_id;
  perform private.record_job_event(j,'KNOWLEDGE_REINDEX');
  return jsonb_build_object('id',p_id,'document_id',d.id,'state','queued');
end $$;

commit;
