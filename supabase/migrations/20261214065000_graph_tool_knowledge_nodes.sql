-- Add separately approved pure-tool and knowledge-retrieval nodes to the
-- existing reviewed graph. Jobs still use workflow_run and the durable queue.
begin;

create or replace function private.reviewable_graph(p_text text) returns jsonb
language plpgsql immutable set search_path='' as $fn$
declare
  plan jsonb; node jsonb; ids text[]:='{}'; referenced text[]:='{}';
  expected_sinks text[]; node_id text; deps text[]; dependency text;
  condition jsonb; tool_name text; input_text text;
  n integer; i integer:=0; cap integer; local_reserved integer:=0;
begin
  if p_text is null or octet_length(p_text)>16384 then return null; end if;
  plan:=p_text::jsonb;
  if jsonb_typeof(plan) is distinct from 'object'
    or plan-array['version','tasks']<>'{}'::jsonb
    or plan->'version' is distinct from '1'::jsonb
    or jsonb_typeof(plan->'tasks') is distinct from 'array' then return null; end if;
  n:=jsonb_array_length(plan->'tasks');
  if n not between 2 and 15 then return null; end if;

  for node in select value from jsonb_array_elements(plan->'tasks') loop
    i:=i+1;
    node_id:=node->>'id';
    if jsonb_typeof(node) is distinct from 'object'
      or not(node ?& array['id','action','objective','max_output','after'])
      or node-array['id','action','objective','max_output','after','when','tool','input']<>'{}'::jsonb
      or jsonb_typeof(node->'id') is distinct from 'string'
      or coalesce(node_id,'') !~ '^[a-z][a-z0-9_-]{0,15}$' or node_id=any(ids)
      or jsonb_typeof(node->'objective') is distinct from 'string'
      or octet_length(btrim(node->>'objective')) not between 1 and 240
      or jsonb_typeof(node->'max_output') is distinct from 'number'
      or coalesce(node->>'max_output','') !~ '^[0-9]{1,3}$'
      or jsonb_typeof(node->'after') is distinct from 'array'
      or jsonb_array_length(node->'after')>14 then return null; end if;

    cap:=(node->>'max_output')::integer;
    select coalesce(array_agg(value),'{}'::text[]) into deps
      from jsonb_array_elements_text(node->'after');
    if cardinality(deps)<>jsonb_array_length(node->'after')
      or cardinality(deps)<>cardinality(array(select distinct unnest(deps)))
      or exists(select from unnest(deps) d where not d=any(ids)) then return null; end if;

    if node ? 'when' then
      condition:=node->'when';
      if i=n or jsonb_typeof(condition) is distinct from 'object'
        or not(condition ?& array['node','field','op'])
        or condition-array['node','field','op','value']<>'{}'::jsonb
        or jsonb_typeof(condition->'node') is distinct from 'string'
        or not (condition->>'node'=any(deps))
        or coalesce(condition->>'field','') not in ('kind','text')
        or coalesce(condition->>'op','') not in
          ('exists','equals','not_equals','contains','not_contains')
        or (condition->>'op'='exists' and condition ? 'value')
        or (condition->>'op'<>'exists' and (
          jsonb_typeof(condition->'value') is distinct from 'string'
          or octet_length(condition->>'value')>256)) then return null; end if;
    end if;

    if i<n then
      if node_id='finish' then return null; end if;
      case node->>'action'
        when 'local' then
          if cap not between 1 and 160 or node ? 'tool' or node ? 'input' then return null; end if;
          local_reserved:=local_reserved+768+cap;
        when 'gemini' then
          if cap not between 1 and 160 or node ? 'tool' or node ? 'input' then return null; end if;
        when 'tool' then
          tool_name:=node->>'tool'; input_text:=node->>'input';
          if cap<>0 or tool_name not in ('text_stats','sha256','json_keys','line_diff','media_info')
            or jsonb_typeof(node->'tool') is distinct from 'string'
            or jsonb_typeof(node->'input') is distinct from 'string'
            or octet_length(input_text)>8192 then return null; end if;
          if tool_name='media_info' and (
            input_text !~ '^[0-9a-f]+$' or length(input_text) not between 16 and 8192
            or length(input_text)%2<>0) then return null; end if;
        when 'knowledge' then
          tool_name:=node->>'tool'; input_text:=node->>'input';
          if cap<>0 or tool_name is distinct from 'knowledge_search'
            or jsonb_typeof(node->'input') is distinct from 'string'
            or octet_length(input_text)>512 then return null; end if;
          begin
            condition:=input_text::jsonb;
          exception when invalid_text_representation then return null;
          end;
          if jsonb_typeof(condition) is distinct from 'object'
            or not(condition ? 'query') or condition-'query'<>'{}'::jsonb
            or jsonb_typeof(condition->'query') is distinct from 'string'
            or length(btrim(condition->>'query')) not between 1 and 256 then return null; end if;
        else
          return null;
      end case;
      ids:=array_append(ids,node_id);
      referenced:=referenced||deps;
    else
      expected_sinks:=array(select value from unnest(ids) with ordinality x(value,ordinal)
        where not value=any(referenced) order by ordinal);
      if node_id<>'finish' or node->>'action' is distinct from 'local'
        or cap not between 1 and 256 or deps is distinct from expected_sinks
        or node ? 'tool' or node ? 'input' then return null; end if;
      local_reserved:=local_reserved+768+cap;
      if local_reserved>5120 then return null; end if;
    end if;
  end loop;
  return plan;
