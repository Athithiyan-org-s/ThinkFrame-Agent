-- Persistent memory system for Phase 12.
-- Advisory only; PostgreSQL admission remains authoritative.
begin;

-- Persistent memory records with classification, relevance scoring, and provenance.
create table if not exists private.persistent_memories (
    id uuid primary key default gen_random_uuid(),
    workspace_id uuid not null,
    actor_id uuid not null,
    content text not null check (length(content) >= 1 and length(content) <= 1024),
    memory_type text not null check (memory_type in ('short_term','long_term','semantic','episodic','procedural')),
    confidence double precision not null check (confidence >= 0 and confidence <= 1),
    keywords text[] not null default '{}',
    entities text[] not null default '{}',
    topics text[] not null default '{}',
    source_objective_id uuid,
    source_conversation_turn text,
    retention_days integer not null check (retention_days >= 1 and retention_days <= 90),
    relevance_score double precision not null check (relevance_score >= 0 and relevance_score <= 1),
    relevance_factors jsonb not null default '{}'::jsonb,
    created_at timestamptz not null default statement_timestamp(),
    expires_at timestamptz not null,
    access_count integer not null default 0,
    last_accessed timestamptz,
    consolidated boolean not null default false,
    deduplicated_into uuid,
    provenance jsonb not null default '{}'::jsonb
);

alter table private.persistent_memories
    add constraint persistent_memories_workspace_fkey foreign key (workspace_id) references private.workspaces(id);

create index if not exists persistent_memories_workspace_idx on private.persistent_memories(workspace_id, actor_id, created_at desc);
create index if not exists persistent_memories_type_idx on private.persistent_memories(memory_type, relevance_score desc);
create index if not exists persistent_memories_expires_idx on private.persistent_memories(expires_at);
create index if not exists persistent_memories_keywords_idx on private.persistent_memories using gin(keywords);
create index if not exists persistent_memories_entities_idx on private.persistent_memories using gin(entities);
create index if not exists persistent_memories_topics_idx on private.persistent_memories using gin(topics);

alter table private.persistent_memories enable row level security;
create policy persistent_memories_owner_policy on private.persistent_memories
    for all to authenticated using (actor_id = auth.uid());

-- Memory extraction function.
create function private.extract_memory_impl(
    p_workspace uuid,
    p_actor uuid,
    p_content text,
    p_source_objective_id uuid,
    p_source_conversation_turn text,
    p_retention_days integer,
    p_memory_type text,
    p_confidence double precision,
    p_keywords text[],
    p_entities text[],
    p_topics text[],
    p_relevance_score double precision,
    p_relevance_factors jsonb
) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare
    memory_id uuid;
begin
    if auth.role() is distinct from 'service_role' then
        raise exception 'Forbidden' using errcode='42501';
    end if;

    if p_confidence < 0 or p_confidence > 1 then
        raise exception 'Confidence must be between 0 and 1' using errcode='422';
    end if;

    if p_relevance_score < 0 or p_relevance_score > 1 then
        raise exception 'Relevance score must be between 0 and 1' using errcode='422';
    end if;

    memory_id := gen_random_uuid();

    insert into private.persistent_memories (
        id, workspace_id, actor_id, content, memory_type, confidence,
        keywords, entities, topics, source_objective_id, source_conversation_turn,
        retention_days, relevance_score, relevance_factors, created_at, expires_at,
        provenance
    ) values (
        memory_id, p_workspace, p_actor, p_content, p_memory_type, p_confidence,
        p_keywords, p_entities, p_topics, p_source_objective_id, p_source_conversation_turn,
        p_retention_days, p_relevance_score, p_relevance_factors,
        statement_timestamp(), statement_timestamp() + (p_retention_days || ' days')::interval,
        jsonb_build_object(
            'source', 'memory_extraction',
            'extracted_at', statement_timestamp(),
            'objective_id', p_source_objective_id,
            'conversation_turn', p_source_conversation_turn
        )
    );

    return jsonb_build_object(
        'memory_id', memory_id,
        'workspace_id', p_workspace,
        'actor_id', p_actor,
        'content', p_content,
        'memory_type', p_memory_type,
        'confidence', p_confidence,
        'relevance_score', p_relevance_score,
        'keywords', p_keywords,
        'entities', p_entities,
        'topics', p_topics,
        'retention_days', p_retention_days,
        'expires_at', statement_timestamp() + (p_retention_days || ' days')::interval,
        'provenance', jsonb_build_object(
            'source', 'memory_extraction',
            'extracted_at', statement_timestamp(),
            'objective_id', p_source_objective_id,
            'conversation_turn', p_source_conversation_turn
        ),
        'stored', true
    );
