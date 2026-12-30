begin;

-- Replace the unreachable service-only maintenance paths. A caller supplies
-- no authority to operate on another author's documents or on a workspace.
revoke execute on function private.consolidate_knowledge_impl(uuid,uuid,real,integer),
  private.invalidate_knowledge_index_impl(uuid,uuid,uuid,text)
  from public,anon,authenticated,service_role;
revoke execute on function public.invalidate_knowledge_index(uuid,uuid,uuid,text)
  from public,anon,authenticated,service_role;

-- Both review and execution bind to the newest completed job. A worker
-- without a publication proof cannot make an older receipt current again.
create function private.current_knowledge_publication(w uuid,a uuid,d uuid,r text)
returns uuid language sql stable security invoker set search_path='' as $$
  select j.id from (
    select id,result,knowledge_publication_digest from private.durable_jobs
    where workspace_id=w and actor_id=a and kind='knowledge_ingest' and resource_id=d
      and state='succeeded' order by finished_at desc,id desc limit 1
  ) j
  where j.knowledge_publication_digest is not null and j.result->>'revision'=r
    and j.result->>'document_id'=d::text
    and not exists(select from private.durable_job_events e where e.job_id=j.id and e.reason='KNOWLEDGE_INDEX_INVALIDATED')
    and not exists(select from private.durable_jobs b where b.workspace_id=w and b.actor_id=a
      and b.kind='knowledge_ingest' and b.resource_id=d and b.state in ('queued','running','reconciliation_required'))
$$;
revoke all on function private.current_knowledge_publication(uuid,uuid,uuid,text) from public,anon,authenticated,service_role;

-- Advisory consolidation. Never combine ownership, copy a memory or
-- rewrite a model version in order to mark a document as a duplicate.
create or replace function public.consolidate_knowledge(p_workspace uuid,p_actor uuid,p_threshold real default 0.85,p_max_results integer default 50)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare actor uuid:=auth.uid(); report jsonb;
begin
  if actor is null or actor is distinct from p_actor or auth.role() is distinct from 'authenticated'
    or private.job_actor_allowed(p_workspace,actor) is not true
    or private.workspace_feature_allowed(p_workspace,'knowledge') is not true then
    raise exception 'Forbidden' using errcode='42501';
  end if;
  if p_threshold is null or p_threshold not between 0 and 1
    or p_max_results is null or p_max_results not between 1 and 200 then
    raise exception 'Invalid review bounds' using errcode='22023';
  end if;

  with docs as materialized (
    select id,title,revision,created_at from private.knowledge_documents
    where workspace_id=p_workspace and author_id=actor and expires_at>statement_timestamp()
    order by created_at desc,id limit 101
  ), memories as materialized (
    select id,content,created_at from private.knowledge_memories
    where workspace_id=p_workspace and author_id=actor and expires_at>statement_timestamp()
    order by created_at desc,id limit 101
  ), publications as materialized (
    select d.*,private.current_knowledge_publication(p_workspace,actor,d.id,d.revision) as job
    from (select * from docs order by created_at desc,id limit 100) d
    where private.knowledge_document_integrity(d.id)
  ), sources as materialized (
    select p.id,p.title,p.revision,p.created_at,
      case when x.indexed>0 then p.job end as publication_id,
      case when x.complete then x.version end as version,
      case when x.complete then x.center end as center
    from publications p
    left join lateral (
      select count(embedding) as indexed, count(*)=count(embedding) and count(distinct embedding_version)=1 as complete,
        min(embedding_version) as version,extensions.avg(embedding) as center
      from private.knowledge_chunks where document_id=p.id and p.job is not null
    ) x on true
  ), pairs as materialized (
    select 'document' as kind,l.id as left_id,r.id as right_id,
      case when l.revision=r.revision then 'exact' else 'cosine' end as method,
      case when l.revision=r.revision then 1::float8
        when l.version=r.version and extensions.vector_norm(l.center)>0 and extensions.vector_norm(r.center)>0
        then 1-extensions.cosine_distance(l.center,r.center) end as similarity
    from sources l join sources r on l.id<r.id
    union all
    select 'memory',l.id,r.id,'exact',1::float8
      from (select * from memories order by created_at desc,id limit 100) l join (select * from memories order by created_at desc,id limit 100) r
      on l.id<r.id and l.content=r.content
  ), ranked as materialized (
    select * from pairs where similarity between p_threshold and 1
    order by similarity desc,method desc,kind,left_id,right_id limit p_max_results+1
  )
  select jsonb_build_object('workspace_id',p_workspace,'actor_id',actor,
    'documents',coalesce((select jsonb_agg(jsonb_build_object('id',id,'title',title,'revision',revision,
      'publication_id',publication_id) order by created_at desc,id) from sources),'[]'::jsonb),
    'matches',coalesce((select jsonb_agg(to_jsonb(m) order by similarity desc,method desc,kind,left_id,right_id)
      from (select * from ranked order by similarity desc,method desc,kind,left_id,right_id limit p_max_results) m),'[]'::jsonb),
    'truncated',(select count(*) from docs)>(select count(*) from sources) or
      (select count(*) from memories)>100 or (select count(*) from ranked)>p_max_results)
    into report;
  return report;
