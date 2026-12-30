-- Immutable references, never a copy of the query, vector, chunk or private collection name.
begin;
create table private.objective_citation_receipts(
  id uuid primary key default gen_random_uuid(),
  objective_id uuid not null references private.objective_intakes(id) on delete cascade,
  workspace_id uuid not null,
  actor_id uuid not null,
  intake_version integer not null,
  method text not null check(method in ('text','hybrid','vector')),
  document_id uuid not null references private.knowledge_documents(id) on delete cascade,
  lifecycle_revision bigint not null,
  revision text not null,
  ordinal integer not null,
  start_character integer not null,
  end_character integer not null,
  content_digest text not null,
  evidence_digest text not null,
  index_digest text,
  created_at timestamptz not null default clock_timestamp(),
  expires_at timestamptz not null,
  unique(objective_id,intake_version,document_id,ordinal,evidence_digest)
);
alter table private.objective_citation_receipts enable row level security;
alter table private.objective_citation_receipts force row level security;
revoke all on private.objective_citation_receipts from public,anon,authenticated,service_role;

create function private.citation_index(w uuid,d uuid,v text,rev text,m text) returns text
language sql security definer set search_path='' as $$
  select j.result#>>'{embedding,evidence_digest}' from private.durable_jobs j
    where j.resource_id=d and j.workspace_id=w and j.kind='knowledge_ingest' and j.state='succeeded'
      and j.result->>'revision'=rev and j.result#>>'{embedding,evidence,version}'=v
      and j.result#>>'{embedding,evidence,model_revision}'=m
      and j.result#>>'{embedding,evidence_digest}'=private.graph_model_payload_digest(j.result#>'{embedding,evidence}')
    order by j.created_at desc,j.id desc limit 1
$$;
revoke all on function private.citation_index(uuid,uuid,text,text,text) from public,anon,authenticated,service_role;

create function public.retain_objective_citations(p_workspace uuid,p_id uuid,p_version integer,
 p_query text,p_embedding jsonb,p_sources jsonb) returns jsonb
language plpgsql security definer set search_path='' as $$
declare a uuid:=auth.uid(); expiry timestamptz; s jsonb; meta jsonb; doc record;
  proof text; selected uuid; index_proof text; needle extensions.vector(256); request_ jsonb;
  result jsonb:='[]'; matches boolean;
