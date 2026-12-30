-- General bounded adaptive route DAGs. The existing durable_jobs, route_roots,
-- route_legs, route_decisions and provider admission remain authoritative.
begin;

alter table private.route_roots drop constraint route_roots_graph_plan_check;
alter table private.route_roots add constraint route_roots_graph_plan_check
  check(graph_plan is null or octet_length(graph_plan::text)<=16384);

create or replace function private.reviewable_graph(p_text text) returns jsonb
language plpgsql immutable set search_path='' as $fn$
declare
  plan jsonb;
  node jsonb;
  ids text[]:='{}';
  referenced text[]:='{}';
  expected_sinks text[];
  node_id text;
  dependency text;
  deps text[];
  condition jsonb;
  n integer;
  i integer:=0;
  cap integer;
  local_reserved integer:=0;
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
      or node-array['id','action','objective','max_output','after','when']<>'{}'::jsonb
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
      if jsonb_typeof(condition) is distinct from 'object'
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
          or octet_length(condition->>'value')>256)) then
        return null;
      end if;
    end if;

    if i<n then
      if node_id='finish' or coalesce(node->>'action','') not in ('local','gemini')
        or cap not between 1 and 160 then return null; end if;
      ids:=array_append(ids,node_id);
      referenced:=referenced||deps;
      if node->>'action'='local' then local_reserved:=local_reserved+768+cap; end if;
    else
      expected_sinks:=array(select value from unnest(ids) with ordinality x(value,ordinal)
        where not value=any(referenced) order by ordinal);
      if node_id<>'finish' or node->>'action' is distinct from 'local'
        or cap not between 1 and 256 or deps is distinct from expected_sinks then return null; end if;
      local_reserved:=local_reserved+768+cap;
      if local_reserved>5120 then return null; end if;
    end if;
  end loop;
  return plan;
exception when invalid_text_representation or numeric_value_out_of_range then return null;
end
$fn$;

create or replace function public.review_route_graph(
  p_workspace uuid,p_root uuid,p_bind boolean default false,p_digest text default null
) returns jsonb language plpgsql security definer set search_path='' as $fn$
declare
  actor uuid:=auth.uid();
  t private.route_roots%rowtype;
  q private.durable_jobs%rowtype;
  src jsonb;
  plan jsonb;
  digest text;
  status text;
  nodes jsonb:='[]';
  node jsonb;
  leg uuid;
  leg_state text;
  deps text[];
  dep text;
  dep_leg uuid;
  dep_state text;
  dep_src jsonb;
  sources jsonb;
  skipped jsonb;
  node_states jsonb:='{}'::jsonb;
  node_ready boolean;
  final_node boolean;
  node_state text;
  dependencies_ready boolean;
  dependencies_blocked boolean;
  dependencies_skipped boolean;
  condition jsonb;
  condition_source jsonb;
  condition_value text;
  condition_met boolean;
  first_source uuid;
