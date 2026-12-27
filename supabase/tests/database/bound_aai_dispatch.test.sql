begin;
create extension if not exists pgtap with schema extensions;
select plan(1);
insert into auth.users(id,email,email_confirmed_at,raw_user_meta_data) values
 ('ec300000-0000-4000-8000-000000000011','bound-run@example.test',now(),'{}');

do $bound$
declare
    actor constant uuid := 'ec300000-0000-4000-8000-000000000011';
    worker uuid := gen_random_uuid();
    target uuid := gen_random_uuid();
    workspace uuid;
    plan_key uuid := gen_random_uuid();
    token uuid := gen_random_uuid();
    invocation uuid := gen_random_uuid();
    job_key uuid;
    ack jsonb;
    sample constant jsonb := '{"cpu_count":2,"ram_free_mb":512,"sandbox_ready":true}';
    args constant jsonb := '{"required":true,"operation":{"action":"tool","tool":"text_stats","input":"hello"}}';
    input_hash constant text := encode(sha256(convert_to('hello','UTF8')),'hex');
begin
    select id into strict workspace from public.workspaces where created_by=actor and kind='personal';
    insert into private.objective_intakes(id,workspace_id,actor_id,intake,clarification_ids,version,created_at,expires_at)
    values (target,workspace,actor,jsonb_build_object('instructions','Count the words','deadline',now()+interval '30 minutes',
        'deliverables',jsonb_build_array(args || '{"id":"count"}')),'{}',2,now(),now()+interval '1 hour');
    insert into private.aai_sandbox_permissions(workspace_id,capability,granted_by,expires_at)
    values (workspace,'text_stats',actor,now()+interval '1 hour');
    perform set_config('request.jwt.claim.sub',actor::text,true);
    perform set_config('request.jwt.claim.role','authenticated',true);
    perform public.submit_reviewed_aai_execution(target,workspace,target,2,'{}');
    perform set_config('request.jwt.claim.role','service_role',true);
    perform public.aai_capacity_tick(worker,worker,sample,false);
    perform public.dispatch_aai_execution_requests(1);
    job_key := (public.aai_capacity_tick(worker,worker,sample,true)->>'id')::uuid;
    insert into private.aai_structured_plans(workspace_id,actor_id,objective_id,plan_id,steps,dependencies,status,intent_complexity)
    values (workspace,actor,target,plan_key,jsonb_build_array(jsonb_build_object(
        'id','count','capability','text_stats','executable',true,'source','rust','arguments',args,
        'depends_on','[]'::jsonb,'estimated_tokens',0,'estimated_vram_mb',0)),'{"count":[]}','validated','simple');
    insert into private.aai_plan_validations(workspace_id,actor_id,plan_id,valid)
    values (workspace,actor,plan_key,true);
    insert into private.aai_plan_revisions(workspace_id,actor_id,plan_id,revision_number,steps,dependencies,changed_by,change_reason)
    select workspace,actor,plan_key,1,steps,dependencies,'planner','Initial plan'
      from private.aai_structured_plans where plan_id=plan_key;
    insert into private.aai_root_budgets(workspace_id,actor_id,plan_id,budget_id)
    values (workspace,actor,plan_key,gen_random_uuid());
    insert into private.aai_agent_identities(workspace_id,actor_id,plan_id,agent_id,role,capabilities,assigned_steps)
    values (workspace,actor,plan_key,'agent','text_stats','{text_stats}','{count}');
    perform public.bind_aai_attempt(job_key,worker,1,plan_key,1);
    perform public.manage_aai_capability_fence(job_key,worker,1,plan_key,'capability:text_stats',token,true);
    begin
        perform public.begin_aai_sandbox_dispatch(job_key,worker,1,plan_key,'count',invocation,'text_stats',repeat('0',64));
        raise exception 'Accepted changed input';
    exception when insufficient_privilege then
        if sqlerrm <> 'Tool scope changed' then raise; end if;
    end;
    begin
        update private.aai_live_workers set observed_at=clock_timestamp()-interval '1 minute' where worker_id=worker;
        perform public.begin_aai_sandbox_dispatch(job_key,worker,1,plan_key,'count',invocation,'text_stats',input_hash);
        raise exception 'Accepted stale capacity';
    exception when unique_violation then
        if sqlerrm <> 'No current dispatch slot' then raise; end if;
    end;
    begin
        update private.aai_sandbox_permissions set expires_at=expires_at+interval '1 minute'
          where workspace_id=workspace and capability='text_stats';
        if public.read_claimed_aai_objective(job_key,worker,1)->'admitted_tools' is distinct from '[]'::jsonb
        then raise exception 'Renewed permission entered an existing run'; end if;
        perform public.begin_aai_sandbox_dispatch(job_key,worker,1,plan_key,'count',invocation,'text_stats',input_hash);
        raise exception 'Dispatch accepted a different permission';
    exception when insufficient_privilege then
        if sqlerrm <> 'Queue permission changed' then raise; end if;
    end;
    if exists(select from private.durable_jobs where id=job_key and effect_started_at is not null)
       or exists(select from private.aai_sandbox_dispatches where job_id=job_key)
    then raise exception 'Rejected attempt consumed dispatch'; end if;
    ack := public.begin_aai_sandbox_dispatch(job_key,worker,1,plan_key,'count',invocation,'text_stats',input_hash);
    if ack->>'invocation' is distinct from invocation::text then raise exception 'Missing dispatch'; end if;
    begin
        perform public.record_execution_step(gen_random_uuid(),workspace,actor,plan_key,'count','agent',
            'text_stats','{}','completed',null,null,'{"words":99}',null,0,0,1,0);
        raise exception 'Accepted changed arguments';
    exception when insufficient_privilege then
        if sqlerrm <> 'Sandbox receipt scope changed' then raise; end if;
    end;
    ack := public.record_execution_step(gen_random_uuid(),workspace,actor,plan_key,'count','agent',
        'text_stats',args,'completed',null,null,'{"words":1}',null,0,0,1,0);
    if ack#>>'{artifact,status}' is distinct from 'draft' or not exists (
        select from private.aai_bound_steps s
        join private.aai_sandbox_dispatches d on d.outcome_id=s.receipt and d.invocation_id=invocation
        join private.aai_deliverable_artifacts a on a.id=s.artifact
        where s.plan_id=plan_key and s.step_id='count' and s.receipt::text=ack->>'step_id'
          and a.id::text=ack#>>'{artifact,artifact_id}' and a.content->'result'='{"words":1}'::jsonb
    ) then raise exception 'Outcome and draft not connected'; end if;
    begin
        perform public.record_execution_step(gen_random_uuid(),workspace,actor,plan_key,'count','agent',
            'text_stats',args,'completed',null,null,'{"words":1}',null,0,0,1,0);
        raise exception 'Accepted duplicate outcome';
    exception when insufficient_privilege then
        if sqlerrm <> 'Step no longer writable' then raise; end if;
    end;
    perform set_config('request.jwt.claim.role','authenticated',true);
    ack := public.objective_tool_review(workspace,target,2);
    if ack#>>'{activity,plan_id}' is distinct from plan_key::text
       or ack#>'{request,dispatch_slots,count}' is distinct from '{"occupied":1,"limit":1}'::jsonb
       or ack#>>'{activity,steps,0,status}' is distinct from 'completed'
       or ack#>>'{timeline,0,outcome}' is distinct from 'completed'
       or ack->>'recorded_steps' is distinct from '1'
       or ack->>'dispatch_markers' is distinct from '1'
    then raise exception 'Review lost bound outcome'; end if;
end;
$bound$;
select pass('Bound AAI dispatch requires current capacity and atomically records one draft');
select * from finish();
rollback;
