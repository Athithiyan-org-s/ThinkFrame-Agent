begin;

create or replace function private.search_bound_knowledge_impl(
  p_id uuid,p_worker uuid,p_fence bigint,p_query text
) returns jsonb language plpgsql security definer set search_path='' as $fn$
declare
  context jsonb;
  job private.durable_jobs%rowtype;
  saved jsonb;
  citations jsonb;
  result jsonb;
begin
  context:=private.read_tool_workflow_context_impl(p_id,p_worker,p_fence);
  if context is null or p_query is null or length(btrim(p_query)) not between 1 and 256 then
    raise exception 'Knowledge search unavailable' using errcode='42501'; end if;
  select * into strict job from private.durable_jobs where id=p_id;
  select results into saved from private.workflow_progress where job_id=p_id for share;
  -- Match the exact fixed input in the live plan, including later nodes.
  -- Neither a previous result nor caller text may substitute another query.
  if not exists (
    select 1 from jsonb_array_elements(context->'plan') as n
    cross join lateral (select n->'when' as rule, saved->(n#>>'{when,node}') as prior) gate
    where (not (n ? 'when') or (
      jsonb_typeof(prior)='object' and prior is distinct from '{"skipped":true}'::jsonb
      and prior ? (rule->>'field')
      and (not (rule ? 'matches') or prior->(rule->>'field')=rule->'matches')
    ))
    and case when n->>'tool'='knowledge_search' then
      (n->>'input')::jsonb=jsonb_build_object('query',p_query) else false end
  ) then
    raise exception 'Knowledge query unavailable' using errcode='42501';
  end if;

  select coalesce(jsonb_agg(jsonb_build_object(
      'document_id',bounded.document_id,'revision',bounded.revision,
      'ordinal',bounded.ordinal,'start_character',bounded.start_character,
      'excerpt',left(bounded.content,240)
    ) order by bounded.rank desc,bounded.document_id,bounded.ordinal),'[]'::jsonb)
    into citations
    from (
      select d.id as document_id,d.revision,c.ordinal,c.start_character,c.content,
        ts_rank(c.terms,plainto_tsquery('simple'::regconfig,p_query)) as rank
      from private.knowledge_documents d
      join private.knowledge_chunks c on c.document_id=d.id
      where d.workspace_id=job.workspace_id and d.expires_at>clock_timestamp()
        and (d.author_id=job.actor_id or d.visibility='workspace')
        and c.terms @@ plainto_tsquery('simple'::regconfig,p_query)
      order by rank desc,d.id,c.ordinal limit 3
    ) bounded;
  -- Derive the count and excerpts from one snapshot, then check the
  -- same source revisions and visibility required at checkpoint time.
  result := jsonb_build_object('count',jsonb_array_length(citations),'citations',citations);
  if not private.knowledge_output_current(job.workspace_id,job.actor_id,result) then
    raise exception 'Knowledge source unavailable' using errcode='42501';
  end if;
  return result;
end
$fn$;

commit;