begin
  select expires_at into expiry from private.objective_intakes where id=p_id and version=p_version
    and workspace_id=p_workspace and actor_id=a and expires_at>clock_timestamp()
    and admitted_proposal is null and cancelled_at is null and erased_at is null for update;
  if not found or private.job_actor_allowed(p_workspace,a) is not true
    or private.workspace_feature_allowed(p_workspace,'knowledge') is not true
    or jsonb_typeof(p_sources) is distinct from 'array' or jsonb_array_length(p_sources) not between 1 and 6
    or octet_length(p_sources::text)>16384 or p_query is null or length(btrim(p_query)) not between 1 and 256 then
    raise exception 'Review current retrieval scope' using errcode='42501'; end if;
  for s in select value from jsonb_array_elements(p_sources) loop
    meta:=jsonb_strip_nulls(s->'retrieval');
    if s->>'kind' is distinct from 'document' or meta->>'objective_id' is distinct from p_id::text
      or meta->>'intake_version' is distinct from p_version::text
      or meta->>'query_digest' is distinct from encode(sha256(convert_to(p_query,'UTF8')),'hex')
      or coalesce(meta->>'method','') not in ('text','vector','hybrid') then
      raise exception 'Retrieval request changed' using errcode='22023'; end if;
    select d.id,d.lifecycle_revision,d.revision,d.expires_at,c.ordinal,c.start_character,c.content,c.embedding,
      c.embedding_version,c.terms into doc from private.knowledge_documents d
      join private.knowledge_chunks c on c.document_id=d.id
      where d.workspace_id=p_workspace and d.id=(s->>'id')::uuid and d.revision=s->>'version'
        and c.ordinal=(s->>'ordinal')::integer and d.expires_at>clock_timestamp()
        and (d.author_id=a or d.visibility='workspace') and private.knowledge_document_integrity(d.id)
        and encode(sha256(convert_to(c.content,'UTF8')),'hex')=s->>'digest' for share of d,c;
    if not found then raise exception 'Citation unavailable' using errcode='42501'; end if;
    -- Also applies collection and model authorization using the existing execution contract.
    perform private.objective_group_context(p_workspace,a,jsonb_build_array(s),'');
    matches:=doc.terms @@ plainto_tsquery('simple'::regconfig,p_query);
    index_proof:=null;
    if meta->>'method' in ('hybrid','vector') then
      request_:=jsonb_build_object('schema','thinkframe.semantic-request.v2','kind','query','scope',null,
        'version',meta->>'embedding_version','manifest_sha256',split_part(meta->>'embedding_version',':',2),
        'model_revision',meta->>'model_revision','texts',jsonb_build_array(p_query));
      if p_embedding is null or meta->>'vectors_digest' is distinct from private.semantic_vector_digest(jsonb_build_array(p_embedding))
        or meta->>'request_digest' is distinct from private.graph_model_payload_digest(request_)
        or doc.embedding_version is distinct from meta->>'embedding_version' then
        raise exception 'Embedding request mismatch' using errcode='42501'; end if;
      index_proof:=private.citation_index(p_workspace,doc.id,doc.embedding_version,doc.revision,meta->>'model_revision');
      needle:=p_embedding::text::extensions.vector(256);
      matches:=(meta->>'method'='hybrid' and matches) or doc.embedding operator(extensions.<=>) needle < 1;
      if index_proof is null then raise exception 'Index changed' using errcode='42501'; end if;
    end if;
    if matches is not true then raise exception 'Citation not matched' using errcode='42501'; end if;
    proof:=private.graph_model_payload_digest(jsonb_build_array(meta,doc.lifecycle_revision,index_proof));
    select id into selected from private.objective_citation_receipts where objective_id=p_id and intake_version=p_version
      and document_id=doc.id and ordinal=doc.ordinal and evidence_digest=proof and expires_at>clock_timestamp();
    if not found then
      if (select count(*) from private.objective_citation_receipts where objective_id=p_id)>=192 then
        raise exception 'Objective citation capacity reached' using errcode='22023'; end if;
      insert into private.objective_citation_receipts(objective_id,workspace_id,actor_id,intake_version,method,
        document_id,lifecycle_revision,revision,ordinal,start_character,end_character,content_digest,evidence_digest,index_digest,expires_at)
        values(p_id,p_workspace,a,p_version,meta->>'method',doc.id,doc.lifecycle_revision,doc.revision,doc.ordinal,
          doc.start_character,doc.start_character+length(doc.content),s->>'digest',proof,index_proof,least(expiry,doc.expires_at))
        returning id into selected;
    end if;
    result:=result||jsonb_build_array(selected);
  end loop;
  return jsonb_build_object('workspace_id',p_workspace,'actor_id',a,'id',p_id,'version',p_version,'receipts',result);
end $$;
revoke all on function public.retain_objective_citations(uuid,uuid,integer,text,jsonb,jsonb) from public,anon,authenticated,service_role;
grant execute on function public.retain_objective_citations(uuid,uuid,integer,text,jsonb,jsonb) to authenticated;

create function private.require_citation(w uuid,a uuid,s jsonb) returns void
language plpgsql security definer set search_path='' as $$
declare meta jsonb:=jsonb_strip_nulls(s->'retrieval'); r private.objective_citation_receipts%rowtype;
begin
  select x.* into r from private.objective_citation_receipts x
    join private.knowledge_documents d on d.id=x.document_id and d.lifecycle_revision=x.lifecycle_revision
    join private.objective_intakes i on i.id=x.objective_id
    where x.id=(meta->>'receipt_id')::uuid and x.workspace_id=w and x.actor_id=a and x.expires_at>clock_timestamp()
      and i.erased_at is null and i.cancelled_at is null and i.expires_at>clock_timestamp()
      and x.objective_id=(meta->>'objective_id')::uuid and x.intake_version=(meta->>'intake_version')::int
      and x.document_id=(s->>'id')::uuid and x.ordinal=(s->>'ordinal')::integer
      and x.revision=s->>'version' and x.content_digest=s->>'digest' for share of x,d,i;
  if not found or r.evidence_digest is distinct from
    private.graph_model_payload_digest(jsonb_build_array(meta-'receipt_id',r.lifecycle_revision,r.index_digest))
    or (r.index_digest is not null and r.index_digest is distinct from private.citation_index(
      w,r.document_id,meta->>'embedding_version',r.revision,meta->>'model_revision')) then
    raise exception 'Select a current citation' using errcode='42501'; end if;
