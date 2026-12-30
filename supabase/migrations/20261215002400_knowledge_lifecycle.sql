-- Retained source identities, exact citations and bounded physical expiry.
-- Uses the original knowledge/chunk/memory tables, durable queue and audit
-- events. No second ingestion queue or execution permission is introduced.
begin;

alter table private.knowledge_documents add column lifecycle_revision integer not null default 1
  check(lifecycle_revision between 1 and 2147483647);
alter table private.knowledge_memories add column lifecycle_revision integer not null default 1
  check(lifecycle_revision between 1 and 2147483647);
alter table private.knowledge_documents add constraint knowledge_document_retention_bound
  check(isfinite(created_at) and isfinite(expires_at) and expires_at>created_at
    and expires_at<=created_at+interval '2160 hours') not valid;
create index knowledge_documents_expiration on private.knowledge_documents(expires_at,id);
create index knowledge_memories_expiration on private.knowledge_memories(expires_at,id);
create unique index knowledge_lifecycle_command on public.audit_events
  (workspace_id,actor_user_id,(metadata->>'command_id')) where event_type='knowledge.lifecycle.command';

create function private.knowledge_source_immutable() returns trigger
language plpgsql set search_path='' as $body$
begin
  if (to_jsonb(new)-array['expires_at','visibility','lifecycle_revision']) is distinct from
      (to_jsonb(old)-array['expires_at','visibility','lifecycle_revision'])
    or new.lifecycle_revision<>old.lifecycle_revision then
    raise exception 'Knowledge source identity is immutable' using errcode='23505'; end if;
  if (new.expires_at,new.visibility) is distinct from (old.expires_at,old.visibility) then
    if old.lifecycle_revision=2147483647 or not isfinite(new.expires_at)
      or new.expires_at<=new.created_at or new.expires_at>new.created_at+interval '2160 hours'
      or new.expires_at>old.expires_at and old.expires_at<=clock_timestamp() then
      raise exception 'Knowledge lifecycle bound' using errcode='22023'; end if;
    new.lifecycle_revision:=old.lifecycle_revision+1;
  end if;
  return new;
end
$body$;
create trigger knowledge_document_identity before update on private.knowledge_documents
  for each row execute function private.knowledge_source_immutable();
create trigger knowledge_memory_identity before update on private.knowledge_memories
  for each row execute function private.knowledge_source_immutable();

create function private.knowledge_chunk_immutable() returns trigger
language plpgsql set search_path='' as $body$
begin
  if (new.document_id,new.ordinal,new.start_character,new.content) is distinct from
      (old.document_id,old.ordinal,old.start_character,old.content) then
    raise exception 'Knowledge chunk identity is immutable' using errcode='23505'; end if;
  return new;
end
$body$;
create trigger knowledge_chunk_identity before update on private.knowledge_chunks
  for each row execute function private.knowledge_chunk_immutable();

create function private.knowledge_document_integrity(p_id uuid) returns boolean
language sql stable security definer set search_path='' as $body$
  select coalesce((select count(*) between 1 and 512
    and bool_and(ordinal=expected_ordinal and start_character=expected_start)
    and octet_length(string_agg(content,'' order by ordinal))<=262144
    and encode(sha256(convert_to(string_agg(content,'' order by ordinal),'UTF8')),'hex')=
      (select revision from private.knowledge_documents where id=p_id)
    from (select ordinal,start_character,content,row_number() over(order by ordinal)-1 as expected_ordinal,
      coalesce(sum(length(content)) over(order by ordinal rows between unbounded preceding and 1 preceding),0) as expected_start
      from private.knowledge_chunks where document_id=p_id) bounded),false)
$body$;

