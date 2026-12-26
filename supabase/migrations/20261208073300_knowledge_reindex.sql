begin;

-- Re-embed the same immutable document revision using the existing fenced
-- ingestion worker. Old content/vector state survives until atomic commit.
create function private.queue_knowledge_reindex_impl(p_id uuid,p_workspace uuid,p_document uuid)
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
    if (j.workspace_id,j.actor_id,j.kind,j.resource_id) is distinct from (p_workspace,actor,'knowledge_ingest',p_document) then
      raise exception 'Job conflict' using errcode='23505';
    end if;
    return jsonb_build_object('id',j.id,'document_id',d.id,'state',j.state);
  end if;
  perform pg_advisory_xact_lock(hashtextextended(p_workspace::text||actor::text,4));
  if exists(select 1 from private.durable_jobs where kind='knowledge_ingest' and resource_id=d.id
    and workspace_id=p_workspace and state in ('queued','running')) then
    raise exception 'Document already queued' using errcode='23505';
  end if;
  if (select count(*) from private.knowledge_chunks where document_id=d.id) not between 1 and 64
    or (select count(*) from private.durable_jobs where workspace_id=p_workspace and actor_id=actor
      and kind='knowledge_ingest' and created_at>clock_timestamp()-interval '1 hour')>=100 then
    raise exception 'Reindex limit reached' using errcode='22023';
  end if;
  perform private.enqueue_durable_job_impl(p_id,p_workspace,actor,'knowledge_ingest',d.id,
    clock_timestamp()+interval '5 minutes',3);
  return jsonb_build_object('id',p_id,'document_id',d.id,'state','queued');
end $$;
revoke all on function private.queue_knowledge_reindex_impl(uuid,uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function private.queue_knowledge_reindex_impl(uuid,uuid,uuid) to authenticated;
create function public.queue_knowledge_reindex(p_id uuid,p_workspace uuid,p_document uuid)
returns jsonb language sql security invoker set search_path='' as $$
  select private.queue_knowledge_reindex_impl(p_id,p_workspace,p_document)
$$;
revoke all on function public.queue_knowledge_reindex(uuid,uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function public.queue_knowledge_reindex(uuid,uuid,uuid) to authenticated;
commit;