begin
  if actor is null or p_bind is null or not private.job_actor_allowed(p_workspace,actor)
    then raise exception 'Forbidden' using errcode='42501'; end if;
  select j.* into q from private.durable_jobs j join private.route_roots r on r.root_id=j.id
    where j.id=p_root and j.workspace_id=p_workspace and j.actor_id=actor and j.kind='local_chat'
      and r.graph_requested;
  if not found then raise exception 'Graph unavailable' using errcode='42501'; end if;
  if p_bind then
    select * into strict t from private.route_roots where root_id=p_root for update;
  else
    select * into strict t from private.route_roots where root_id=p_root;
  end if;
  src:=private.route_source(p_workspace,actor,p_root);
  if t.stopped_at is not null or t.expires_at<=clock_timestamp() then
    status:='closed';
  elsif src is null then
    status:=case when q.state in ('queued','running') then 'planning' else 'unavailable' end;
  else
    digest:=src->>'digest';
    if t.graph_plan is not null then
      if t.graph_digest is distinct from digest then status:='unavailable';
      else plan:=t.graph_plan; status:='bound'; end if;
    else
      plan:=private.reviewable_graph(q.result->>'text');
      if plan is not null and exists(
        select 1 from jsonb_array_elements(plan->'tasks') n where n->>'action'='gemini'
      ) and not exists(select 1 from private.local_ai_runs r where r.id=p_root
        and left(r.prompt,62)=E'THINKFRAME PRIVATE GRAPH PLAN:\nAllowed actions: local, gemini.') then
        plan:=null;
      end if;
      status:=case when plan is null then 'invalid' else 'review' end;
    end if;
  end if;
  if p_bind then
    if status not in ('review','bound') or p_digest is null or p_digest is distinct from digest
      or (status='review' and t.revision<>1) then
      raise exception 'Plan changed or unavailable' using errcode='23505';
    end if;
    if status='review' then
      update private.route_roots set graph_plan=plan,graph_digest=digest where root_id=p_root;
      status:='bound';
    end if;
  end if;

  if status in ('review','bound') then
    for node in select value from jsonb_array_elements(plan->'tasks') loop
      select coalesce(array_agg(value),'{}'::text[]) into deps
        from jsonb_array_elements_text(node->'after');
      sources:='[]'::jsonb;
      skipped:='[]'::jsonb;
      dependencies_ready:=true;
      dependencies_blocked:=false;
      dependencies_skipped:=false;

      if cardinality(deps)=0 then
        dep_src:=private.route_source(p_workspace,actor,p_root);
        if dep_src is null then
          dependencies_ready:=false;
        else
          sources:=jsonb_build_array(jsonb_build_object('node','planner','id',p_root,
            'digest',dep_src->>'digest','kind',dep_src->>'kind','excerpt',left(dep_src->>'excerpt',240)));
        end if;
      else
        foreach dep in array deps loop
          dep_state:=node_states->>dep;
          if dep_state='released' then
            select l.id into dep_leg from private.route_legs l
              where l.root_id=p_root and l.graph_node=dep;
            dep_src:=case when dep_leg is null then null
              else private.route_source(p_workspace,actor,dep_leg) end;
            if dep_src is null then
              dependencies_blocked:=true;
            else
              sources:=sources||jsonb_build_array(jsonb_build_object('node',dep,'id',dep_leg,
                'digest',dep_src->>'digest','kind',dep_src->>'kind','excerpt',left(dep_src->>'excerpt',240)));
            end if;
          elsif dep_state='skipped' then
            dependencies_skipped:=true;
            skipped:=skipped||jsonb_build_array(dep);
          elsif dep_state in ('failed','blocked','unavailable','closed') then
            dependencies_blocked:=true;
          else
            dependencies_ready:=false;
          end if;
          dep_leg:=null;
        end loop;
      end if;

      condition_met:=true;
      condition:=node->'when';
      if condition is not null then
        select value into condition_source from jsonb_array_elements(sources)
          where value->>'node'=condition->>'node';
        if condition_source is null then
          condition_met:=false;
        elsif condition->>'op'='exists' then
          condition_met:=true;
        else
          condition_value:=case when condition->>'field'='kind'
            then condition_source->>'kind' else condition_source->>'excerpt' end;
          condition_met:=case condition->>'op'
            when 'equals' then condition_value=condition->>'value'
            when 'not_equals' then condition_value is distinct from condition->>'value'
            when 'contains' then position(condition->>'value' in coalesce(condition_value,''))>0
            when 'not_contains' then position(condition->>'value' in coalesce(condition_value,''))=0
            else false end;
        end if;
      end if;

      select l.id,j.state into leg,leg_state from private.route_legs l
        left join private.durable_jobs j on j.id=l.id and j.workspace_id=p_workspace and j.actor_id=actor
        where l.root_id=p_root and l.graph_node=node->>'id';
      final_node:=node->>'id'='finish';
      if leg is not null then
        if private.route_source(p_workspace,actor,leg) is not null then
          node_state:='released';
        elsif leg_state in ('failed','cancelled','reconciliation_required') then
          node_state:=case when leg_state='reconciliation_required' then 'blocked' else 'failed' end;
        elsif leg_state in ('queued','running') then
          node_state:=leg_state;
        else
          node_state:='unavailable';
        end if;
        node_ready:=false;
      elsif dependencies_blocked then
        node_state:='blocked';
        node_ready:=false;
      elsif not dependencies_ready then
        node_state:='waiting';
        node_ready:=false;
      elsif not condition_met or (dependencies_skipped and not final_node) then
        node_state:='skipped';
        node_ready:=false;
      elsif final_node and dependencies_skipped and jsonb_array_length(sources)=0 then
        dep_src:=private.route_source(p_workspace,actor,p_root);
        if dep_src is null then
          node_state:='blocked';
          node_ready:=false;
        else
          sources:=jsonb_build_array(jsonb_build_object('node','planner','id',p_root,
            'digest',dep_src->>'digest','kind',dep_src->>'kind','excerpt',left(dep_src->>'excerpt',240)));
          node_state:='ready';
          node_ready:=status='bound';
        end if;
      else
        node_state:='ready';
        node_ready:=status='bound';
      end if;

      first_source:=case when jsonb_array_length(sources)>0
        then (sources->0->>'id')::uuid else null end;
      nodes:=nodes||jsonb_build_array(node||jsonb_build_object(
        'job_id',leg,'state',node_state,'ready',node_ready,'source_id',first_source,
        'dependency_sources',sources,'skipped_dependencies',skipped,
        'join_released',jsonb_array_length(sources)>1));
      node_states:=node_states||jsonb_build_object(node->>'id',node_state);
    end loop;
  end if;
  return jsonb_build_object('workspace_id',p_workspace,'actor_id',actor,'id',p_root,
    'state',status,'graph_digest',case when status in ('review','bound') then digest end,'nodes',nodes);