create function private.knowledge_source_view(p_workspace uuid,p_actor uuid,p_kind text,p_id uuid) returns jsonb
language plpgsql stable security definer set search_path='' as $body$
declare d private.knowledge_documents%rowtype; m private.knowledge_memories%rowtype;
begin
  if not private.job_actor_allowed(p_workspace,p_actor) then return null; end if;
  if p_kind='document' then
    select * into d from private.knowledge_documents where id=p_id and workspace_id=p_workspace
      and (author_id=p_actor or visibility='workspace' and expires_at>clock_timestamp());
    if not found then return null; end if;
    return jsonb_build_object('source_kind','document','source_id',d.id,'workspace_id',d.workspace_id,'author_id',d.author_id,
      'source_digest',d.revision,'lifecycle_revision',d.lifecycle_revision,'label',d.title,'visibility',d.visibility,
      'media_type',d.media_type,'created_at',d.created_at,'expires_at',d.expires_at,
      'retention_ceiling',d.created_at+interval '2160 hours','state',case when d.expires_at>clock_timestamp() then 'live' else 'expired' end,
      'editable',d.author_id=p_actor,'chunk_count',(select count(*) from private.knowledge_chunks where document_id=d.id));
  elsif p_kind='memory' then
    select * into m from private.knowledge_memories where id=p_id and workspace_id=p_workspace
      and (author_id=p_actor or visibility='workspace' and expires_at>clock_timestamp());
    if not found then return null; end if;
    return jsonb_build_object('source_kind','memory','source_id',m.id,'workspace_id',m.workspace_id,'author_id',m.author_id,
      'source_digest',encode(sha256(convert_to(m.content,'UTF8')),'hex'),'lifecycle_revision',m.lifecycle_revision,
      'label',case when m.expires_at>clock_timestamp() then left(btrim(m.content),120) else 'Expired memory' end,
      'visibility',m.visibility,'media_type',null,'created_at',m.created_at,'expires_at',m.expires_at,
      'retention_ceiling',m.created_at+interval '2160 hours','state',case when m.expires_at>clock_timestamp() then 'live' else 'expired' end,
      'editable',m.author_id=p_actor,'chunk_count',0);
  end if;
  return null;
end
$body$;

create function public.read_knowledge_references(p_workspace uuid,p_documents jsonb,p_memories uuid[],p_private_only boolean default false)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare actor uuid:=auth.uid(); ref jsonb; item jsonb; documents jsonb:='[]'; memories jsonb:='[]'; memory_id uuid;
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor) then raise exception 'Forbidden' using errcode='42501'; end if;
  if p_private_only is null or jsonb_typeof(p_documents) is distinct from 'array' or jsonb_array_length(p_documents)>20
    or octet_length(p_documents::text)>8192 or p_memories is null or cardinality(p_memories)>2
    or array_position(p_memories,null) is not null
    or (select count(distinct value) from unnest(p_memories) value)<>cardinality(p_memories)
    or (select count(distinct value) from jsonb_array_elements(p_documents) value)<>jsonb_array_length(p_documents) then
    raise exception 'Invalid bounded source references' using errcode='22023'; end if;
  for ref in select value from jsonb_array_elements(p_documents) loop
    if jsonb_typeof(ref) is distinct from 'object' or ref-array['document_id','revision','ordinal']<>'{}'::jsonb
      or not(ref ?& array['document_id','revision','ordinal'])
      or coalesce(ref->>'document_id','') !~ '^[a-f0-9]{8}(-[a-f0-9]{4}){3}-[a-f0-9]{12}$'
      or coalesce(ref->>'revision','') !~ '^[a-f0-9]{64}$' or jsonb_typeof(ref->'ordinal') is distinct from 'number'
      or coalesce(ref->>'ordinal','') !~ '^(0|[1-9][0-9]{0,2})$' or (ref->>'ordinal')::integer>511 then
      raise exception 'Invalid citation identity' using errcode='22023'; end if;
    select jsonb_build_object('document_id',d.id,'workspace_id',d.workspace_id,'author_id',d.author_id,
      'revision',d.revision,'ordinal',c.ordinal,'start_character',c.start_character,'end_character',c.start_character+length(c.content),
      'content',c.content,'content_digest',encode(sha256(convert_to(c.content,'UTF8')),'hex'),
      'title',d.title,'visibility',d.visibility,'created_at',d.created_at,'expires_at',d.expires_at) into item
      from private.knowledge_documents d join private.knowledge_chunks c on c.document_id=d.id
      where d.id=(ref->>'document_id')::uuid and d.workspace_id=p_workspace and d.revision=ref->>'revision'
        and c.ordinal=(ref->>'ordinal')::integer and d.expires_at>clock_timestamp()
        and (d.author_id=actor or d.visibility='workspace')
        and (not p_private_only or d.author_id=actor and d.visibility='private')
        and private.knowledge_document_integrity(d.id) for share of d,c;
    if item is null then raise exception 'Citation unavailable or changed' using errcode='42501'; end if;
    documents:=documents||jsonb_build_array(item);
  end loop;
  foreach memory_id in array p_memories loop
    select jsonb_build_object('id',m.id,'workspace_id',m.workspace_id,'author_id',m.author_id,'content',m.content,
      'content_digest',encode(sha256(convert_to(m.content,'UTF8')),'hex'),'visibility',m.visibility,
      'created_at',m.created_at,'expires_at',m.expires_at) into item from private.knowledge_memories m
      where m.id=memory_id and m.workspace_id=p_workspace and m.expires_at>clock_timestamp()
        and (m.author_id=actor or m.visibility='workspace')
        and (not p_private_only or m.author_id=actor and m.visibility='private') for share;
    if item is null then raise exception 'Memory unavailable or changed' using errcode='42501'; end if;
    memories:=memories||jsonb_build_array(item);
  end loop;
  return jsonb_build_object('schema','thinkframe.knowledge-references.v1','workspace_id',p_workspace,'actor_id',actor,
    'private_only',p_private_only,'documents',documents,'memories',memories);
