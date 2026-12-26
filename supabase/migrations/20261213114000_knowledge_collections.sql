begin;
-- A personal filing label is never an authorization grant.
create table private.knowledge_filing (
  actor_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
  workspace_id uuid not null references public.workspaces(id) on delete cascade,
  document_id uuid not null references private.knowledge_documents(id) on delete cascade,
  collection text not null check(length(btrim(collection)) between 1 and 80),
  primary key(actor_id,workspace_id,document_id)
);
alter table private.knowledge_filing enable row level security;
alter table private.knowledge_filing force row level security;
revoke all on private.knowledge_filing from public,anon,authenticated,service_role;
grant select,insert,update(collection),delete on private.knowledge_filing to authenticated;
create policy personal_knowledge_filing on private.knowledge_filing for all to authenticated
  using(actor_id=auth.uid() and exists(select from private.knowledge_documents d
    where d.id=knowledge_filing.document_id and d.workspace_id=knowledge_filing.workspace_id))
  with check(actor_id=auth.uid() and exists(select from private.knowledge_documents d
    where d.id=knowledge_filing.document_id and d.workspace_id=knowledge_filing.workspace_id));

create function public.file_knowledge_document(p_workspace uuid,p_document uuid,p_collection text)
returns boolean language plpgsql security invoker set search_path='' as $$
begin
  if p_collection is null then
    delete from private.knowledge_filing where actor_id=auth.uid() and workspace_id=p_workspace
      and document_id=p_document;
  else
    insert into private.knowledge_filing(workspace_id,document_id,collection)
      values(p_workspace,p_document,btrim(p_collection))
      on conflict(actor_id,workspace_id,document_id) do update set collection=excluded.collection;
  end if;
  return found;
end $$;
create function public.list_knowledge_filing(p_workspace uuid)
returns table(document_id uuid,collection text) language sql stable security invoker set search_path='' as $$
  select f.document_id,f.collection from private.knowledge_filing f
    join private.knowledge_documents d on d.id=f.document_id
    where f.workspace_id=p_workspace and f.actor_id=auth.uid()
    order by d.created_at desc,d.id limit 100
$$;
create function public.search_filed_documents(p_workspace uuid,p_collection text,p_query text,p_limit integer)
returns table(document_id uuid,revision text,ordinal smallint,start_character integer,content text)
language plpgsql stable security invoker set search_path = '' as $$
declare v_search_query tsquery;
begin
  if p_query is null or length(btrim(p_query)) not between 1 and 256 or p_limit is null or p_limit not between 1 and 20 then
    raise exception 'Invalid search parameters' using errcode = '22023';
  end if;
  v_search_query := plainto_tsquery('simple'::regconfig,p_query);
  return query select d.id,d.revision,c.ordinal,c.start_character,c.content from private.knowledge_documents d
    join private.knowledge_chunks c on c.document_id = d.id
    where d.workspace_id = p_workspace and exists(select from private.knowledge_filing f
      where f.actor_id=auth.uid() and f.workspace_id=p_workspace and f.document_id=d.id
        and f.collection=p_collection) and c.terms @@ v_search_query
    order by ts_rank(c.terms,v_search_query) desc,d.id,c.ordinal limit p_limit;
end $$;

-- Trusted workers supply version-bound vectors. No RPC grants clients vector writes.
create function public.match_filed_chunks(p_workspace uuid,p_collection text,p_embedding real[],p_version text,p_limit integer)
returns table(document_id uuid,revision text,ordinal smallint,start_character integer,content text,distance double precision)
language plpgsql stable security invoker set search_path = '' as $$
declare needle extensions.vector(256);
begin
  if array_ndims(p_embedding) is distinct from 1 or cardinality(p_embedding) <> 256
     or p_version is null or length(btrim(p_version)) not between 1 and 80
     or p_limit is null or p_limit not between 1 and 20 then
    raise exception 'Invalid embedding query' using errcode = '22023';
  end if;
  needle := p_embedding::extensions.vector(256);
  if extensions.vector_norm(needle) = 0 then
    raise exception 'Empty embedding' using errcode = '22023';
  end if;
  return query select d.id,d.revision,c.ordinal,c.start_character,c.content,
      c.embedding operator(extensions.<=>) needle as distance
    from private.knowledge_documents d join private.knowledge_chunks c on c.document_id = d.id
    where d.workspace_id = p_workspace and exists(select from private.knowledge_filing f
      where f.actor_id=auth.uid() and f.workspace_id=p_workspace and f.document_id=d.id
        and f.collection=p_collection) and c.embedding_version = p_version
      and c.embedding operator(extensions.<=>) needle < 1
    order by distance asc, d.id,c.ordinal limit p_limit;
end $$;

revoke all on function public.file_knowledge_document(uuid,uuid,text),public.list_knowledge_filing(uuid),
  public.search_filed_documents(uuid,text,text,integer),public.match_filed_chunks(uuid,text,real[],text,integer) from public,anon,authenticated,service_role;
grant execute on function public.file_knowledge_document(uuid,uuid,text),public.list_knowledge_filing(uuid),
  public.search_filed_documents(uuid,text,text,integer),public.match_filed_chunks(uuid,text,real[],text,integer) to authenticated;
commit;