end
$fn$;

-- Graph nodes can carry several independently released predecessors. Keep the
-- legacy sibling handoff for non-graph callers; graph authorization is checked
-- against the exact ordered dependency projection below.
create function private.submit_graph_route_node(
  p_workspace uuid,p_id uuid,p_prompt text,p_maximum integer,p_model text,p_route jsonb,
  p_binding text,p_evidence text,p_source uuid,p_source_digest text,p_decision text,
  p_seconds integer,p_consent boolean,p_tree_limit integer,p_revision integer,
  p_hosted_tokens integer,p_delay integer,p_context integer,p_peers jsonb,
  p_context_profile jsonb,p_graph_root uuid,p_graph_node text,p_graph_digest text
) returns jsonb language plpgsql security definer set search_path='' as $fn$
declare
  actor uuid:=auth.uid();
  snapshot jsonb;
  node jsonb;
  sources jsonb;
  expected_peers jsonb;
  prompt_text text;
  prompt_value jsonb;
  source_value jsonb;
  expected_source jsonb;
  actual_source jsonb;
  source_id uuid;
  source_digest text;
  previous jsonb;
  result jsonb;
  observed jsonb;
  idx integer:=0;
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor)
    or p_consent is distinct from true or jsonb_typeof(p_peers) is distinct from 'array'
    or octet_length(p_peers::text)>8192 then
    raise exception 'Forbidden' using errcode='42501';
  end if;
  snapshot:=public.review_route_graph(p_workspace,p_graph_root,false,null);
  select value into node from jsonb_array_elements(snapshot->'nodes')
    where value->>'id'=p_graph_node;
  if snapshot->>'state'<>'bound' or snapshot->>'graph_digest' is distinct from p_graph_digest
    or node is null or node->>'ready' is distinct from 'true'
    or node->>'action' not in ('local','gemini') then
    raise exception 'Graph node unavailable' using errcode='42501';
  end if;
  sources:=node->'dependency_sources';
  if jsonb_typeof(sources) is distinct from 'array' or jsonb_array_length(sources)<1 then
    raise exception 'Graph dependencies unavailable' using errcode='42501';
  end if;
  perform 1 from private.durable_jobs j
    join jsonb_array_elements(sources) s on j.id=(s->>'id')::uuid
    where j.workspace_id=p_workspace and j.actor_id=actor and j.state='succeeded'
    for share of j;
  if exists(select 1 from jsonb_array_elements(sources) s
      where private.route_source(p_workspace,actor,(s->>'id')::uuid)->>'digest'
        is distinct from s->>'digest') then
    raise exception 'Graph dependency release changed' using errcode='40001';
  end if;
  source_value:=sources->0;
  source_id:=(source_value->>'id')::uuid;
  source_digest:=source_value->>'digest';
  if p_source is distinct from source_id or p_source_digest is distinct from source_digest
    or p_peers is distinct from coalesce((
      select jsonb_agg(jsonb_build_object('id',v->>'id','digest',v->>'digest',
        'kind',v->>'kind','excerpt',v->>'excerpt') order by ord)
      from jsonb_array_elements(sources) with ordinality t(v,ord) where ord>1
    ),'[]'::jsonb) then
    raise exception 'Graph dependency evidence changed' using errcode='23505';
  end if;
  if p_route is null and exists(select 1 from jsonb_array_elements(sources) v
      where v->>'kind' is distinct from 'local_chat') then
    raise exception 'Hosted context transfer requires a fresh local-only source' using errcode='42501';
  end if;

  prompt_text:=case when p_route is null
    then private.hosted_objective_payload(p_prompt)->>'task' else p_prompt end;
  begin
    prompt_value:=prompt_text::jsonb;
  exception when invalid_text_representation then
    raise exception 'Invalid graph prompt envelope' using errcode='22023';
  end;
  if jsonb_typeof(prompt_value) is distinct from 'object'
    or prompt_value->>'objective' is distinct from node->>'objective'
    or jsonb_typeof(prompt_value->'sources') is distinct from 'array'
    or jsonb_array_length(prompt_value->'sources')<>jsonb_array_length(sources)
    or coalesce(prompt_value->'skipped_dependencies','[]'::jsonb)
       is distinct from coalesce(node->'skipped_dependencies','[]'::jsonb)
    or coalesce(prompt_value->'unavailable_dependencies','[]'::jsonb)
       is distinct from coalesce(node->'unavailable_dependencies','[]'::jsonb) then
    raise exception 'Graph prompt changed' using errcode='23505';
  end if;
  for expected_source in select value from jsonb_array_elements(sources) loop
    select value into actual_source from jsonb_array_elements(prompt_value->'sources')
      where value->>'id'=expected_source->>'id';
    if actual_source is null
      or actual_source->>'excerpt' is distinct from expected_source->>'excerpt' then
      raise exception 'Graph prompt evidence changed' using errcode='23505';
    end if;
  end loop;

  select peers into previous from private.route_decisions where id=p_id;
  if found and previous is distinct from coalesce((
    select jsonb_agg(jsonb_build_object('id',v->>'id','digest',v->>'digest') order by ord)
    from jsonb_array_elements(p_peers) with ordinality t(v,ord)
  ),'[]'::jsonb) then
    raise exception 'Graph replay changed dependencies' using errcode='23505';
  end if;

  result:=private.submit_context_route(p_workspace,p_id,p_prompt,p_maximum,p_model,p_route,
    p_binding,p_evidence,p_source,p_source_digest,p_decision,p_seconds,p_consent,p_tree_limit,
    p_revision,p_hosted_tokens,p_delay,p_context);
  if p_route is not null then
    if p_context_profile is null then raise exception 'Loaded profile required' using errcode='42501'; end if;
    select l.context_profile into observed from private.compute_listeners l
      where l.identity=encode(sha256(convert_to(p_route::text,'UTF8')),'hex')
        and l.route=p_route and p_workspace=any(l.workspaces)
        and l.profile_at>clock_timestamp()-interval '45 seconds'
        and l.context_at>clock_timestamp()-interval '45 seconds'
        and l.seen_at>clock_timestamp()-interval '45 seconds'
        and private.valid_loaded_profile(l.context_profile,p_route,p_context,l.slots)
        and private.compute_free(l.device,l.identity,l.slots) for share;
    if observed is null or p_context_profile is distinct from observed then
      raise exception 'Loaded context changed; review route again' using errcode='23505';
    end if;
    update private.route_decisions set local_context_profile=observed where id=p_id;
  elsif p_context_profile is not null then
    raise exception 'Unexpected hosted profile' using errcode='22023';
  end if;
  update private.route_decisions set peers=coalesce((
    select jsonb_agg(jsonb_build_object('id',v->>'id','digest',v->>'digest') order by ord)
    from jsonb_array_elements(p_peers) with ordinality t(v,ord)
  ),'[]'::jsonb) where id=p_id;
  return result;