end
$body$;

-- Remove no execution history or resource holds. A running ingest receives
-- cancellation while retaining its lease until the normal worker/reaper
-- acknowledges it; source deletion independently prevents vector publication.
create function private.cancel_erased_knowledge_ingests() returns trigger
language plpgsql security definer set search_path='' as $body$
declare j private.durable_jobs%rowtype;
begin
  for j in select * from private.durable_jobs where resource_id=old.id and workspace_id=old.workspace_id
    and actor_id=old.author_id and kind='knowledge_ingest' and state in ('queued','running')
    order by id for update nowait loop
    update private.durable_jobs set cancel_requested_at=coalesce(cancel_requested_at,clock_timestamp()),
      state=case when state='queued' then 'cancelled' else state end,
      finished_at=case when state='queued' then clock_timestamp() else finished_at end,
      error_code=case when state='queued' then 'KNOWLEDGE_SOURCE_ERASED' else error_code end,
      updated_at=clock_timestamp() where id=j.id returning * into j;
    perform private.record_job_event(j,'KNOWLEDGE_SOURCE_ERASED');
  end loop;
  return old;
end
$body$;
create trigger cancel_erased_knowledge_jobs before delete on private.knowledge_documents
  for each row execute function private.cancel_erased_knowledge_ingests();

