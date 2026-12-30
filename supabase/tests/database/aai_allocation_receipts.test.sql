begin;
create extension if not exists pgtap with schema extensions;
select plan(1);
insert into auth.users(id,email,email_confirmed_at,raw_user_meta_data) values
 ('ec300000-0000-4000-8000-000000000013','allocations@example.test',now(),'{}');

do $test$
declare
  actor constant uuid := 'ec300000-0000-4000-8000-000000000013';
  workspace uuid;
  plan_key uuid := gen_random_uuid();
  budget_key uuid := gen_random_uuid();
  agent text := 'agent_'||left(plan_key::text,8)||'_0';
  second_agent text := 'agent_'||left(plan_key::text,8)||'_1';
  nodes constant jsonb := '{
    "a":{"id":"a","depends_on":[],"source":"local","executable":true,"capability":"text","estimated_tokens":3,"estimated_vram_mb":7},
    "b":{"id":"b","depends_on":["a"],"source":"local","executable":true,"capability":"text","estimated_tokens":2,"estimated_vram_mb":6},
    "c":{"id":"c","depends_on":[],"source":"unavailable","executable":false,"capability":null,"estimated_tokens":0,"estimated_vram_mb":0}}';
  ack jsonb;
  bad record;
begin
  select id into strict workspace from public.workspaces where created_by=actor and kind='personal';
  perform set_config('request.jwt.claim.role','service_role',true);
  perform public.record_structured_plan(gen_random_uuid(),workspace,actor,gen_random_uuid(),plan_key,
    jsonb_build_array(nodes->'a',nodes->'b',nodes->'c'),'{"a":[],"b":["a"],"c":[]}',
    9,8,'validated','moderate','{text}',3,9,8,1,'Allocation test');
  begin
    perform public.record_root_budget(gen_random_uuid(),workspace,actor,plan_key,budget_key,9,8,5,7,4,1);
    raise exception 'Missing graph accepted';
  exception when insufficient_privilege then null;
  end;
  perform public.record_dependency_graph(gen_random_uuid(),workspace,actor,plan_key,nodes,'[["a","b"]]','{a,b,c}');
  begin
    perform public.record_agent_identity(gen_random_uuid(),workspace,actor,plan_key,agent,'text','{text}','{a,b}',5,7);
    raise exception 'Missing budget accepted';
  exception when insufficient_privilege then null;
  end;
  for bad in select * from (values (4,7,5,1),(5,6,4,2),(5,7,-1,1),(5,7,4,null),(10,7,-1,1)) t(tok,mem,rt,rm) loop
    begin
      perform public.record_root_budget(gen_random_uuid(),workspace,actor,plan_key,budget_key,9,8,bad.tok,bad.mem,bad.rt,bad.rm);
      raise exception 'Incorrect allocation accepted';
    exception when invalid_parameter_value then null;
    end;
  end loop;
  ack := public.record_root_budget(gen_random_uuid(),workspace,actor,plan_key,budget_key,9,8,5,7,4,1);
  if not (ack @> jsonb_build_object('budget_key',budget_key,'workspace_id',workspace,'actor_id',actor,
      'plan_id',plan_key,'allocated_tokens',5,'allocated_vram_mb',7,'shared_reserve_tokens',4,'shared_reserve_vram_mb',1))
    or ack is distinct from public.record_root_budget(gen_random_uuid(),workspace,actor,plan_key,budget_key,9,8,5,7,4,1)
    then raise exception 'Budget receipt mismatch'; end if;
  begin
    perform public.record_root_budget(gen_random_uuid(),workspace,actor,plan_key,gen_random_uuid(),9,8,5,7,4,1);
    raise exception 'Different budget key accepted';
  exception when unique_violation then null;
  end;
  begin
    perform public.record_root_budget(gen_random_uuid(),workspace,gen_random_uuid(),plan_key,budget_key,9,8,5,7,4,1);
    raise exception 'Foreign actor accepted';
  exception when insufficient_privilege then null;
  end;
  for bad in select * from (values
      ('{a,a}'::text[],3,7), ('{a,c}',3,7), ('{b,x}',2,6), ('{a,b}',3,7),
      ('{a,b}',5,13), ('{}',0,0), (null,0,0), ('{a,NULL}',3,7)) t(steps,tok,mem) loop
    begin
      perform public.record_agent_identity(gen_random_uuid(),workspace,actor,plan_key,agent,'text','{text}',bad.steps,bad.tok,bad.mem);
      raise exception 'Invalid assignment accepted';
    exception when invalid_parameter_value then null;
    end;
  end loop;
  ack := public.record_agent_identity(gen_random_uuid(),workspace,actor,plan_key,agent,'text','{text}','{a,b}',5,7);
  if not (ack @> jsonb_build_object('assigned_steps',array['a','b'],'budget_tokens',5,'budget_vram_mb',7,
    'actor_id',actor,'workspace_id',workspace,'agent_id',agent,'capabilities',array['text']))
    or ack is distinct from public.record_agent_identity(gen_random_uuid(),workspace,actor,plan_key,agent,'text','{text}','{a,b}',5,7)
    then raise exception 'Agent receipt mismatch'; end if;
  begin
    perform public.record_agent_identity(gen_random_uuid(),workspace,actor,plan_key,second_agent,'text','{text}','{a}',3,7);
    raise exception 'Overlapping assignment accepted';
  exception when unique_violation then null;
  end;
  begin
    perform public.record_agent_identity(gen_random_uuid(),workspace,actor,plan_key,agent,'text','{text}','{b}',2,6);
    raise exception 'Changed assignment accepted';
  exception when unique_violation then null;
  end;
  perform set_config('request.jwt.claim.role','authenticated',true);
  begin
    perform public.record_agent_identity(gen_random_uuid(),workspace,actor,plan_key,agent,'text','{text}','{a,b}',5,7);
    raise exception 'Unprivileged assignment accepted';
  exception when insufficient_privilege then null;
  end;
  if (select count(*) from private.aai_agent_identities where plan_id=plan_key) <> 1
    or (select count(*) from private.aai_root_budgets where plan_id=plan_key) <> 1 then
    raise exception 'Unexpected allocation writes';
  end if;
end
$test$;
select pass('Scoped allocations recover identical receipts and reject conflicting writes');
select * from finish();
rollback;