end
$fn$;

create or replace function public.submit_intelligence_route(
  p_workspace uuid,p_id uuid,p_prompt text,p_maximum integer,p_model text,p_route jsonb,
  p_binding text,p_evidence text,p_source uuid,p_source_digest text,p_decision text,
  p_seconds integer,p_consent boolean,p_tree_limit integer,p_revision integer,
  p_hosted_tokens integer,p_delay integer,p_context integer default null,p_peers jsonb default '[]',
  p_context_profile jsonb default null,p_graph_outline boolean default false,
  p_graph_root uuid default null,p_graph_node text default null,p_graph_digest text default null
) returns jsonb language plpgsql security definer set search_path='' as $fn$
declare
  actor uuid:=auth.uid();
  t private.route_roots%rowtype;
  old_leg private.route_legs%rowtype;
  bound_root uuid;
  snapshot jsonb;
  node jsonb;
  result jsonb;
  graph_child boolean;
begin
  if actor is null or p_id is null or p_consent is distinct from true or p_graph_outline is null
    or not private.job_actor_allowed(p_workspace,actor) then
    raise exception 'Forbidden' using errcode='42501';
  end if;
  perform pg_advisory_xact_lock(hashtextextended(p_id::text,0));
  select l.root_id into bound_root from private.route_legs l where l.id=p_source;
  if bound_root is not null then
    select r.* into t from private.route_roots r join private.durable_jobs j on j.id=r.root_id
      where r.root_id=bound_root and j.workspace_id=p_workspace and j.actor_id=actor
      for update of r;
    if not found then raise exception 'Forbidden' using errcode='42501'; end if;
  end if;
  graph_child:=p_graph_root is not null or p_graph_node is not null or p_graph_digest is not null;
  if p_graph_outline and (graph_child or p_source is not null or p_route is null
      or p_maximum<>512 or left(p_prompt,30)<>'THINKFRAME PRIVATE GRAPH PLAN:') then
    raise exception 'Private planner required' using errcode='22023';
  end if;
  if graph_child is distinct from coalesce(t.graph_requested,false) then
    raise exception 'Review graph node before execution' using errcode='42501';
  end if;
  select * into old_leg from private.route_legs where id=p_id;
  if graph_child then
    if p_graph_root is distinct from bound_root or p_graph_digest is null
      or p_graph_digest is distinct from t.graph_digest or t.graph_plan is null
      or p_graph_node is null or p_graph_outline then
      raise exception 'Graph changed' using errcode='23505';
    end if;
    snapshot:=public.review_route_graph(p_workspace,p_graph_root,false,null);
    select value into node from jsonb_array_elements(snapshot->'nodes')
      where value->>'id'=p_graph_node;
    if snapshot->>'state'<>'bound' or node is null
      or (old_leg.id is null and (node->>'ready') is distinct from 'true')
      or (old_leg.id is not null and (old_leg.graph_node is distinct from p_graph_node
        or old_leg.root_id is distinct from bound_root))
      or p_maximum>(node->>'max_output')::integer
      or (p_route is null) is distinct from (node->>'action'='gemini') then
      raise exception 'Node unavailable or changed' using errcode='23505';
    end if;
    result:=private.submit_graph_route_node(
      p_workspace,p_id,p_prompt,p_maximum,p_model,p_route,p_binding,p_evidence,p_source,
      p_source_digest,p_decision,p_seconds,p_consent,p_tree_limit,p_revision,p_hosted_tokens,
      p_delay,p_context,p_peers,p_context_profile,p_graph_root,p_graph_node,p_graph_digest);
    if old_leg.id is null then
      update private.route_legs set graph_node=p_graph_node
        where id=p_id and root_id=p_graph_root and graph_node is null;
      if not found then raise exception 'Graph node identity changed' using errcode='23505'; end if;
    end if;
  else
    if p_graph_outline and (p_graph_root is not null or p_graph_node is not null or p_graph_digest is not null)
      then raise exception 'Invalid graph root' using errcode='22023'; end if;
    result:=private.submit_before_graph(p_workspace,p_id,p_prompt,p_maximum,p_model,p_route,
      p_binding,p_evidence,p_source,p_source_digest,p_decision,p_seconds,p_consent,p_tree_limit,
      p_revision,p_hosted_tokens,p_delay,p_context,p_peers,p_context_profile);
    if p_graph_outline then
      update private.route_roots set graph_requested=true where root_id=p_id;
    end if;
  end if;
  return result;
end
$fn$;

revoke all on function private.reviewable_graph(text),
  private.submit_graph_route_node(uuid,uuid,text,integer,text,jsonb,text,text,uuid,text,text,
    integer,boolean,integer,integer,integer,integer,integer,jsonb,jsonb,uuid,text,text),
  public.review_route_graph(uuid,uuid,boolean,text),
  public.submit_intelligence_route(uuid,uuid,text,integer,text,jsonb,text,text,uuid,text,text,
    integer,boolean,integer,integer,integer,integer,integer,jsonb,jsonb,boolean,uuid,text,text)
  from public,anon,authenticated,service_role;
grant execute on function public.review_route_graph(uuid,uuid,boolean,text),
  public.submit_intelligence_route(uuid,uuid,text,integer,text,jsonb,text,text,uuid,text,text,
    integer,boolean,integer,integer,integer,integer,integer,jsonb,jsonb,boolean,uuid,text,text)
  to authenticated;

commit;