create function public.knowledge_lifecycle(p_workspace uuid,p_action text,p_command uuid default null,p_kind text default null,
  p_source uuid default null,p_digest text default null,p_revision integer default null,p_ordinal integer default null,
  p_expires timestamptz default null,p_before jsonb default null,p_consent boolean default false)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare actor uuid:=auth.uid(); mutation boolean:=p_action in ('retention','forget'); target jsonb; response jsonb;
  d private.knowledge_documents%rowtype; m private.knowledge_memories%rowtype; receipt jsonb; saved jsonb;
  prior_expiry timestamptz; created timestamptz; revision integer; digest text; rows jsonb:='[]'; next_cursor jsonb;
  citation jsonb; refs jsonb; history jsonb; reused boolean:=false; before_at timestamptz; before_kind text; before_id uuid;
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor) then raise exception 'Forbidden' using errcode='42501'; end if;
  if p_action is null or p_action not in ('list','read','citation','retention','forget') or p_consent is null
    or mutation is distinct from p_consent or mutation is distinct from (p_command is not null)
    or mutation is distinct from (p_digest is not null) or mutation is distinct from (p_revision is not null)
    or (p_action<>'list') is distinct from (p_source is not null) or (p_action<>'list') is distinct from (p_kind is not null)
    or p_kind is not null and p_kind not in ('document','memory')
    or (p_action='retention') is distinct from (p_expires is not null)
    or (p_action='citation') is distinct from (p_ordinal is not null)
    or p_action='citation' and (p_kind<>'document' or p_ordinal not between 0 and 511)
    or p_before is not null and p_action<>'list'
    or mutation and (p_revision not between 1 and 2147483646 or p_digest !~ '^[a-f0-9]{64}$') then
    raise exception 'Invalid knowledge lifecycle command' using errcode='22023'; end if;
  if mutation then
    perform pg_advisory_xact_lock(hashtextextended(p_workspace::text||actor::text||p_command::text,24));
    select metadata into saved from public.audit_events where workspace_id=p_workspace and actor_user_id=actor
      and event_type='knowledge.lifecycle.command' and metadata->>'command_id'=p_command::text;
    if found then
      if (saved->>'action',saved->>'source_kind',saved->>'source_id',saved->>'source_digest',saved->>'previous_revision')
        is distinct from (p_action,p_kind,p_source::text,p_digest,p_revision::text)
        or (saved->>'expires_at')::timestamptz is distinct from p_expires then
        raise exception 'Knowledge command identity changed' using errcode='23505'; end if;
      receipt:=saved; reused:=true;
    else
      if p_kind='document' then
        -- Lock jobs before their source in the same order as worker commit.
        perform 1 from private.durable_jobs where resource_id=p_source and workspace_id=p_workspace
          and actor_id=actor and kind='knowledge_ingest' and state in ('queued','running') order by id for update;
        select * into d from private.knowledge_documents where id=p_source and workspace_id=p_workspace and author_id=actor for update;
        if not found then raise exception 'Owned document unavailable' using errcode='42501'; end if;
        digest:=d.revision; revision:=d.lifecycle_revision; prior_expiry:=d.expires_at; created:=d.created_at;
      else
        select * into m from private.knowledge_memories where id=p_source and workspace_id=p_workspace and author_id=actor for update;
        if not found then raise exception 'Owned memory unavailable' using errcode='42501'; end if;
        digest:=encode(sha256(convert_to(m.content,'UTF8')),'hex'); revision:=m.lifecycle_revision;
        prior_expiry:=m.expires_at; created:=m.created_at;
      end if;
      if (digest,revision) is distinct from (p_digest,p_revision) then
        raise exception 'Knowledge source or lifecycle changed' using errcode='23505'; end if;
      if p_action='retention' then
        if prior_expiry<=clock_timestamp() or not isfinite(p_expires) or p_expires<=clock_timestamp()
          or p_expires>created+interval '2160 hours' or p_expires=prior_expiry then
          raise exception 'Retention cannot revive expired data or exceed ninety days' using errcode='22023'; end if;
        if p_kind='document' then update private.knowledge_documents set expires_at=p_expires where id=p_source;
        else update private.knowledge_memories set expires_at=p_expires where id=p_source; end if;
      else
        if p_kind='document' then delete from private.knowledge_documents where id=p_source;
        else delete from private.knowledge_memories where id=p_source; end if;
      end if;
      receipt:=jsonb_build_object('schema','thinkframe.knowledge-lifecycle-receipt.v1','command_id',p_command,
        'workspace_id',p_workspace,'actor_id',actor,'action',p_action,'source_kind',p_kind,'source_id',p_source,
        'source_digest',digest,'previous_revision',revision,'revision',revision+1,'previous_expires_at',prior_expiry,
        'expires_at',p_expires,'payload_erased',p_action='forget','historical_copies_retained',true,'created_at',clock_timestamp());
      insert into public.audit_events(actor_user_id,workspace_id,event_type,metadata)
        values(actor,p_workspace,'knowledge.lifecycle.command',receipt);
    end if;
  end if;
  if p_action='list' then
    if p_before is not null then
      if jsonb_typeof(p_before) is distinct from 'object' or p_before-array['created_at','source_kind','source_id']<>'{}'::jsonb
        or not(p_before ?& array['created_at','source_kind','source_id'])
        or coalesce(p_before->>'source_kind','') not in ('document','memory')
        or coalesce(p_before->>'source_id','') !~ '^[a-f0-9]{8}(-[a-f0-9]{4}){3}-[a-f0-9]{12}$'
        then raise exception 'Invalid source cursor' using errcode='22023'; end if;
      before_at:=(p_before->>'created_at')::timestamptz; before_kind:=p_before->>'source_kind'; before_id:=(p_before->>'source_id')::uuid;
      if before_at is null or not isfinite(before_at) then raise exception 'Invalid source cursor' using errcode='22023'; end if;
    end if;
    select coalesce(jsonb_agg(private.knowledge_source_view(p_workspace,actor,source_kind,id)
      order by created_at desc,source_kind desc,id desc),'[]'::jsonb) into rows from (
      select * from (
        select 'document'::text as source_kind,id,created_at from private.knowledge_documents where workspace_id=p_workspace
          and (author_id=actor or visibility='workspace' and expires_at>clock_timestamp())
        union all
        select 'memory',id,created_at from private.knowledge_memories where workspace_id=p_workspace
          and (author_id=actor or visibility='workspace' and expires_at>clock_timestamp())
      ) sources where before_at is null or (created_at,source_kind,id)<(before_at,before_kind,before_id)
      order by created_at desc,source_kind desc,id desc limit 51
    ) bounded;
    if jsonb_array_length(rows)>50 then
      next_cursor:=jsonb_build_object('created_at',rows->49->'created_at','source_kind',rows->49->'source_kind','source_id',rows->49->'source_id');
      rows:=rows-50;
    end if;
  else
    target:=private.knowledge_source_view(p_workspace,actor,p_kind,p_source);
    if target is null and not mutation then raise exception 'Knowledge source unavailable' using errcode='42501'; end if;
    if p_action='citation' then
      refs:=public.read_knowledge_references(p_workspace,jsonb_build_array(jsonb_build_object(
        'document_id',p_source,'revision',target->>'source_digest','ordinal',p_ordinal)),array[]::uuid[],false);
      citation:=refs->'documents'->0;
    end if;
  end if;
  select coalesce(jsonb_agg(metadata order by created_at desc,id desc),'[]'::jsonb) into history from (
    select id,created_at,metadata from public.audit_events where workspace_id=p_workspace and actor_user_id=actor
      and event_type='knowledge.lifecycle.command' order by created_at desc,id desc limit 50
  ) bounded;
  response:=jsonb_build_object('schema','thinkframe.knowledge-lifecycle.v1','workspace_id',p_workspace,'actor_id',actor,
    'action',p_action,'command_id',p_command,'source_kind',p_kind,'source_id',p_source,'source',target,'sources',rows,
    'citation',citation,'receipt',receipt,'history',history,'next_cursor',next_cursor,'reused',reused,
    'retention_max_days',90,'historical_copies_retained',true);
  return response;