end
$body$;
revoke all on function private.extract_memory_impl(uuid,uuid,text,uuid,text,integer,text,double precision,text[],text[],text[],double precision,jsonb) from public,anon,authenticated,service_role;
grant execute on function private.extract_memory_impl(uuid,uuid,text,uuid,text,integer,text,double precision,text[],text[],text[],double precision,jsonb) to service_role;

create function public.extract_memory(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_content text,
    p_source_objective_id uuid,
    p_source_conversation_turn text,
    p_retention_days integer,
    p_memory_type text,
    p_confidence double precision,
    p_keywords text[],
    p_entities text[],
    p_topics text[],
    p_relevance_score double precision,
    p_relevance_factors jsonb
) returns jsonb
language sql security invoker set search_path='' as $$
select private.extract_memory_impl(
    p_id, p_workspace, p_actor, p_content, p_source_objective_id, p_source_conversation_turn,
    p_retention_days, p_memory_type, p_confidence, p_keywords, p_entities, p_topics,
    p_relevance_score, p_relevance_factors
);
$$;
revoke all on function public.extract_memory(uuid,uuid,uuid,text,uuid,text,integer,text,double precision,text[],text[],text[],double precision,jsonb) from public,anon,authenticated,service_role;
grant execute on function public.extract_memory(uuid,uuid,uuid,text,uuid,text,integer,text,double precision,text[],text[],text[],double precision,jsonb) to authenticated;

-- Memory consolidation function.
create function private.consolidate_memories_impl(
    p_workspace uuid,
    p_actor uuid,
    p_similarity_threshold double precision,
    p_max_results integer
) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare
    consolidated_count integer := 0;
    merged_count integer := 0;
    removed_count integer := 0;
    surviving_ids text[] := '{}';
    mem_record jsonb;
begin
    if auth.role() is distinct from 'service_role' then
        raise exception 'Forbidden' using errcode='42501';
    end if;

    if p_similarity_threshold < 0 or p_similarity_threshold > 1 then
        raise exception 'Similarity threshold must be between 0 and 1' using errcode='422';
    end if;

    if p_max_results < 1 or p_max_results > 200 then
        raise exception 'Max results must be between 1 and 200' using errcode='422';
    end if;

    -- Find non-consolidated memories
    for mem_record in
        select row_to_json(t) as mem
        from private.persistent_memories t
        where t.workspace_id = p_workspace
          and t.actor_id = p_actor
          and t.consolidated = false
          and t.expires_at > statement_timestamp()
        order by t.created_at desc
        limit p_max_results
    loop
        -- Check if already consolidated in this run
        if (mem->>'id')::uuid = any(surviving_ids) then
            continue;
        end if;

        -- Find similar memories
        similar_ids text[] := array[(mem->>'id')::uuid];
        for other in
            select row_to_json(t) as omem
            from private.persistent_memories t
            where t.workspace_id = p_workspace
              and t.actor_id = p_actor
              and t.id <> (mem->>'id')::uuid
              and t.consolidated = false
              and t.expires_at > statement_timestamp()
        loop
            -- Simple similarity check based on keyword overlap
            declare
                words1 text[];
                words2 text[];
                overlap integer;
                union_count integer;
                similarity double precision;
            begin
                words1 := string_to_array(lower(coalesce(mem->>'content','')), ' ');
                words2 := string_to_array(lower(coalesce(other->>'content','')), ' ');
                overlap := (
                    select count(*)
                    from unnest(words1) w1
                    where w1 = any(words2)
                );
                union_count := array_length(array_remove(array_cat(words1, words2), null), 1);
                similarity := case when union_count > 0 then overlap::double precision / union_count else 0 end;

                if similarity >= p_similarity_threshold then
                    similar_ids := similar_ids || (other->>'id')::uuid;
                    merged_count := merged_count + 1;
                end if;
            end;
        end loop;

        -- Mark similar memories as consolidated, keep the first as primary
        update private.persistent_memories
        set consolidated = true,
            provenance = provenance || jsonb_build_object(
                'consolidated_at', statement_timestamp(),
                'merged_from', similar_ids
            )
        where id = any(similar_ids);

        consolidated_count := consolidated_count + 1;
        removed_count := removed_count + array_length(similar_ids, 1) - 1;
        surviving_ids := surviving_ids || (mem->>'id')::uuid;
    end loop;

    return jsonb_build_object(
        'consolidated_count', consolidated_count,
        'merged_count', merged_count,
        'removed_count', removed_count,
        'surviving_memories', surviving_ids,
        'workspace_id', p_workspace,
        'actor_id', p_actor,
        'similarity_threshold', p_similarity_threshold,
        'state', 'consolidated'
    );
