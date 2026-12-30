-- Apply caller visibility, authorship and personal filing before ranking.
-- One strong hit per document precedes secondary excerpts from the same work.
begin;
create function public.private_context_search(p_workspace uuid,p_collection text,p_query text,
  p_embedding real[],p_version text,p_limit integer)
returns table(document_id uuid,revision text,ordinal smallint,start_character integer,
              content text,distance double precision)
language plpgsql stable security invoker set search_path='' as $$
declare
  actor uuid:=auth.uid();
  terms_query tsquery;
  needle extensions.vector(256);
begin
  if actor is null or p_workspace is null or p_limit is null or p_limit not between 1 and 20
      or (p_collection is not null and length(btrim(p_collection)) not between 1 and 80) then
    raise exception 'Invalid context scope' using errcode='22023';
  end if;
  if p_query is not null then
    if length(btrim(p_query)) not between 1 and 256 or p_embedding is not null or p_version is not null then
      raise exception 'Invalid text selection' using errcode='22023';
    end if;
    terms_query:=plainto_tsquery('simple'::regconfig,p_query);
  else
    if array_ndims(p_embedding) is distinct from 1 or cardinality(p_embedding)<>256
       or p_version is null or length(btrim(p_version)) not between 1 and 80 then
      raise exception 'Invalid embedding selection' using errcode='22023';
    end if;
    needle:=p_embedding::extensions.vector(256);
    if extensions.vector_norm(needle)=0 then
      raise exception 'Empty embedding' using errcode='22023';
    end if;
  end if;
  return query
    with eligible as (
      select d.id,d.revision,c.ordinal,c.start_character,c.content,
        case when terms_query is not null then -ts_rank(c.terms,terms_query)::double precision
             else c.embedding operator(extensions.<=>) needle end as score
      from private.knowledge_documents d join private.knowledge_chunks c on c.document_id=d.id
      where d.workspace_id=p_workspace and d.author_id=actor and d.visibility='private'
        and d.expires_at>now()
        and (p_collection is null or exists(
          select from private.knowledge_filing f where f.workspace_id=p_workspace
            and f.actor_id=actor and f.document_id=d.id and f.collection=p_collection))
        and ((terms_query is not null and c.terms @@ terms_query)
          or (needle is not null and c.embedding_version=p_version and c.embedding is not null))
    ), ranked as (
      select h.*,row_number() over(partition by h.id order by h.score,h.ordinal) as position_in_doc
      from eligible h where h.score<1
    )
    select r.id,r.revision,r.ordinal,r.start_character,r.content,
      case when terms_query is null then greatest(0::double precision,r.score) end
    from ranked r order by r.position_in_doc,r.score,r.id,r.ordinal limit p_limit;
end $$;
revoke all on function public.private_context_search(uuid,text,text,real[],text,integer)
  from public,anon,authenticated,service_role;
grant execute on function public.private_context_search(uuid,text,text,real[],text,integer) to authenticated;
commit;