end
$body$;

create function public.purge_expired_knowledge(p_limit integer) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare candidate record; d private.knowledge_documents%rowtype; m private.knowledge_memories%rowtype;
  documents integer:=0; memories integer:=0; chunks integer:=0; source_chunks integer; pending boolean;
begin
  if auth.role() is distinct from 'service_role' then raise exception 'Forbidden' using errcode='42501'; end if;
  if p_limit is null or p_limit not between 1 and 100 then raise exception 'Invalid retention batch' using errcode='22023'; end if;
  for candidate in select * from (
    select 'document'::text as kind,id,expires_at from private.knowledge_documents where expires_at<=clock_timestamp()
    union all select 'memory',id,expires_at from private.knowledge_memories where expires_at<=clock_timestamp()
  ) expired order by expires_at,kind,id limit p_limit loop
    -- Do not wait behind an active embedding commit and reverse its lock
    -- order. A contended source is left for the next bounded maintenance run.
    if candidate.kind='document' then
      begin
        perform 1 from private.durable_jobs where kind='knowledge_ingest' and resource_id=candidate.id
          and state in ('queued','running') order by id for update nowait;
        select * into d from private.knowledge_documents where id=candidate.id and expires_at<=clock_timestamp() for update nowait;
        if not found then continue; end if;
        source_chunks:=(select count(*) from private.knowledge_chunks where document_id=d.id);
        delete from private.knowledge_documents where id=d.id;
        chunks:=chunks+source_chunks;
        documents:=documents+1;
        insert into public.audit_events(actor_user_id,workspace_id,event_type,metadata) values(d.author_id,d.workspace_id,
          'knowledge.retention.expired',jsonb_build_object('source_kind','document','source_id',d.id,'source_digest',d.revision,
            'lifecycle_revision',d.lifecycle_revision,'expires_at',d.expires_at,'payload_erased',true));
      exception when lock_not_available then continue;
      end;
    else
      begin
        select * into m from private.knowledge_memories where id=candidate.id and expires_at<=clock_timestamp() for update nowait;
        if not found then continue; end if;
        delete from private.knowledge_memories where id=m.id;
        memories:=memories+1;
        insert into public.audit_events(actor_user_id,workspace_id,event_type,metadata) values(m.author_id,m.workspace_id,
          'knowledge.retention.expired',jsonb_build_object('source_kind','memory','source_id',m.id,
            'source_digest',encode(sha256(convert_to(m.content,'UTF8')),'hex'),'lifecycle_revision',m.lifecycle_revision,
            'expires_at',m.expires_at,'payload_erased',true));
      exception when lock_not_available then continue;
      end;
    end if;
  end loop;
  pending:=exists(select 1 from private.knowledge_documents where expires_at<=clock_timestamp())
    or exists(select 1 from private.knowledge_memories where expires_at<=clock_timestamp());
  return jsonb_build_object('documents_removed',documents,'memories_removed',memories,'chunks_removed',chunks,
    'more_pending',pending,'historical_copies_retained',true);