end
$body$;
revoke all on function private.consolidate_memories_impl(uuid,uuid,double precision,integer) from public,anon,authenticated,service_role;
grant execute on function private.consolidate_memories_impl(uuid,uuid,double precision,integer) to service_role;

create function public.consolidate_memories(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_similarity_threshold double precision,
    p_max_results integer
) returns jsonb
language sql security invoker set search_path='' as $$
select private.consolidate_memories_impl(
    p_id, p_workspace, p_actor, p_similarity_threshold, p_max_results
);
$$;
revoke all on function public.consolidate_memories(uuid,uuid,uuid,double precision,integer) from public,anon,authenticated,service_role;
grant execute on function public.consolidate_memories(uuid,uuid,uuid,double precision,integer) to authenticated;

-- Memory deduplication function.
create function private.deduplicate_memories_impl(
    p_workspace uuid,
    p_actor uuid,
    p_exact_match boolean
) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare
    deduplicated_count integer := 0;
    kept_count integer := 0;
    removed_ids text[] := '{}';
    kept_ids text[] := '{}';
    content_hash text;
    existing_id uuid;
begin
    if auth.role() is distinct from 'service_role' then
        raise exception 'Forbidden' using errcode='42501';
    end if;

    -- Group memories by content hash for exact deduplication
    if p_exact_match then
        for mem_record in
            select id, content, workspace_id, actor_id
            from private.persistent_memories
            where workspace_id = p_workspace
              and actor_id = p_actor
              and expires_at > statement_timestamp()
            order by created_at
        loop
            content_hash := encode(digest(mem_record.content, 'sha256'), 'hex');

            -- Check if we've seen this content before
            select id into existing_id
            from private.persistent_memories
            where workspace_id = p_workspace
              and actor_id = p_actor
              and id <> mem_record.id
              and encode(digest(content, 'sha256'), 'hex') = content_hash
              and expires_at > statement_timestamp()
            order by created_at
            limit 1;

            if existing_id is not null then
                -- Mark as consolidated/deduplicated
                update private.persistent_memories
                set consolidated = true,
                    deduplicated_into = existing_id,
                    provenance = provenance || jsonb_build_object(
                        'deduplicated_at', statement_timestamp(),
                        'deduplicated_into', existing_id
                    )
                where id = mem_record.id;

                removed_count := removed_count + 1;
                removed_ids := removed_ids || mem_record.id;
            else
                kept_count := kept_count + 1;
                kept_ids := kept_ids || mem_record.id;
            end if;
        end loop;
    else
        -- Near-duplicate detection (simplified: same content hash for now)
        for mem_record in
            select id, content, workspace_id, actor_id
            from private.persistent_memories
            where workspace_id = p_workspace
              and actor_id = p_actor
              and expires_at > statement_timestamp()
            order by created_at
        loop
            content_hash := encode(digest(content, 'sha256'), 'hex');

            select id into existing_id
            from private.persistent_memories
            where workspace_id = p_workspace
              and actor_id = p_actor
              and id <> mem_record.id
              and encode(digest(content, 'sha256'), 'hex') = content_hash
              and expires_at > statement_timestamp()
            order by created_at
            limit 1;

            if existing_id is not null then
                update private.persistent_memories
                set consolidated = true,
                    deduplicated_into = existing_id,
                    provenance = provenance || jsonb_build_object(
                        'deduplicated_at', statement_timestamp(),
                        'deduplicated_into', existing_id
                    )
                where id = mem_record.id;

                removed_count := removed_count + 1;
                removed_ids := removed_ids || mem_record.id;
            else
                kept_count := kept_count + 1;
                kept_ids := kept_ids || mem_record.id;
            end if;
        end loop;
    end if;

    return jsonb_build_object(
        'deduplicated_count', removed_count,
        'kept_count', kept_count,
        'removed_memory_ids', removed_ids,
        'kept_memory_ids', kept_ids,
        'exact_match', p_exact_match,
        'workspace_id', p_workspace,
        'actor_id', p_actor,
        'state', 'deduplicated'
    );
