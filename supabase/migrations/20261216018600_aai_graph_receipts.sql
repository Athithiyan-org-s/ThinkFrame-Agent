-- Keep the existing service-only RPC. Confirm the graph against the
-- validated plan before issuing a receipt with separate node and edge counts.
begin;
create or replace function private.record_dependency_graph_impl(
  p_id uuid, p_workspace uuid, p_actor uuid, p_plan_id uuid, p_nodes jsonb,
  p_edges jsonb, p_topological_order text[]
) returns jsonb
language plpgsql security definer set search_path='' as $graph$
declare
  saved private.aai_structured_plans%rowtype;
  prior private.aai_dependency_graphs%rowtype;
  graph_id uuid;
  node_count integer;
  step jsonb;
  key text;
  parent text;
  expected_edges jsonb := '[]';
  expected_dependencies jsonb := '{}';
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Forbidden' using errcode='42501';
  end if;
  select * into saved from private.aai_structured_plans
    where workspace_id=p_workspace and actor_id=p_actor and plan_id=p_plan_id
      and status='validated' for update;
  if not found then
    raise exception 'Plan unavailable' using errcode='42501';
  end if;
  node_count := jsonb_array_length(saved.steps);
  if node_count not between 1 and 12 or jsonb_typeof(p_nodes) is distinct from 'object'
    or cardinality(p_topological_order) is distinct from node_count
    or array_ndims(p_topological_order) is distinct from 1
    or jsonb_typeof(p_edges) is distinct from 'array' then
    raise exception 'Invalid graph shape' using errcode='22023';
  end if;
  if (select count(*) from jsonb_object_keys(p_nodes)) <> node_count then
    raise exception 'Unexpected node count' using errcode='22023';
  end if;
  -- Plan order and each step's predecessor order define the wire edge list.
  -- Independent nodes may occupy any valid position in the execution order.
  for step in select value from jsonb_array_elements(saved.steps) loop
    key := step->>'id';
    if key is null or expected_dependencies ? key or p_nodes->key is distinct from step
      or array_position(p_topological_order,key) is null
      or jsonb_typeof(step->'depends_on') is distinct from 'array' then
      raise exception 'Invalid graph node' using errcode='22023';
    end if;
    expected_dependencies := expected_dependencies || jsonb_build_object(key,step->'depends_on');
    for parent in select value from jsonb_array_elements_text(step->'depends_on') loop
      if parent is null or array_position(p_topological_order,parent) is null
        or array_position(p_topological_order,parent) >= array_position(p_topological_order,key)
        or expected_edges @> jsonb_build_array(jsonb_build_array(parent,key)) then
        raise exception 'Invalid graph dependency' using errcode='22023';
      end if;
      expected_edges := expected_edges || jsonb_build_array(jsonb_build_array(parent,key));
    end loop;
  end loop;
  if saved.dependencies is distinct from expected_dependencies or p_edges is distinct from expected_edges then
    raise exception 'Graph differs from plan' using errcode='22023';
  end if;
  -- Serialize repeats on the plan. A lost acknowledgement may recover only
  -- the same graph and order. Leave any conflicting historical rows untouched.
  select * into prior from private.aai_dependency_graphs where plan_id=p_plan_id
    order by created_at,id limit 1;
  if found then
    if prior.workspace_id <> p_workspace or prior.actor_id <> p_actor or prior.nodes <> p_nodes
      or prior.edges <> p_edges or prior.topological_order <> p_topological_order
      or exists (select from private.aai_dependency_graphs where plan_id=p_plan_id and id<>prior.id) then
      raise exception 'Graph already recorded' using errcode='23505';
    end if;
    graph_id := prior.id;
  else
    graph_id := gen_random_uuid();
    insert into private.aai_dependency_graphs
      (id, workspace_id, actor_id, plan_id, nodes, edges, topological_order, created_at)
      values (graph_id,p_workspace,p_actor,p_plan_id,p_nodes,p_edges,p_topological_order,statement_timestamp());
  end if;
  return jsonb_build_object(
    'graph_id',graph_id,'plan_id',p_plan_id,'workspace_id',p_workspace,'actor_id',p_actor,
    'node_count',node_count,'edge_count',jsonb_array_length(p_edges),'state','recorded');
end
$graph$;
revoke all on function private.record_dependency_graph_impl(uuid,uuid,uuid,uuid,jsonb,jsonb,text[])
  from public,anon,authenticated;
grant execute on function private.record_dependency_graph_impl(uuid,uuid,uuid,uuid,jsonb,jsonb,text[])
  to service_role;
commit;