end
$body$;

-- Both sides retain independent revision checks. Reindexing changes only
-- vectors; it cannot rewrite text, chunk positions or the source digest.
alter function private.read_knowledge_ingest_impl(uuid,uuid,bigint) rename to read_knowledge_ingest_before_lifecycle;
revoke all on function private.read_knowledge_ingest_before_lifecycle(uuid,uuid,bigint) from public,anon,authenticated,service_role;
create function private.read_knowledge_ingest_impl(p_id uuid,p_worker uuid,p_fence bigint) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare context jsonb;
begin
  context:=private.read_knowledge_ingest_before_lifecycle(p_id,p_worker,p_fence);
  if not private.knowledge_document_integrity((context->>'document_id')::uuid)
    or not private.entitlement_dispatch_allowed(p_id,p_worker,p_fence) then
    raise exception 'Knowledge source or execution policy changed' using errcode='42501'; end if;
  return context;
end
$body$;
alter function private.finish_knowledge_ingest_impl(uuid,uuid,bigint,text,jsonb) rename to finish_knowledge_ingest_before_lifecycle;
revoke all on function private.finish_knowledge_ingest_before_lifecycle(uuid,uuid,bigint,text,jsonb) from public,anon,authenticated,service_role;
create function private.finish_knowledge_ingest_impl(p_id uuid,p_worker uuid,p_fence bigint,p_revision text,p_vectors jsonb)
returns text language plpgsql security definer set search_path='' as $body$
declare j private.durable_jobs%rowtype; d private.knowledge_documents%rowtype;
begin
  j:=private.knowledge_job_allowed(p_id,p_worker,p_fence);
  select * into d from private.knowledge_documents where id=j.resource_id and workspace_id=j.workspace_id
    and author_id=j.actor_id and expires_at>clock_timestamp() for update;
  if not found or d.revision is distinct from p_revision or not private.knowledge_document_integrity(d.id) then
    raise exception 'Knowledge source changed before publication' using errcode='42501'; end if;
  return private.finish_knowledge_ingest_before_lifecycle(p_id,p_worker,p_fence,p_revision,p_vectors);
end
$body$;

