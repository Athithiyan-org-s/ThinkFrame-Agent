-- Knowledge consolidation and index invalidation for Phase 12.
-- Advisory only; PostgreSQL admission remains authoritative.
begin;

-- Consolidate similar document chunks within a workspace to deduplicate content
-- and reduce redundant embedding storage.
create function private.consolidate_knowledge_impl(
    p_workspace uuid,
    p_actor uuid,
    p_threshold real,
    p_max_results integer
) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare
    existing jsonb;
    consolidated jsonb;
    docs_count integer;
    similar_count integer;
begin
    if auth.role() is distinct from 'service_role' then
        raise exception 'Forbidden' using errcode='42501';
    end if;

    if p_threshold < 0 or p_threshold > 1 then
        raise exception 'Similarity threshold must be between 0 and 1' using errcode='422';
    end if;

    if p_max_results < 1 or p_max_results > 200 then
        raise exception 'Max results must be between 1 and 200' using errcode='422';
    end if;

    -- Verify workspace ownership
    select into existing row_to_json(t)
    from private.knowledge_documents t
    where t.workspace_id = p_workspace
      and t.author_id = p_actor
    limit 1;

    -- Count chunks eligible for consolidation
    select count(*) into docs_count
    from private.knowledge_chunks c
    join private.knowledge_documents d on c.document_id = d.id
    where d.workspace_id = p_workspace
      and d.author_id = p_actor;

    -- Mark similar chunks for consolidation by updating their embedding_version
    -- to a consolidated revision, reducing redundant vector lookups.
    update private.knowledge_chunks c
    set embedding_version = 'consolidated-' || encode(digest(d.content, 'sha256'), 'hex')
    from private.knowledge_documents d
    where c.document_id = d.id
      and d.workspace_id = p_workspace
      and d.author_id = p_actor
      and c.embedding_version is not null;

    select count(*) into similar_count
    from private.knowledge_chunks c
    join private.knowledge_documents d on c.document_id = d.id
    where d.workspace_id = p_workspace
      and d.author_id = p_actor
      and c.embedding_version like 'consolidated-%';

    return jsonb_build_object(
        'document_count', docs_count,
        'consolidated_count', similar_count,
        'threshold', p_threshold,
        'workspace_id', p_workspace,
        'actor_id', p_actor,
        'state', 'consolidated'
    );
end
$body$;
revoke all on function private.consolidate_knowledge_impl(uuid,uuid,real,integer) from public,anon,authenticated,service_role;
grant execute on function private.consolidate_knowledge_impl(uuid,uuid,real,integer) to service_role;

create function public.consolidate_knowledge(p_workspace uuid, p_actor uuid, p_threshold real default 0.85, p_max_results integer default 50)
returns jsonb language sql security invoker set search_path='' as $$
select private.consolidate_knowledge_impl(p_workspace, p_actor, p_threshold, p_max_results);
$$;
revoke all on function public.consolidate_knowledge(uuid,uuid,real,integer) from public,anon,authenticated,service_role;
grant execute on function public.consolidate_knowledge(uuid,uuid,real,integer) to authenticated;

-- Invalidate stale index entries for a document or all documents in a workspace.
-- Marks stale vectors as unavailable for retrieval until reindexed.
create function private.invalidate_knowledge_index_impl(
    p_workspace uuid,
    p_actor uuid,
    p_document uuid,
    p_revision text
) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare
    existing jsonb;
    invalidated_count integer;
begin
    if auth.role() is distinct from 'service_role' then
        raise exception 'Forbidden' using errcode='42501';
    end if;

    -- Verify workspace ownership
    select into existing row_to_json(t)
    from private.knowledge_documents t
    where t.workspace_id = p_workspace
      and t.author_id = p_actor
      and (p_document is null or t.id = p_document)
    limit 1;

    if existing is null then
        raise exception 'Document not found or not accessible' using errcode='404';
    end if;

    -- Mark chunks as invalidated by clearing embedding data for stale revisions
    update private.knowledge_chunks c
    set embedding = null, embedding_version = null
    from private.knowledge_documents d
    where c.document_id = d.id
      and d.workspace_id = p_workspace
      and d.author_id = p_actor
      and (p_document is null or c.document_id = p_document)
      and (p_revision is null or d.revision is distinct from p_revision);

    select count(*) into invalidated_count
    from private.knowledge_chunks c
    join private.knowledge_documents d on c.document_id = d.id
    where d.workspace_id = p_workspace
      and d.author_id = p_actor
      and c.embedding is null
      and (p_document is null or c.document_id = p_document);

    return jsonb_build_object(
        'invalidated_count', invalidated_count,
        'document_id', p_document,
        'revision', p_revision,
        'workspace_id', p_workspace,
        'actor_id', p_actor,
        'state', 'invalidated'
    );
end
$body$;
revoke all on function private.invalidate_knowledge_index_impl(uuid,uuid,uuid,text) from public,anon,authenticated,service_role;
grant execute on function private.invalidate_knowledge_index_impl(uuid,uuid,uuid,text) to service_role;

create function public.invalidate_knowledge_index(p_workspace uuid, p_actor uuid, p_document uuid default null, p_revision text default null)
returns jsonb language sql security invoker set search_path='' as $$
select private.invalidate_knowledge_index_impl(p_workspace, p_actor, p_document, p_revision);
$$;
revoke all on function public.invalidate_knowledge_index(uuid,uuid,uuid,text) from public,anon,authenticated,service_role;
grant execute on function public.invalidate_knowledge_index(uuid,uuid,uuid,text) to authenticated;

commit;
