begin;

create extension if not exists vector with schema extensions;

-- Private storage stays outside the PostgREST exposed schemas. The public
-- RPCs below run with the caller's grants and row-level security.
create table private.knowledge_documents (
  id uuid primary key default gen_random_uuid(),
  workspace_id uuid not null references public.workspaces(id) on delete cascade,
  author_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
  title text not null check (length(btrim(title)) between 1 and 160),
  visibility text not null check (visibility in ('private', 'workspace')),
  revision text not null check (revision ~ '^[0-9a-f]{64}$'),
  media_type text not null check (media_type in ('text/plain', 'text/markdown')),
  created_at timestamptz not null default now(),
  expires_at timestamptz not null default (now() + interval '30 days')
);
create index knowledge_documents_workspace_idx on private.knowledge_documents(workspace_id, created_at desc, id);
create table private.knowledge_chunks (
  document_id uuid not null references private.knowledge_documents(id) on delete cascade,
  ordinal smallint not null check (ordinal between 0 and 511),
  start_character integer not null check (start_character between 0 and 262143),
  content text not null check (length(content) between 1 and 1024),
  terms tsvector generated always as (to_tsvector('simple'::regconfig, content)) stored,
  embedding extensions.vector(256),
  embedding_version text,
  check ((embedding is null) = (embedding_version is null)),
  primary key (document_id, ordinal)
);
create index knowledge_chunks_terms_idx on private.knowledge_chunks using gin(terms);

create table private.knowledge_memories (
  id uuid primary key default gen_random_uuid(),
  workspace_id uuid not null references public.workspaces(id) on delete cascade,
  author_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
  visibility text not null check (visibility in ('private','workspace')),
  content text not null check (length(btrim(content)) between 1 and 1024),
  created_at timestamptz not null default now(),
  expires_at timestamptz not null,
  check (expires_at > created_at and expires_at <= created_at + interval '90 days')
);
create index knowledge_memories_workspace_idx on private.knowledge_memories(workspace_id,created_at desc,id);
alter table private.knowledge_documents enable row level security;
alter table private.knowledge_documents force row level security;
alter table private.knowledge_chunks enable row level security;
alter table private.knowledge_chunks force row level security;
alter table private.knowledge_memories enable row level security;
alter table private.knowledge_memories force row level security;

revoke all on private.knowledge_documents, private.knowledge_chunks, private.knowledge_memories from public, anon, authenticated;
grant select, insert, delete on private.knowledge_documents, private.knowledge_memories to authenticated;
grant select on private.knowledge_chunks to authenticated;
grant insert(document_id,ordinal,start_character,content) on private.knowledge_chunks to authenticated;

create policy knowledge_document_read on private.knowledge_documents for select to authenticated
using (private.is_workspace_member(workspace_id) and expires_at > now() and (author_id = (select auth.uid()) or visibility = 'workspace'));
create policy knowledge_document_insert on private.knowledge_documents for insert to authenticated
with check (author_id = (select auth.uid()) and private.has_workspace_role(workspace_id,array['member','manager','admin','owner']));
create policy knowledge_document_delete on private.knowledge_documents for delete to authenticated
using (author_id = (select auth.uid()) and private.is_workspace_member(workspace_id));
create policy knowledge_chunk_read on private.knowledge_chunks for select to authenticated
using (exists(select 1 from private.knowledge_documents d where d.id = document_id));
create policy knowledge_chunk_insert on private.knowledge_chunks for insert to authenticated
with check (exists(select 1 from private.knowledge_documents d where d.id = document_id and d.author_id = (select auth.uid())));
create policy knowledge_memory_read on private.knowledge_memories for select to authenticated
using (expires_at > now() and private.is_workspace_member(workspace_id) and (visibility = 'workspace' or author_id = (select auth.uid())));
create policy knowledge_memory_insert on private.knowledge_memories for insert to authenticated
with check (author_id = (select auth.uid()) and private.has_workspace_role(workspace_id,array['member','manager','admin','owner']));
create policy knowledge_memory_delete on private.knowledge_memories for delete to authenticated
using (author_id = (select auth.uid()) and private.is_workspace_member(workspace_id));

create function public.register_knowledge_document(p_workspace uuid, p_title text, p_visibility text, p_media_type text, p_chunks text[])
returns uuid language plpgsql security invoker set search_path = '' as $$
declare
  document uuid;
  body text;
