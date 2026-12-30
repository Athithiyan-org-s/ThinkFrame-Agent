-- Extend the existing reviewed route graph from independent fan-out to
-- topologically ordered single-predecessor DAG nodes plus the existing fan-in.
-- The same route roots/legs, consents, budgets and dispatch RPCs remain authoritative.
begin;

create or replace function private.reviewable_graph(p_text text) returns jsonb
language plpgsql immutable set search_path='' as $fn$
declare
  plan jsonb;
  node jsonb;
  ids text[]:='{}';
  node_id text;
  dependency text;
  referenced text[]:='{}';
  expected_sinks text[];
  n integer;
  i integer:=0;
  cap integer;
  branch_local integer:=1280;
begin
  if p_text is null or octet_length(p_text)>2048 then return null; end if;
  plan:=p_text::jsonb;
  if jsonb_typeof(plan) is distinct from 'object'
    or plan-array['version','tasks']<>'{}'::jsonb
    or plan->'version' is distinct from '1'::jsonb
    or jsonb_typeof(plan->'tasks') is distinct from 'array' then return null; end if;
  n:=jsonb_array_length(plan->'tasks');
  if n not between 2 and 4 then return null; end if;
  for node in select value from jsonb_array_elements(plan->'tasks') loop
    i:=i+1;
    node_id:=node->>'id';
    if jsonb_typeof(node) is distinct from 'object'
      or not(node ?& array['id','action','objective','max_output','after'])
      or node-array['id','action','objective','max_output','after']<>'{}'::jsonb
      or jsonb_typeof(node->'id') is distinct from 'string'
      or coalesce(node_id,'') !~ '^[a-z][a-z0-9_]{0,15}$' or node_id=any(ids)
      or jsonb_typeof(node->'objective') is distinct from 'string'
      or octet_length(btrim(node->>'objective')) not between 1 and 400
      or jsonb_typeof(node->'max_output') is distinct from 'number'
      or coalesce(node->>'max_output','') !~ '^[0-9]{1,3}$'
      or jsonb_typeof(node->'after') is distinct from 'array' then return null; end if;
    cap:=(node->>'max_output')::integer;
    if cap<1 then return null; end if;
    if i<n then
      if node_id='finish' or coalesce(node->>'action','') not in ('local','gemini')
        or jsonb_array_length(node->'after')>1 or cap>160 then return null; end if;
      if jsonb_array_length(node->'after')=1 then
        dependency:=node->'after'->>0;
        if dependency is null or not dependency=any(ids) then return null; end if;
        referenced:=array_append(referenced,dependency);
      end if;
      ids:=array_append(ids,node_id);
      if node->>'action'='local' then branch_local:=branch_local+768+cap; end if;
    else
      expected_sinks:=array(select value from unnest(ids) with ordinality x(value,ordinal)
        where not value=any(referenced) order by ordinal);
      if node_id<>'finish' or node->>'action' is distinct from 'local' or cap>256
        or node->'after'<>to_jsonb(expected_sinks) or branch_local+768+cap>5120 then return null; end if;
    end if;
  end loop;
  return plan;
exception when invalid_text_representation or numeric_value_out_of_range then return null;
end
$fn$;