exception when invalid_text_representation or numeric_value_out_of_range then return null;
end
$fn$;

create or replace function private.validate_tool_workflow_plan(p_plan jsonb)
returns void language plpgsql security invoker set search_path='' as $fn$
declare
  node jsonb;
  identifiers text[]:=array[]::text[];
  node_id text;
  dependency text;
  condition jsonb;
  payload jsonb;
begin
  if p_plan is null or jsonb_typeof(p_plan)<>'array' or octet_length(p_plan::text)>32768
    or jsonb_array_length(p_plan) not between 1 and 8 then
    raise exception 'Invalid workflow' using errcode='22023';
  end if;
  for node in select value from jsonb_array_elements(p_plan) loop
    if jsonb_typeof(node)<>'object' then
      raise exception 'Invalid workflow node' using errcode='22023'; end if;
    node_id:=node->>'id';
    dependency:=node->>'from_node';
    if jsonb_typeof(node->'id') is distinct from 'string'
      or node_id !~ '^[a-z][a-z0-9_-]{0,39}$' or node_id=any(identifiers)
      or jsonb_typeof(node->'tool') is distinct from 'string'
      or node->>'tool' not in ('text_stats','sha256','json_keys','media_info','line_diff','knowledge_search')
      or (node-'id'-'tool'-'input'-'from_node'-'when')<>'{}'::jsonb then
      raise exception 'Invalid workflow node' using errcode='22023'; end if;
    if node ? 'input' then
      if node ? 'from_node' or jsonb_typeof(node->'input') is distinct from 'string'
        or octet_length(node->>'input')>8192 then
        raise exception 'Invalid workflow input' using errcode='22023'; end if;
    elsif jsonb_typeof(node->'from_node') is distinct from 'string'
      or not dependency=any(identifiers) then
      raise exception 'Invalid workflow dependency' using errcode='22023'; end if;
    if node->>'tool'='media_info' and (
      not(node ? 'input') or node->>'input' !~ '^[0-9a-f]+$'
      or length(node->>'input') not between 16 and 8192 or length(node->>'input')%2<>0) then
      raise exception 'Invalid media sample' using errcode='22023'; end if;
    if node->>'tool'='knowledge_search' then
      if not(node ? 'input') or node ? 'from_node' or octet_length(node->>'input')>512 then
        raise exception 'Invalid knowledge query' using errcode='22023'; end if;
      begin
        payload:=(node->>'input')::jsonb;
      exception when invalid_text_representation then
        raise exception 'Invalid knowledge query' using errcode='22023';
      end;
      if jsonb_typeof(payload) is distinct from 'object'
        or not(payload ? 'query') or payload-'query'<>'{}'::jsonb
        or jsonb_typeof(payload->'query') is distinct from 'string'
        or length(btrim(payload->>'query')) not between 1 and 256 then
        raise exception 'Invalid knowledge query' using errcode='22023'; end if;
    end if;
    if node ? 'when' then
      condition:=node->'when';
      if jsonb_typeof(condition) is distinct from 'object'
        or jsonb_typeof(condition->'node') is distinct from 'string'
        or not(condition->>'node'=any(identifiers))
        or jsonb_typeof(condition->'field') is distinct from 'string'
        or condition->>'field' !~ '^[a-z][a-z0-9_]{0,39}$'
        or (condition ? 'matches' and not (
          (jsonb_typeof(condition->'matches')='string' and octet_length(condition->>'matches')<=256)
          or (jsonb_typeof(condition->'matches')='number' and condition->>'matches' ~ '^[0-9]{1,16}$'
              and (condition->>'matches')::numeric<=9007199254740991)))
        or (condition-'node'-'field'-'matches')<>'{}'::jsonb then
        raise exception 'Invalid workflow condition' using errcode='22023'; end if;
    end if;
    identifiers:=array_append(identifiers,node_id);
  end loop;