end $$;

-- The publication is the idempotency key. Replaying an acknowledgement
-- never clears a replacement index, even if the source digest is unchanged.
create function public.invalidate_reviewed_knowledge_index(
  p_workspace uuid,p_actor uuid,p_document uuid,p_revision text,p_publication uuid,p_confirm boolean
) returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); j private.durable_jobs%rowtype; reused boolean;
begin
  if actor is null or actor is distinct from p_actor or auth.role() is distinct from 'authenticated'
    or private.job_actor_allowed(p_workspace,actor) is not true
    or private.workspace_feature_allowed(p_workspace,'knowledge') is not true or p_confirm is not true then
    raise exception 'Forbidden' using errcode='42501';
  end if;
  perform 1 from private.knowledge_documents where id=p_document and author_id=actor
    and workspace_id=p_workspace and revision=p_revision and expires_at>clock_timestamp() for update;
  if not found or not private.knowledge_document_integrity(p_document) then
    raise exception 'Document unavailable' using errcode='42501';
  end if;
  select * into j from private.durable_jobs where id=p_publication and workspace_id=p_workspace
    and actor_id=actor and resource_id=p_document and kind='knowledge_ingest' and state='succeeded'
    and knowledge_publication_digest is not null and result->>'revision'=p_revision;
  if not found then raise exception 'Index changed' using errcode='23505'; end if;
  select exists(select from private.durable_job_events where job_id=j.id and reason='KNOWLEDGE_INDEX_INVALIDATED') into reused;
  if not reused then
    if private.current_knowledge_publication(p_workspace,actor,p_document,p_revision) is distinct from j.id then
      raise exception 'Index changed' using errcode='23505';
    end if;
    update private.knowledge_chunks set embedding=null,embedding_version=null
      where document_id=p_document and embedding is not null;
    if not found then raise exception 'Index unavailable' using errcode='23505'; end if;
    perform private.record_job_event(j,'KNOWLEDGE_INDEX_INVALIDATED');
  end if;
  return jsonb_build_object('workspace_id',p_workspace,'actor_id',actor,'document_id',p_document,
    'revision',p_revision,'publication_id',j.id,'reused',reused);
end $$;
revoke all on function public.consolidate_knowledge(uuid,uuid,real,integer),
  public.invalidate_reviewed_knowledge_index(uuid,uuid,uuid,text,uuid,boolean)
  from public,anon,authenticated,service_role;
grant execute on function public.consolidate_knowledge(uuid,uuid,real,integer),
  public.invalidate_reviewed_knowledge_index(uuid,uuid,uuid,text,uuid,boolean) to authenticated;

commit;