create or replace function public.route_siblings(p_workspace uuid,p_source uuid) returns jsonb
language plpgsql security definer set search_path='' as $fn$
declare
  actor uuid:=auth.uid();
  origin jsonb;
  item jsonb;
  candidate uuid;
  result jsonb:='[]';
  graph_root uuid;
  graph_node text;
  plan jsonb;
  finish_node jsonb;
  dependency text;
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor) then
    raise exception 'Forbidden' using errcode='42501';
  end if;
  origin:=private.route_source(p_workspace,actor,p_source);
  if origin#>>'{budget,root_id}' is null then return '[]'; end if;
  select l.root_id,l.graph_node into graph_root,graph_node
    from private.route_legs l where l.id=p_source;
  if graph_node is not null then
    select r.graph_plan into plan from private.route_roots r
      join private.durable_jobs j on j.id=r.root_id
      where r.root_id=graph_root and j.workspace_id=p_workspace and j.actor_id=actor;
    if plan is null then return '[]'; end if;
    select value into finish_node from jsonb_array_elements(plan->'tasks')
      where value->>'id'='finish';
    if finish_node is null or not (finish_node->'after' ? graph_node) then return '[]'; end if;
    for dependency in select jsonb_array_elements_text(finish_node->'after') loop
      if dependency=graph_node then continue; end if;
      select l.id into candidate from private.route_legs l
        where l.root_id=graph_root and l.graph_node=dependency;
      if candidate is null then return '[]'; end if;
      item:=private.route_source(p_workspace,actor,candidate);
      if item is null then return '[]'; end if;
      result:=result||jsonb_build_array(jsonb_build_object('id',candidate,'digest',item->>'digest',
        'kind',item->>'kind','excerpt',item->>'excerpt'));
    end loop;
    return result;
  end if;
  for candidate in
    select d.id from private.route_decisions base join private.route_decisions d
      on d.source_id=base.source_id and d.id<>base.id
      join private.route_legs l on l.id=d.id and l.root_id=(origin#>>'{budget,root_id}')::uuid
      join private.durable_jobs j on j.id=d.id and j.actor_id=actor and j.workspace_id=p_workspace
      where base.id=p_source and j.state='succeeded' order by l.revision desc limit 16
  loop
    item:=private.route_source(p_workspace,actor,candidate);
    if item is not null then
      result:=result||jsonb_build_array(jsonb_build_object('id',candidate,'digest',item->>'digest',
        'kind',item->>'kind','excerpt',item->>'excerpt'));
      exit when jsonb_array_length(result)=3;
    end if;
  end loop;
  return result;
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
  branches_ready boolean:=true;
  first_leg uuid;
  node_ready boolean;
  final_node boolean;
  node_state text;
  dependencies_ready boolean;
  dependency_name text;
  dependency_id uuid;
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
      final_node:=node->>'id'='finish';
      leg:=null;
      leg_state:=null;
      select l.id,j.state into leg,leg_state from private.route_legs l
        left join private.durable_jobs j on j.id=l.id and j.workspace_id=p_workspace and j.actor_id=actor
        where l.root_id=p_root and l.graph_node=node->>'id';

      dependencies_ready:=true;
      dependency_id:=p_root;
      if final_node then
        dependencies_ready:=branches_ready;
        dependency_name:=node->'after'->>0;
        select l.id into dependency_id from private.route_legs l
          where l.root_id=p_root and l.graph_node=dependency_name;
        if dependency_id is null or private.route_source(p_workspace,actor,dependency_id) is null then
          dependencies_ready:=false;
        end if;
      elsif jsonb_array_length(node->'after')=1 then
        dependency_name:=node->'after'->>0;
        select l.id into dependency_id from private.route_legs l
          where l.root_id=p_root and l.graph_node=dependency_name;
        if dependency_id is null or private.route_source(p_workspace,actor,dependency_id) is null then
          dependencies_ready:=false;
        end if;
      end if;

      node_ready:=status='bound' and leg is null and dependencies_ready;
      node_state:=case when leg is null then case when node_ready then 'ready' else 'waiting' end
        when private.route_source(p_workspace,actor,leg) is not null then 'released'
        when leg_state='succeeded' then 'unavailable'
        else coalesce(leg_state,'unavailable') end;
      if not final_node then
        branches_ready:=branches_ready and node_state='released';
        if first_leg is null then first_leg:=leg; end if;
      end if;
      nodes:=nodes||jsonb_build_array(node||jsonb_build_object(
        'job_id',leg,'state',node_state,'ready',node_ready,
        'source_id',dependency_id,
        'dependency_node',node->'after'->>0,
        'join_released',final_node and jsonb_array_length(node->'after')>1));
    end loop;
  end if;
  return jsonb_build_object('workspace_id',p_workspace,'actor_id',actor,'id',p_root,
    'state',status,'graph_digest',case when status in ('review','bound') then digest end,'nodes',nodes);
end
$fn$;

commit;