-- Knowledge outputs remain data, never an authorization. Reusing a released
-- excerpt requires the exact current source revision, position and text.
create function private.knowledge_output_current(p_workspace uuid,p_actor uuid,p_output jsonb) returns boolean
language plpgsql security definer set search_path='' as $body$
declare citation jsonb; content text;
begin
  if not private.job_actor_allowed(p_workspace,p_actor) or jsonb_typeof(p_output) is distinct from 'object'
    or p_output-array['count','citations']<>'{}'::jsonb or not(p_output ?& array['count','citations'])
    or jsonb_typeof(p_output->'citations') is distinct from 'array' or jsonb_array_length(p_output->'citations')>3
    or jsonb_typeof(p_output->'count') is distinct from 'number'
    or p_output->>'count' is distinct from jsonb_array_length(p_output->'citations')::text
    or (select count(distinct value) from jsonb_array_elements(p_output->'citations') value)<>jsonb_array_length(p_output->'citations') then return false; end if;
  for citation in select value from jsonb_array_elements(p_output->'citations') loop
    if jsonb_typeof(citation) is distinct from 'object' or citation-array['document_id','revision','ordinal','start_character','excerpt']<>'{}'::jsonb
      or not(citation ?& array['document_id','revision','ordinal','start_character','excerpt'])
      or coalesce(citation->>'document_id','') !~ '^[a-f0-9]{8}(-[a-f0-9]{4}){3}-[a-f0-9]{12}$'
      or coalesce(citation->>'revision','') !~ '^[a-f0-9]{64}$'
      or jsonb_typeof(citation->'ordinal') is distinct from 'number' or coalesce(citation->>'ordinal','') !~ '^(0|[1-9][0-9]{0,2})$'
      or jsonb_typeof(citation->'start_character') is distinct from 'number'
      or coalesce(citation->>'start_character','') !~ '^(0|[1-9][0-9]{0,5})$'
      or jsonb_typeof(citation->'excerpt') is distinct from 'string' then return false; end if;
    select c.content into content from private.knowledge_documents d join private.knowledge_chunks c on c.document_id=d.id
      where d.id=(citation->>'document_id')::uuid and d.workspace_id=p_workspace and d.revision=citation->>'revision'
        and d.expires_at>clock_timestamp() and (d.author_id=p_actor or d.visibility='workspace')
        and c.ordinal=(citation->>'ordinal')::integer and c.start_character=(citation->>'start_character')::integer
        and private.knowledge_document_integrity(d.id) for share of d,c;
    if content is null or left(content,240) is distinct from citation->>'excerpt' then return false; end if;
  end loop;
  return true;
end
$body$;

alter function private.read_tool_workflow_context_impl(uuid,uuid,bigint) rename to workflow_context_before_knowledge_lifecycle;
revoke all on function private.workflow_context_before_knowledge_lifecycle(uuid,uuid,bigint) from public,anon,authenticated,service_role;
create function private.read_tool_workflow_context_impl(p_id uuid,p_worker uuid,p_fence bigint) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare context jsonb; saved jsonb; node jsonb; j private.durable_jobs%rowtype;
begin
  context:=private.workflow_context_before_knowledge_lifecycle(p_id,p_worker,p_fence);
  if context is null then return null; end if;
  select * into strict j from private.durable_jobs where id=p_id;
  select results into saved from private.workflow_progress where job_id=p_id for share;
  for node in select value from jsonb_array_elements(context->'plan') where value->>'tool'='knowledge_search' loop
    if saved ? (node->>'id') and saved->(node->>'id') is distinct from '{"skipped":true}'::jsonb
      and not private.knowledge_output_current(j.workspace_id,j.actor_id,saved->(node->>'id')) then
      raise exception 'Knowledge dependency expired or changed' using errcode='42501'; end if;
  end loop;
  return context;
end
$body$;

