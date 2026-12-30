-- Bounded caller-visible index sample, never an assertion of query service health.
begin;
create function public.objective_index_readiness(p_workspace uuid,p_version text,p_revision text,p_documents uuid[])
returns jsonb language plpgsql security definer set search_path='' as $body$
declare actor uuid:=auth.uid(); snapshot jsonb;
begin
  if actor is null or not coalesce(private.job_actor_allowed(p_workspace,actor),false)
    or private.workspace_feature_allowed(p_workspace,'knowledge') is not true
    or p_documents is null or cardinality(p_documents)>12 then
    raise exception 'Knowledge inventory unavailable' using errcode='42501';
  end if;
  with visible as materialized (
    select d.id,d.revision from private.knowledge_documents d
    where d.workspace_id=p_workspace and d.expires_at>clock_timestamp()
      and (d.author_id=actor or d.visibility='workspace')
      and (cardinality(p_documents)=0 or d.id=any(p_documents))
    order by d.created_at desc,d.id limit 33
  ), sample as (
    select v.*,private.knowledge_document_integrity(v.id) as current_source,
      exists(select from private.durable_jobs j where j.workspace_id=p_workspace and j.resource_id=v.id
        and j.kind='knowledge_ingest' and j.state in ('queued','running')) as pending,
      exists(select from private.durable_jobs j where j.workspace_id=p_workspace and j.resource_id=v.id
        and j.state='succeeded' and j.result->>'revision'=v.revision
        and j.result#>>'{embedding,evidence,scope,document_id}'=v.id::text
        and j.result#>>'{embedding,evidence,version}'=p_version
        and j.result#>>'{embedding,evidence,model_revision}'=p_revision
        and j.result#>'{embedding,evidence,dimensions}'='256'::jsonb
        and j.result#>>'{embedding,evidence_digest}'=private.graph_model_payload_digest(j.result#>'{embedding,evidence}')) as attested
    from (select * from visible limit 32) v
  ), coverage as (
    select s.id,s.pending,s.current_source,s.attested,count(c.ordinal) as chunks,
      count(c.ordinal) filter(where c.terms is not null) as lexical,
      count(c.ordinal) filter(where c.embedding_version=p_version and c.embedding is not null) as vectors
      from sample s left join private.knowledge_chunks c on c.document_id=s.id
      group by s.id,s.pending,s.current_source,s.attested
  )
  select jsonb_build_object('actor_id',actor,'workspace_id',p_workspace,'sampled',(select count(*)>32 from visible),
    'documents',count(*),'pending',count(*) filter(where pending),
    'text',count(*) filter(where current_source and chunks>0 and chunks=lexical),
    'vector',count(*) filter(where current_source and not pending and attested and chunks>0 and chunks=vectors),
    'hybrid',count(*) filter(where current_source and not pending and attested and chunks>0 and chunks=vectors and chunks=lexical))
    into snapshot from coverage;
  return snapshot;
end
$body$;
revoke all on function public.objective_index_readiness(uuid,text,text,uuid[]) from public,anon,authenticated,service_role;
grant execute on function public.objective_index_readiness(uuid,text,text,uuid[]) to authenticated;
commit;
