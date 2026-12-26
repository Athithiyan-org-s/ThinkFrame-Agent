-- Combine the existing authorized rankings in one PostgreSQL snapshot.
create function public.search_hybrid_knowledge(
  p_workspace uuid,p_query text,p_embedding real[],p_version text,p_limit integer,
  p_collection text default null
) returns table(document_id uuid,revision text,ordinal smallint,start_character integer,
  content text,distance double precision)
language sql stable security invoker set search_path='' as $body$
  with lexical as (
    select hit.* from public.search_knowledge_documents(p_workspace,p_query,p_limit) with ordinality hit
      where p_collection is null
    union all
    select hit.* from public.search_filed_documents(p_workspace,p_collection,p_query,p_limit) with ordinality hit
      where p_collection is not null
  ), semantic as (
    select hit.* from public.match_knowledge_chunks(p_workspace,p_embedding,p_version,p_limit) with ordinality hit
      where p_collection is null
    union all
    select hit.* from public.match_filed_chunks(p_workspace,p_collection,p_embedding,p_version,p_limit) with ordinality hit
      where p_collection is not null
  )
  select coalesce(l.document_id,s.document_id),coalesce(l.revision,s.revision),
    coalesce(l.ordinal,s.ordinal),coalesce(l.start_character,s.start_character),
    coalesce(l.content,s.content),s.distance
  from lexical l full join semantic s
    on (l.document_id,l.revision,l.ordinal)=(s.document_id,s.revision,s.ordinal)
  order by coalesce(1.0/(60+l.ordinality),0)+coalesce(1.0/(60+s.ordinality),0) desc,
    coalesce(l.document_id,s.document_id),coalesce(l.ordinal,s.ordinal)
  limit p_limit
$body$;
revoke all on function public.search_hybrid_knowledge(uuid,text,real[],text,integer,text)
  from public,anon,authenticated,service_role;
grant execute on function public.search_hybrid_knowledge(uuid,text,real[],text,integer,text)
  to authenticated;