begin
  if p_chunks is null or array_ndims(p_chunks) is distinct from 1
     or cardinality(p_chunks) not between 1 and 512 or pg_column_size(p_chunks) > 1100000 then
    raise exception 'Invalid document chunks' using errcode = '22023';
  end if;
  if exists(select 1 from unnest(p_chunks) c where c is null or length(c) not between 1 and 1024) then
    raise exception 'Invalid document chunk' using errcode = '22023';
  end if;
  body := array_to_string(p_chunks,'');
  if octet_length(body) > 262144 or body !~ '[^[:space:]]' or
     translate(body,E'\t\n\r','') ~ '[[:cntrl:]]' then
    raise exception 'Invalid document text' using errcode = '22023';
  end if;
  insert into private.knowledge_documents(workspace_id,title,visibility,media_type,revision)
    values(p_workspace,p_title,p_visibility,p_media_type,encode(extensions.digest(convert_to(body,'UTF8'),'sha256'),'hex'))
    returning id into document;
  insert into private.knowledge_chunks(document_id,ordinal,start_character,content)
    select document, (n-1)::smallint,
      (sum(length(c)) over(order by n) - length(c))::integer, c
    from unnest(p_chunks) with ordinality as chunks(c,n);
  return document;
end $$;

create function public.list_knowledge_documents(p_workspace uuid)
returns table(id uuid,title text,visibility text,revision text,created_at timestamptz,expires_at timestamptz)
language sql stable security invoker set search_path = '' as $$
  select d.id,d.title,d.visibility,d.revision,d.created_at,d.expires_at from private.knowledge_documents d
  where d.workspace_id = p_workspace order by d.created_at desc,d.id limit 100
$$;

create function public.search_knowledge_documents(p_workspace uuid,p_query text,p_limit integer)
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
    where d.workspace_id = p_workspace and c.terms @@ v_search_query
    order by ts_rank(c.terms,v_search_query) desc,d.id,c.ordinal limit p_limit;
end $$;

-- Trusted workers supply version-bound vectors. No RPC grants clients vector writes.
create function public.match_knowledge_chunks(p_workspace uuid,p_embedding real[],p_version text,p_limit integer)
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
    where d.workspace_id = p_workspace and c.embedding_version = p_version
      and c.embedding operator(extensions.<=>) needle < 1
    order by distance asc, d.id,c.ordinal limit p_limit;
end $$;

create function public.forget_knowledge_document(p_workspace uuid,p_document uuid)
returns boolean language sql security invoker set search_path = '' as $$
  with removed as (delete from private.knowledge_documents where workspace_id = p_workspace and id = p_document returning 1)
  select exists(select 1 from removed)
$$;

create function public.remember_preference(p_workspace uuid,p_content text,p_visibility text,p_retention_days integer)
returns uuid language plpgsql security invoker set search_path = '' as $$
declare entry uuid;
begin
  if p_retention_days is null or p_retention_days not between 1 and 90 then
    raise exception 'Invalid retention' using errcode = '22023';
  end if;
  insert into private.knowledge_memories(workspace_id,content,visibility,expires_at)
  values(p_workspace,p_content,p_visibility,now() + make_interval(days => p_retention_days)) returning id into entry;
  return entry;
end $$;

create function public.list_knowledge_memories(p_workspace uuid)
returns table(id uuid,author_id uuid,content text,visibility text,created_at timestamptz,expires_at timestamptz)
language sql stable security invoker set search_path = '' as $$
  select m.id,m.author_id,m.content,m.visibility,m.created_at,m.expires_at from private.knowledge_memories m
  where m.workspace_id = p_workspace order by m.created_at desc,m.id limit 100
$$;
create function public.forget_preference(p_workspace uuid,p_memory uuid)
returns boolean language sql security invoker set search_path = '' as $$
  with removed as (delete from private.knowledge_memories where workspace_id = p_workspace and id = p_memory returning 1)
  select exists(select 1 from removed)
$$;
revoke all on function public.register_knowledge_document(uuid,text,text,text,text[]),
  public.list_knowledge_documents(uuid),public.search_knowledge_documents(uuid,text,integer),
  public.match_knowledge_chunks(uuid,real[],text,integer),
  public.forget_knowledge_document(uuid,uuid), public.remember_preference(uuid,text,text,integer),
  public.list_knowledge_memories(uuid),public.forget_preference(uuid,uuid)
from public,anon,authenticated;
grant execute on function public.register_knowledge_document(uuid,text,text,text,text[]),
  public.list_knowledge_documents(uuid),public.search_knowledge_documents(uuid,text,integer),
  public.match_knowledge_chunks(uuid,real[],text,integer),
  public.forget_knowledge_document(uuid,uuid), public.remember_preference(uuid,text,text,integer),
  public.list_knowledge_memories(uuid),public.forget_preference(uuid,uuid)
to authenticated;
commit;