end
$body$;
revoke all on function private.deduplicate_memories_impl(uuid,uuid,boolean) from public,anon,authenticated,service_role;
grant execute on function private.deduplicate_memories_impl(uuid,uuid,boolean) to service_role;

create function public.deduplicate_memories(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_exact_match boolean
) returns jsonb
language sql security invoker set search_path='' as $$
select private.deduplicate_memories_impl(p_id, p_workspace, p_actor, p_exact_match)
$$;
revoke all on function public.deduplicate_memories(uuid,uuid,uuid,boolean) from public,anon,authenticated,service_role;
grant execute on function public.deduplicate_memories(uuid,uuid,uuid,boolean) to authenticated;

-- Memory provenance lookup.
create function private.get_memory_provenance_impl(
    p_workspace uuid,
    p_actor uuid,
    p_memory_id uuid
) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare
    mem_record jsonb;
begin
    if auth.role() is distinct from 'service_role' then
        raise exception 'Forbidden' using errcode='42501';
    end if;

    select into mem_record row_to_json(t)
    from private.persistent_memories t
    where t.id = p_memory_id
      and t.workspace_id = p_workspace
      and t.actor_id = p_actor
    limit 1;

    if mem_record is null then
        raise exception 'Memory not found or not accessible' using errcode='404';
    end if;

    return mem_record;
end
$body$;
revoke all on function private.get_memory_provenance_impl(uuid,uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function private.get_memory_provenance_impl(uuid,uuid,uuid) to service_role;

create function public.get_memory_provenance(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_memory_id uuid
) returns jsonb
language sql security invoker set search_path='' as $$
select private.get_memory_provenance_impl(p_id, p_workspace, p_actor, p_memory_id)
$$;
revoke all on function public.get_memory_provenance(uuid,uuid,uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function public.get_memory_provenance(uuid,uuid,uuid,uuid) to authenticated;

-- Memory expiration function.
create function private.expire_memories_impl(
    p_workspace uuid,
    p_actor uuid
) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare
    expired_count integer := 0;
    expired_ids text[] := '{}';
begin
    if auth.role() is distinct from 'service_role' then
        raise exception 'Forbidden' using errcode='42501';
    end if;

    update private.persistent_memories
    set consolidated = true,
        provenance = provenance || jsonb_build_object(
            'expired_at', statement_timestamp(),
            'expired_reason', 'retention_period_expired'
        )
    where workspace_id = p_workspace
      and actor_id = p_actor
      and expires_at <= statement_timestamp()
      and consolidated = false
    returning id into expired_ids;

    get diagnostics expired_count = row_count;

    return jsonb_build_object(
        'expired_count', expired_count,
        'expired_memory_ids', expired_ids,
        'workspace_id', p_workspace,
        'actor_id', p_actor,
        'checked_at', statement_timestamp(),
        'state', 'expired'
    );
end
$body$;
revoke all on function private.expire_memories_impl(uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function private.expire_memories_impl(uuid,uuid) to service_role;

create function public.expire_memories(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid
) returns jsonb
language sql security invoker set search_path='' as $$
select private.expire_memories_impl(p_id, p_workspace, p_actor)
$$;
revoke all on function public.expire_memories(uuid,uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function public.expire_memories(uuid,uuid,uuid) to authenticated;

commit;
