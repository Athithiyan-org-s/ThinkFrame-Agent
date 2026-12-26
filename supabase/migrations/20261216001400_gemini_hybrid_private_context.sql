-- Hybrid private lexical + local pgvector search for reviewed Gemini context copy.
begin;
create function public.private_context_search_hybrid(
  p_workspace uuid,
  p_collection text,
  p_query text,
  p_embedding real[],
  p_version text,
  p_limit integer
) returns table(
  document_id uuid,
  revision text,
  ordinal smallint,
  start_character integer,
  content text,
  distance double precision
)
language plpgsql stable security invoker set search_path='' as $$
declare
  actor uuid := auth.uid();
  terms_query tsquery;
  needle extensions.vector(256);
begin
  if actor is null or p_workspace is null or p_limit is null or p_limit not between 1 and 20
      or (p_collection is not null and length(btrim(p_collection)) not between 1 and 80)
      or p_query is null or length(btrim(p_query)) not between 1 and 256
      or array_ndims(p_embedding) is distinct from 1 or cardinality(p_embedding) <> 256
      or p_version is null or length(btrim(p_version)) not between 1 and 80 then
    raise exception 'Invalid hybrid context scope' using errcode = '22023';
  end if;
  terms_query := plainto_tsquery('simple'::regconfig, p_query);
  needle := p_embedding::extensions.vector(256);
  if extensions.vector_norm(needle) = 0 then
    raise exception 'Empty embedding' using errcode = '22023';
  end if;
  return query
    with lexical_eligible as (
      select d.id, d.revision, c.ordinal, c.start_character, c.content,
        ts_rank(c.terms, terms_query)::double precision as text_rank
      from private.knowledge_documents d
      join private.knowledge_chunks c on c.document_id = d.id
      where d.workspace_id = p_workspace and d.author_id = actor and d.visibility = 'private'
        and d.expires_at > now()
        and c.terms @@ terms_query
        and (p_collection is null or exists(
          select from private.knowledge_filing f where f.workspace_id = p_workspace
            and f.actor_id = actor and f.document_id = d.id and f.collection = p_collection
        ))
      order by text_rank desc, d.id, c.ordinal
      limit p_limit
    ), lexical as (
      select h.*, row_number() over () as lexical_rank from lexical_eligible h
    ), semantic_eligible as (
      select d.id, d.revision, c.ordinal, c.start_character, c.content,
        (c.embedding operator(extensions.<=>) needle)::double precision as dist
      from private.knowledge_documents d
      join private.knowledge_chunks c on c.document_id = d.id
      where d.workspace_id = p_workspace and d.author_id = actor and d.visibility = 'private'
        and d.expires_at > now()
        and c.embedding_version = p_version and c.embedding is not null
        and (c.embedding operator(extensions.<=>) needle) < 1
        and (p_collection is null or exists(
          select from private.knowledge_filing f where f.workspace_id = p_workspace
            and f.actor_id = actor and f.document_id = d.id and f.collection = p_collection
        ))
      order by dist asc, d.id, c.ordinal
      limit p_limit
    ), semantic as (
      select h.*, row_number() over () as semantic_rank from semantic_eligible h
    ), fused as (
      select
        coalesce(l.id, s.id) as document_id,
        coalesce(l.revision, s.revision) as revision,
        coalesce(l.ordinal, s.ordinal) as ordinal,
        coalesce(l.start_character, s.start_character) as start_character,
        coalesce(l.content, s.content) as content,
        case when s.dist is not null then greatest(0::double precision, s.dist) end as distance,
        (coalesce(1.0 / (60 + l.lexical_rank), 0) + coalesce(1.0 / (60 + s.semantic_rank), 0))::double precision as rrf
      from lexical l
      full join semantic s
        on (l.id, l.revision, l.ordinal) = (s.id, s.revision, s.ordinal)
    ), per_document as (
      select f.*,
        row_number() over (partition by f.document_id order by f.rrf desc, f.ordinal) as position_in_doc
      from fused f
    )
    select r.document_id, r.revision, r.ordinal, r.start_character, r.content, r.distance
    from per_document r
    order by r.position_in_doc, r.rrf desc, r.document_id, r.ordinal
    limit p_limit;
end $$;
revoke all on function public.private_context_search_hybrid(uuid, text, text, real[], text, integer)
  from public, anon, authenticated, service_role;
grant execute on function public.private_context_search_hybrid(uuid, text, text, real[], text, integer)
  to authenticated;
commit;