end
$fn$;

create or replace function private.submit_tool_workflow_impl(p_id uuid,p_workspace uuid,p_plan jsonb)
returns jsonb language plpgsql security definer set search_path='' as $fn$
declare
  actor uuid:=auth.uid();
  j private.durable_jobs%rowtype;
  r private.tool_workflow_runs%rowtype;
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor) then
    raise exception 'Forbidden' using errcode='42501'; end if;
  perform private.validate_tool_workflow_plan(p_plan);
  perform pg_advisory_xact_lock(hashtextextended(p_id::text,0));
  select * into r from private.tool_workflow_runs where id=p_id;
  if found then
    if (r.workspace_id,r.actor_id,r.plan) is distinct from (p_workspace,actor,p_plan) then
      raise exception 'Workflow conflict' using errcode='23505'; end if;
    select * into strict j from private.durable_jobs where id=p_id;
    return private.job_projection(j);
  end if;
  perform pg_advisory_xact_lock(hashtextextended(p_workspace::text||actor::text,3));
  if (select count(*) from private.tool_workflow_runs
      where workspace_id=p_workspace and actor_id=actor
        and created_at>clock_timestamp()-interval '1 hour')>=20
    or (select count(*) from private.durable_jobs
        where workspace_id=p_workspace and actor_id=actor and kind='workflow_run'
          and state in ('queued','running'))>=4 then
    raise exception 'Workflow capacity reached' using errcode='22023'; end if;
  perform private.enqueue_durable_job_impl(p_id,p_workspace,actor,'workflow_run',p_id,
    clock_timestamp()+interval '5 minutes',3);
  insert into private.tool_workflow_runs(id,workspace_id,actor_id,plan)
    values(p_id,p_workspace,actor,p_plan);
  select * into strict j from private.durable_jobs where id=p_id;
  return private.job_projection(j);
end
$fn$;

create or replace function private.route_release(w uuid,a uuid,s uuid)
returns jsonb language plpgsql security definer set search_path='' as $fn$
declare
  j private.durable_jobs%rowtype;
  body text;
  released jsonb;
  graph_node text;
  workflow_plan jsonb;
  output jsonb;
begin
  if s is null then return null; end if;
  select q.* into j from private.durable_jobs q join private.route_decisions d on d.id=q.id
    where q.id=s and q.workspace_id=w and q.actor_id=a
      and q.state='succeeded' and q.cancel_requested_at is null for share of q;
  if not found then return null; end if;
  if j.kind='local_chat' and exists(
      select from private.local_ai_runs where id=s and expires_at>clock_timestamp()) then
    body:=j.result->>'text';
  elsif j.kind='gemini_chat' then
    select private.gemini_chat_projection(j,r) into released
      from private.gemini_chat_runs r where r.id=s
        and r.objective_stopped_at is null and r.expires_at>clock_timestamp();
    if released->>'answer_state'='available' then body:=released->>'answer'; end if;
  elsif j.kind='workflow_run' then
    select l.graph_node into graph_node from private.route_legs l where l.id=s;
    select r.plan into workflow_plan from private.tool_workflow_runs r
      where r.id=s and r.workspace_id=w and r.actor_id=a;
    output:=j.result->'nodes'->'result';
    if graph_node is not null and workflow_plan is not null
      and jsonb_typeof(output)='object' then
      body:=jsonb_build_object('node',graph_node,'tool',workflow_plan->0->>'tool',
        'data',output)::text;
    end if;
  end if;
  if length(btrim(body))>0 then
    return jsonb_build_object('kind',j.kind,'excerpt',left(body,800),
      'digest',encode(sha256(convert_to(body,'UTF8')),'hex'));
  end if;
  return null;
end
$fn$;

create or replace function private.workflow_checkpoint_impl(
  p_id uuid,p_worker uuid,p_fence bigint,p_node text,p_output jsonb
) returns jsonb language plpgsql security definer set search_path='' as $fn$
declare
  context jsonb;
  fingerprint bytea;
  progress private.workflow_progress%rowtype;
  node jsonb;