end $$;
revoke all on function private.require_citation(uuid,uuid,jsonb) from public,anon,authenticated,service_role;
alter function private.objective_local_knowledge(uuid,uuid,jsonb,text) rename to objective_before_citation_receipts;
create function private.objective_local_knowledge(p_workspace uuid,p_actor uuid,p_sources jsonb,p_prompt text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare s jsonb;
begin
  for s in select value from jsonb_array_elements(p_sources) where value#>>'{retrieval,receipt_id}' is not null loop
    perform private.require_citation(p_workspace,p_actor,s);
  end loop;
  return private.objective_before_citation_receipts(p_workspace,p_actor,p_sources,p_prompt);
end $$;
revoke all on function private.objective_local_knowledge(uuid,uuid,jsonb,text) from public,anon,authenticated,service_role;
create function private.bind_objective_citations() returns trigger
language plpgsql security definer set search_path='' as $$
declare s jsonb;
begin
  if new.erased_at is not null then
    delete from private.objective_citation_receipts where objective_id=new.id;
  elsif tg_op='INSERT' or new.intake is distinct from old.intake or new.admitted_proposal is distinct from old.admitted_proposal then
    for s in select value from jsonb_array_elements(new.intake->'sources') where value ? 'retrieval' loop
      if s#>>'{retrieval,objective_id}' is distinct from new.id::text
        or (s#>>'{retrieval,intake_version}')::integer>=new.version then
        raise exception 'Wrong citation revision' using errcode='42501'; end if;
      perform private.require_citation(new.workspace_id,new.actor_id,s);
    end loop;
  end if;
  return new;
end $$;
revoke all on function private.bind_objective_citations() from public,anon,authenticated,service_role;
create trigger bind_objective_citations after insert or update of intake,admitted_proposal,erased_at
  on private.objective_intakes for each row execute function private.bind_objective_citations();

-- The same source can be re-reviewed. Never move its former grant to another node.
create table private.objective_citation_uses(
  receipt_id uuid not null references private.objective_citation_receipts(id) on delete cascade,
  proposal_id uuid not null,
  graph_revision integer not null,
  node text not null,
  authorization_digest text not null,
  selection_digest text not null,
  created_at timestamptz not null default clock_timestamp(),
  primary key(receipt_id,proposal_id,graph_revision,node,authorization_digest)
);
alter table private.objective_citation_uses enable row level security;
alter table private.objective_citation_uses force row level security;
revoke all on private.objective_citation_uses from public,anon,authenticated,service_role;
create function private.record_objective_citation_use() returns trigger
language plpgsql security definer set search_path='' as $$
declare i private.objective_intakes%rowtype; s jsonb; target text; approval jsonb;
begin
  select * into i from private.objective_intakes where id=new.root_id and admitted_proposal is not null;
  if not found then return new; end if;
  for approval in select candidate from jsonb_array_elements(new.graph_authorizations) candidate
    where candidate->>'revoked_at' is null and candidate->>'action'='local' and not exists(
      select from jsonb_array_elements(old.graph_authorizations) prior
      where prior->>'grant_digest'=candidate->>'grant_digest') loop
    target:=approval->>'node';
    for s in select value from jsonb_array_elements(i.intake->'sources')
      where value#>>'{retrieval,receipt_id}' is not null and (value->>'assigned_to'=target
      or (target='work_1' and i.intake->'continue_after_interpretation'='true'::jsonb)) loop
      perform private.require_citation(i.workspace_id,i.actor_id,s);
      insert into private.objective_citation_uses(receipt_id,proposal_id,graph_revision,node,authorization_digest,selection_digest)
        values((s#>>'{retrieval,receipt_id}')::uuid,i.admitted_proposal,new.graph_revision,target,
               approval->>'grant_digest',private.graph_model_payload_digest(s)) on conflict do nothing;
    end loop;
  end loop;
  return new;
end $$;
revoke all on function private.record_objective_citation_use() from public,anon,authenticated,service_role;
create trigger record_objective_citation_use after update of graph_authorizations on private.route_roots
 for each row execute function private.record_objective_citation_use();
commit;
