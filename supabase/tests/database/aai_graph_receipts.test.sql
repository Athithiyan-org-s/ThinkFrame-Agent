begin;
create extension if not exists pgtap with schema extensions;
select plan(1);
insert into auth.users(id,email,email_confirmed_at,raw_user_meta_data) values
 ('ec300000-0000-4000-8000-000000000012','graph-receipts@example.test',now(),'{}');

do $test$
declare
  actor constant uuid := 'ec300000-0000-4000-8000-000000000012';
  workspace uuid;
  plan_key uuid := gen_random_uuid();
  node_map constant jsonb := '{"a":{"id":"a","depends_on":[]},"b":{"id":"b","depends_on":[]},
                           "join":{"id":"join","depends_on":["a","b"]}}';
  edges constant jsonb := '[["a","join"],["b","join"]]';
  ordering constant text[] := '{b,a,join}';
  ack jsonb;
  bad record;
begin
  select id into strict workspace from public.workspaces where created_by=actor and kind='personal';
  perform set_config('request.jwt.claim.role','service_role',true);
  perform public.record_structured_plan(gen_random_uuid(),workspace,actor,gen_random_uuid(),plan_key,
    jsonb_build_array(node_map->'a',node_map->'b',node_map->'join'),'{"a":[],"b":[],"join":["a","b"]}',
    0,0,'validated','complex','{}',3,0,0,1,'Graph test');
  ack := public.record_dependency_graph(gen_random_uuid(),workspace,actor,plan_key,node_map,edges,ordering);
  if not (ack @> jsonb_build_object('state','recorded','plan_id',plan_key,'actor_id',actor,
     'workspace_id',workspace,'node_count',3,'edge_count',2))
    or not exists (select from private.aai_dependency_graphs g where g.id=(ack->>'graph_id')::uuid
      and plan_id=plan_key and g.nodes=node_map and topological_order=ordering) then
    raise exception 'Incorrect graph receipt';
  end if;
  if public.record_dependency_graph(gen_random_uuid(),workspace,actor,plan_key,node_map,edges,ordering)
     is distinct from ack then
    raise exception 'Lost acknowledgement created another graph';
  end if;
  begin
    perform public.record_dependency_graph(gen_random_uuid(),workspace,actor,plan_key,node_map,edges,'{a,b,join}');
    raise exception 'Changed order replaced the recorded graph';
  exception when unique_violation then null;
  end;
  for bad in select * from (values
    (node_map - 'a', edges, ordering),
    (node_map || '{"extra":{}}', edges, ordering),
    (jsonb_set(node_map,'{a,id}','"b"'), edges, ordering),
    (node_map,edges - 1,ordering),
    (node_map,edges || '[["b","join"]]',ordering),
    (node_map,edges,'{a,join,b}'),
    (node_map,edges,'{a,a,join}'),
    (node_map,edges,null)
  ) as cases(n,e,t) loop
    begin
      perform public.record_dependency_graph(gen_random_uuid(),workspace,actor,plan_key,bad.n,bad.e,bad.t);
      raise exception 'Changed graph accepted';
    exception when invalid_parameter_value then null;
    end;
  end loop;
  begin
    perform public.record_dependency_graph(gen_random_uuid(),workspace,gen_random_uuid(),plan_key,node_map,edges,ordering);
    raise exception 'Foreign plan accepted';
  exception when insufficient_privilege then null;
  end;
  if (select count(*) from private.aai_dependency_graphs where plan_id=plan_key) <> 1 then
    raise exception 'Unexpected graph writes';
  end if;
  plan_key := gen_random_uuid();
  perform public.record_structured_plan(gen_random_uuid(),workspace,actor,gen_random_uuid(),plan_key,
    jsonb_build_array(node_map->'a'),'{"a":[]}',0,0,'validated','simple','{}',1,0,0,1,'Single step');
  ack := public.record_dependency_graph(gen_random_uuid(),workspace,actor,plan_key,
    jsonb_build_object('a',node_map->'a'),'[]','{a}');
  if not (ack @> '{"node_count":1,"edge_count":0}') then
    raise exception 'A single step with no dependencies must count as one node';
  end if;
  perform set_config('request.jwt.claim.role','authenticated',true);
  begin
    perform public.record_dependency_graph(gen_random_uuid(),workspace,actor,plan_key,node_map,edges,ordering);
    raise exception 'User recorded a graph';
  exception when insufficient_privilege then null;
  end;
  if (select count(*) from private.aai_dependency_graphs where plan_id=plan_key) <> 1 then
    raise exception 'Unexpected graph writes';
  end if;
end
$test$;
select pass('Graph receipts bind the validated plan, actor scope, node count, edges and order');
select * from finish();
rollback;