begin
  context:=private.read_tool_workflow_context_impl(p_id,p_worker,p_fence);
  if context is null or context->>'id' is distinct from p_id::text then
    raise exception 'Workflow unavailable' using errcode='42501'; end if;
  fingerprint:=sha256(convert_to(context::text,'UTF8'));
  select * into progress from private.workflow_progress where job_id=p_id for update;
  if not found then
    insert into private.workflow_progress(job_id,context_digest)
      values(p_id,fingerprint) returning * into progress;
  elsif progress.context_digest is distinct from fingerprint then
    raise exception 'Workflow source changed' using errcode='42501'; end if;
  if p_node is null and p_output is null then return progress.results; end if;
  select value into node from jsonb_array_elements(context->'plan') where value->>'id'=p_node;
  if node is null or jsonb_typeof(p_output) is distinct from 'object'
    or octet_length(p_output::text)>48000
    or node->>'tool' not in ('sha256','text_stats','json_keys','media_info','line_diff','knowledge_search')
    or (node->>'from_node' is not null and not(progress.results ? (node->>'from_node')))
    or (node#>>'{when,node}' is not null and not(progress.results ? (node#>>'{when,node}'))) then
    raise exception 'Invalid workflow step' using errcode='22023'; end if;
  if progress.results ? p_node then
    if progress.results->p_node is distinct from p_output then
      raise exception 'Committed workflow step changed' using errcode='23505'; end if;
  else
    update private.workflow_progress set results=results||jsonb_build_object(p_node,p_output)
      where job_id=p_id returning * into progress;
  end if;
  return progress.results;
end
$fn$;

create function private.search_bound_knowledge_impl(
  p_id uuid,p_worker uuid,p_fence bigint,p_query text
) returns jsonb language plpgsql security definer set search_path='' as $fn$
declare
  context jsonb;
  job private.durable_jobs%rowtype;
  plan jsonb;
  payload jsonb;
  citations jsonb;
  count_rows integer;
begin
  context:=private.read_tool_workflow_context_impl(p_id,p_worker,p_fence);
  if context is null or p_query is null or length(btrim(p_query)) not between 1 and 256 then
    raise exception 'Knowledge search unavailable' using errcode='42501'; end if;
  select * into strict job from private.durable_jobs where id=p_id;
  select value into plan from jsonb_array_elements(context->'plan')
    where value->>'tool'='knowledge_search';
  if plan is null then raise exception 'Knowledge search not authorized by workflow plan' using errcode='42501'; end if;
  payload:=(plan->>'input')::jsonb;
  if payload->>'query' is distinct from p_query then
    raise exception 'Knowledge query changed' using errcode='23505'; end if;

  select count(*)::integer into count_rows
    from (
      select c.document_id,c.ordinal
      from private.knowledge_documents d
      join private.knowledge_chunks c on c.document_id=d.id
      where d.workspace_id=job.workspace_id and d.expires_at>clock_timestamp()
        and (d.author_id=job.actor_id or d.visibility='workspace')
        and c.terms @@ plainto_tsquery('simple'::regconfig,p_query)
      order by ts_rank(c.terms,plainto_tsquery('simple'::regconfig,p_query)) desc,d.id,c.ordinal
      limit 3
    ) bounded;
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
  return jsonb_build_object('count',count_rows,'citations',citations);
end
$fn$;

create function public.search_bound_knowledge(
  p_id uuid,p_worker uuid,p_fence bigint,p_query text
) returns jsonb language sql security invoker set search_path='' as $fn$
  select private.search_bound_knowledge_impl(p_id,p_worker,p_fence,p_query)
$fn$;
revoke all on function private.search_bound_knowledge_impl(uuid,uuid,bigint,text),
  public.search_bound_knowledge(uuid,uuid,bigint,text) from public,anon,authenticated,service_role;
grant execute on function public.search_bound_knowledge(uuid,uuid,bigint,text) to service_role;

create function public.submit_graph_tool_node(
  p_workspace uuid,p_id uuid,p_root uuid,p_node text,p_graph_digest text,p_consent boolean
) returns jsonb language plpgsql security definer set search_path='' as $fn$
declare
  actor uuid:=auth.uid();
  root private.route_roots%rowtype;
  snapshot jsonb;
  node jsonb;
  sources jsonb;
  tool_name text;
  tool_input text;
  plan jsonb;
  decision_digest text;
  source_id uuid;
  source_digest text;
  peer_refs jsonb;
  result jsonb;
  j private.durable_jobs%rowtype;
  prior private.route_decisions%rowtype;
  leg private.route_legs%rowtype;
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor)
    or p_consent is distinct from true or p_id is null or p_root is null
    or p_node is null or p_graph_digest is null then
    raise exception 'Forbidden' using errcode='42501'; end if;
  perform pg_advisory_xact_lock(hashtextextended(p_id::text,0));
  select r.* into strict root from private.route_roots r
    join private.durable_jobs j on j.id=r.root_id
    where r.root_id=p_root and j.workspace_id=p_workspace and j.actor_id=actor
      and j.kind='local_chat' and r.graph_requested and r.graph_digest=p_graph_digest
      and r.stopped_at is null and r.expires_at>clock_timestamp()
    for update of r;
  snapshot:=public.review_route_graph(p_workspace,p_root,false,null);
  select value into node from jsonb_array_elements(snapshot->'nodes')
    where value->>'id'=p_node;
  if snapshot->>'state'<>'bound' or snapshot->>'graph_digest' is distinct from p_graph_digest
    or node is null or node->>'ready' is distinct from 'true'
    or node->>'action' not in ('tool','knowledge') then
    raise exception 'Graph tool node unavailable' using errcode='42501'; end if;

  tool_name:=node->>'tool';
  tool_input:=node->>'input';
  if node->>'action'='knowledge' and tool_name is distinct from 'knowledge_search' then
    raise exception 'Invalid knowledge node' using errcode='22023'; end if;
  if node->>'action'='tool' and tool_name not in
      ('text_stats','sha256','json_keys','line_diff','media_info') then
    raise exception 'Invalid tool node' using errcode='22023'; end if;
  if tool_input is null then raise exception 'Tool input required' using errcode='22023'; end if;

  sources:=node->'dependency_sources';
  if jsonb_typeof(sources) is distinct from 'array' or jsonb_array_length(sources)<1 then
    raise exception 'Tool dependencies unavailable' using errcode='42501'; end if;
  perform 1 from private.durable_jobs j
    join jsonb_array_elements(sources) s on j.id=(s->>'id')::uuid
    where j.workspace_id=p_workspace and j.actor_id=actor and j.state='succeeded'
    for share of j;
  if exists(select 1 from jsonb_array_elements(sources) s
      where private.route_source(p_workspace,actor,(s->>'id')::uuid)->>'digest'
        is distinct from s->>'digest') then
    raise exception 'Tool dependency release changed' using errcode='40001'; end if;
  source_id:=(sources->0->>'id')::uuid;
  source_digest:=sources->0->>'digest';
  peer_refs:=coalesce((
    select jsonb_agg(jsonb_build_object('id',v->>'id','digest',v->>'digest') order by ord)
    from jsonb_array_elements(sources) with ordinality t(v,ord) where ord>1
  ),'[]'::jsonb);
  decision_digest:=encode(sha256(convert_to(jsonb_build_object(
    'graph_digest',p_graph_digest,'node',node,'sources',sources
  )::text,'UTF8')),'hex');
  plan:=jsonb_build_array(jsonb_build_object('id','result','tool',tool_name,'input',tool_input));

  result:=private.submit_tool_workflow_impl(p_id,p_workspace,plan);
  select * into strict j from private.durable_jobs where id=p_id and kind='workflow_run';
  select * into prior from private.route_decisions where id=p_id;
  if found then
    select * into strict leg from private.route_legs where id=p_id;
    if prior.decision is distinct from decision_digest or prior.model is distinct from 'tool:'||tool_name
      or prior.source_id is distinct from source_id or prior.source_digest is distinct from source_digest
      or prior.peers is distinct from peer_refs or leg.root_id is distinct from p_root
      or leg.graph_node is distinct from p_node then
      raise exception 'Graph tool replay changed' using errcode='23505'; end if;
  else
    if root.revision>=16 then raise exception 'Graph node ceiling reached' using errcode='42501'; end if;
    update private.route_roots set revision=revision+1
      where root_id=p_root and revision=root.revision and revision<16
        and stopped_at is null and expires_at>clock_timestamp()
      returning * into root;
    if not found then raise exception 'Graph revision changed' using errcode='40001'; end if;
    insert into private.route_decisions(
      id,model,decision,binding,evidence,source_id,source_digest,grouped,peers
    ) values(p_id,'tool:'||tool_name,decision_digest,null,null,source_id,source_digest,true,peer_refs);
    insert into private.route_legs(id,root_id,revision,hosted_tokens,local_output,graph_node)
      values(p_id,p_root,root.revision,0,0,p_node);
  end if;
  return result||jsonb_build_object('graph_root',p_root,'graph_node',p_node,
    'decision_digest',decision_digest);
end
$fn$;
revoke all on function public.submit_graph_tool_node(uuid,uuid,uuid,text,text,boolean)
  from public,anon,authenticated,service_role;
grant execute on function public.submit_graph_tool_node(uuid,uuid,uuid,text,text,boolean)
  to authenticated;

commit;