alter function private.workflow_checkpoint_impl(uuid,uuid,bigint,text,jsonb) rename to workflow_checkpoint_before_knowledge_lifecycle;
revoke all on function private.workflow_checkpoint_before_knowledge_lifecycle(uuid,uuid,bigint,text,jsonb) from public,anon,authenticated,service_role;
create function private.workflow_checkpoint_impl(p_id uuid,p_worker uuid,p_fence bigint,p_node text,p_output jsonb)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare context jsonb; saved jsonb; node jsonb; j private.durable_jobs%rowtype;
begin
  context:=private.read_tool_workflow_context_impl(p_id,p_worker,p_fence);
  if context is null then raise exception 'Workflow unavailable' using errcode='42501'; end if;
  select * into strict j from private.durable_jobs where id=p_id;
  if p_node is not null then
    select value into node from jsonb_array_elements(context->'plan') where value->>'id'=p_node;
    if node->>'tool'='knowledge_search' and p_output is distinct from '{"skipped":true}'::jsonb
      and not private.knowledge_output_current(j.workspace_id,j.actor_id,p_output) then
      raise exception 'Knowledge source changed before checkpoint' using errcode='42501'; end if;
  end if;
  saved:=private.workflow_checkpoint_before_knowledge_lifecycle(p_id,p_worker,p_fence,p_node,p_output);
  for node in select value from jsonb_array_elements(context->'plan') where value->>'tool'='knowledge_search' loop
    if saved ? (node->>'id') and saved->(node->>'id') is distinct from '{"skipped":true}'::jsonb
      and not private.knowledge_output_current(j.workspace_id,j.actor_id,saved->(node->>'id')) then
      raise exception 'Retained knowledge checkpoint unavailable' using errcode='42501'; end if;
  end loop;
  return saved;
end
$body$;

alter function private.route_release(uuid,uuid,uuid) rename to route_release_before_knowledge_lifecycle;
revoke all on function private.route_release_before_knowledge_lifecycle(uuid,uuid,uuid) from public,anon,authenticated,service_role;
create function private.route_release(w uuid,a uuid,s uuid) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare j private.durable_jobs%rowtype; node jsonb;
begin
  select * into j from private.durable_jobs where id=s and workspace_id=w and actor_id=a;
  if found and j.kind='workflow_run' then
    for node in select n from private.tool_workflow_runs r cross join lateral jsonb_array_elements(r.plan) n
      where r.id=s and n->>'tool'='knowledge_search' loop
      -- The existing fenced worker validates immutable conditions before
      -- publishing an exact skipped result. It contains no released excerpt.
      if j.result->'nodes'->(node->>'id') is distinct from '{"skipped":true}'::jsonb
        and not private.knowledge_output_current(w,a,j.result->'nodes'->(node->>'id')) then return null; end if;
    end loop;
  end if;
  return private.route_release_before_knowledge_lifecycle(w,a,s);
end
$body$;

revoke all on function private.knowledge_source_immutable(),private.knowledge_chunk_immutable(),
  private.knowledge_document_integrity(uuid),private.knowledge_source_view(uuid,uuid,text,uuid),
  private.cancel_erased_knowledge_ingests(),private.knowledge_output_current(uuid,uuid,jsonb),
  private.read_knowledge_ingest_impl(uuid,uuid,bigint),private.finish_knowledge_ingest_impl(uuid,uuid,bigint,text,jsonb),
  private.read_tool_workflow_context_impl(uuid,uuid,bigint),
  private.workflow_checkpoint_impl(uuid,uuid,bigint,text,jsonb),private.route_release(uuid,uuid,uuid),
  public.read_knowledge_references(uuid,jsonb,uuid[],boolean),
  public.knowledge_lifecycle(uuid,text,uuid,text,uuid,text,integer,integer,timestamptz,jsonb,boolean),
  public.purge_expired_knowledge(integer) from public,anon,authenticated,service_role;
grant execute on function public.read_knowledge_references(uuid,jsonb,uuid[],boolean),
  public.knowledge_lifecycle(uuid,text,uuid,text,uuid,text,integer,integer,timestamptz,jsonb,boolean) to authenticated;
grant execute on function private.workflow_checkpoint_impl(uuid,uuid,bigint,text,jsonb),
  private.read_knowledge_ingest_impl(uuid,uuid,bigint),private.finish_knowledge_ingest_impl(uuid,uuid,bigint,text,jsonb),
  private.read_tool_workflow_context_impl(uuid,uuid,bigint),
  public.purge_expired_knowledge(integer) to service_role;
commit;
