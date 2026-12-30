begin;
create extension if not exists pgtap with schema extensions;
select plan(1);

-- All rows are transaction-local. Use the personal workspace created by the
-- signup trigger and the real queue functions, including host admission.
insert into auth.users(id,email,email_confirmed_at,raw_user_meta_data) values
 ('ec300000-0000-4000-8000-000000000001','reviewed-run@example.test',now(),'{}');

do $reviewed$
declare
    actor constant uuid := 'ec300000-0000-4000-8000-000000000001';
    worker constant uuid := 'ec300000-0000-4000-8000-000000000002';
    target constant uuid := 'ec300000-0000-4000-8000-000000000003';
    stale constant uuid := 'ec300000-0000-4000-8000-000000000004';
    workspace uuid;
    plan_key uuid := gen_random_uuid();
    first_token uuid := gen_random_uuid();
    next_token uuid := gen_random_uuid();
    job_key uuid;
    draft uuid;
    published uuid;
    binding jsonb;
    content jsonb;
    results jsonb;
    resource constant text := 'capability:text_stats';
    receipt jsonb;
    job jsonb;
    sample constant jsonb := '{"cpu_count":2,"ram_free_mb":512,"sandbox_ready":true}';
begin
    if has_function_privilege('authenticated','public.read_claimed_aai_objective(uuid,uuid,bigint)','execute')
       or has_function_privilege('authenticated','public.submit_aai_execution_request(uuid,uuid,uuid,jsonb)','execute')
       or has_function_privilege('service_role','public.read_objective_for_worker(uuid,uuid,uuid)','execute')
       or not has_function_privilege('authenticated','public.submit_reviewed_aai_execution(uuid,uuid,uuid,integer,jsonb)','execute')
       or not has_function_privilege('service_role','public.read_claimed_aai_objective(uuid,uuid,bigint)','execute')
    then raise exception 'Unexpected AAI role grants'; end if;

    select id into strict workspace from public.workspaces where created_by=actor and kind='personal';
    insert into private.objective_intakes(id,workspace_id,actor_id,intake,clarification_ids,version,created_at,expires_at)
    select item,workspace,actor,jsonb_build_object('instructions','Count the words','deadline',now()+interval '30 minutes',
        'deliverables','[{"id":"count","required":true,"operation":{"action":"tool","tool":"text_stats","input":"hello"}}]'::jsonb),'{}',2,now(),now()+interval '1 hour'
    from unnest(array[stale,target]) item;
    perform set_config('request.jwt.claim.sub',actor::text,true);
    perform set_config('request.jwt.claim.role','authenticated',true);
    begin
        perform public.submit_reviewed_aai_execution(target,workspace,target,1,'{}');
        raise exception 'Accepted a superseded revision';
    exception when unique_violation then null;
    end;
    begin
        perform public.submit_reviewed_aai_execution(target,workspace,target,2,'{}');
        raise exception 'Accepted tool without permission';
    exception when unique_violation then
        if sqlerrm <> 'Required permission unavailable' then raise; end if;
    end;
    insert into private.aai_sandbox_permissions(workspace_id,capability,granted_by,expires_at)
    values (workspace,'text_stats',actor,now()+interval '1 hour');
    perform public.submit_reviewed_aai_execution(stale,workspace,stale,2,'{}');
    update private.objective_intakes set version=3 where id=stale;
    perform set_config('request.jwt.claim.role','service_role',true);
    perform public.aai_capacity_tick(worker,worker,sample,false);
    perform public.dispatch_aai_execution_requests(2);
    if not exists (select 1 from private.aai_execution_requests where id=stale and status='failed' and job_id is null)
    then raise exception 'Stale request entered queue'; end if;
    perform set_config('request.jwt.claim.role','authenticated',true);
    receipt := public.submit_reviewed_aai_execution(target,workspace,target,2,'{}');
    if (receipt->>'objective_version') is distinct from '2'
       or receipt is distinct from public.submit_reviewed_aai_execution(target,workspace,target,2,'{}')
    then raise exception 'Invalid request or replay'; end if;

    perform set_config('request.jwt.claim.role','service_role',true);
    perform public.dispatch_aai_execution_requests(2);
    job := public.aai_capacity_tick(worker,worker,sample,true);
    if job->>'resource_id' is distinct from target::text
       or public.read_claimed_aai_objective((job->>'id')::uuid,worker,1)->>'version' is distinct from '2'
       or public.read_claimed_aai_objective((job->>'id')::uuid,actor,1) is not null
       or public.read_claimed_aai_objective((job->>'id')::uuid,worker,2) is not null
    then raise exception 'Invalid job binding'; end if;
    if has_function_privilege('authenticated',
        'public.manage_aai_capability_fence(uuid,uuid,bigint,uuid,text,uuid,boolean)','execute')
       or has_function_privilege('service_role',
        'public.release_execution_fence(uuid,uuid,uuid,text,uuid)','execute')
    then raise exception 'Unscoped fence access'; end if;
    job_key := (job->>'id')::uuid;
    insert into private.aai_structured_plans(workspace_id,actor_id,objective_id,plan_id,steps,status,intent_complexity)
    values (workspace,actor,target,plan_key,'[{"id":"count","capability":"text_stats"}]','validated','simple');
    begin
        perform public.manage_aai_capability_fence(job_key,worker,1,plan_key,resource,first_token,true);
        raise exception 'Acquired without validation';
    exception when insufficient_privilege then null;
    end;
    insert into private.aai_plan_validations(workspace_id,actor_id,plan_id,valid)
    values (workspace,actor,plan_key,true);
    begin
        perform public.manage_aai_capability_fence(job_key,worker,1,plan_key,'capability:other',first_token,true);
        raise exception 'Acquired an undeclared capability';
    exception when insufficient_privilege then null;
    end;
    insert into private.aai_execution_fences(workspace_id,actor_id,resource_id,execution_id)
    values (workspace,actor,resource,target);
    if public.manage_aai_capability_fence(job_key,worker,1,plan_key,resource,first_token,true)->>'state'
        is distinct from 'busy' then raise exception 'Displaced a recent legacy reservation'; end if;
    update private.aai_execution_fences set acquired_at=now()-interval '2 minutes'
    where execution_id=target and resource_id=resource;
    receipt := public.manage_aai_capability_fence(job_key,worker,1,plan_key,resource,first_token,true);
    if receipt->>'state' is distinct from 'acquired' or receipt->>'fence_id' is distinct from first_token::text
    then raise exception 'Missing reservation'; end if;
    -- A heartbeat protects ownership beyond the original timeout.
    update private.aai_execution_fences set acquired_at=now()-interval '2 minutes' where id=first_token;
    if public.manage_aai_capability_fence(job_key,worker,1,plan_key,resource,next_token,true)->>'state'
        is distinct from 'busy' then raise exception 'Displaced a live reservation'; end if;
    update private.durable_jobs set fence=2 where id=job_key;
    begin
        perform public.manage_aai_capability_fence(job_key,worker,1,plan_key,resource,next_token,true);
        raise exception 'Stale attempt reacquired a reservation';
    exception when insufficient_privilege then null;
    end;
    receipt := public.manage_aai_capability_fence(job_key,worker,2,plan_key,resource,next_token,true);
    if receipt->>'fence_id' is distinct from next_token::text then raise exception 'Stale reservation blocked recovery'; end if;
    if public.manage_aai_capability_fence(job_key,worker,1,plan_key,resource,first_token,false)->>'state'
        is distinct from 'absent' then raise exception 'Late release evicted new owner'; end if;
    -- Evidence must match the live reservation and reviewed plan.
    binding := jsonb_build_object('claim', jsonb_build_object('p_id',job_key,'p_worker',worker,'p_fence',2));
    receipt := public.record_execution_step(gen_random_uuid(),workspace,actor,plan_key,'count','agent',
        'text_stats','{}','completed',null,null,'{"words":1}',null,0,0,1,0);
    binding := binding || jsonb_build_object('execution_step_id',receipt->>'step_id');
    content := '{"result":{"words":1},"objective_version":2,"step_id":"count","required":true,"success":true,"step_status":"completed"}';
    begin
        perform public.record_deliverable_artifact(workspace,actor,plan_key,target,'count','count',
            'intermediate','Count',content,1,null,jsonb_set(binding,'{claim,p_fence}','1'));
        raise exception 'Accepted evidence from a stale worker';
    exception when insufficient_privilege then null;
    end;
    begin
        perform public.record_deliverable_artifact(workspace,actor,plan_key,target,'count','count',
            'intermediate','Count',content-'objective_version',1,null,binding);
        raise exception 'Accepted unbound evidence';
    exception when insufficient_privilege then null;
    end;
    begin
        perform public.record_deliverable_artifact(workspace,actor,plan_key,target,'count','count',
            'intermediate','Count',content || '{"required":false}',1,null,binding);
        raise exception 'Changed required step to optional';
    exception when invalid_parameter_value then null;
    end;
    begin
        perform public.record_deliverable_artifact(workspace,actor,plan_key,target,'count','count',
            'intermediate','Count',content || '{"result":{"words":99}}',1,null,binding);
        raise exception 'Accepted a result that disagrees with the execution receipt';
    exception when invalid_parameter_value then null;
    end;
    receipt := public.record_deliverable_artifact(workspace,actor,plan_key,target,'count','count',
        'intermediate','Count',content,1,null,binding);
    published := (receipt->>'artifact_id')::uuid;
    content := jsonb_build_object('objective_version',2,'plan_id',plan_key,'objective_id',target,
        'steps_total',1,'steps_succeeded',1,'step_artifacts_saved',true,'execution_complete',true,
        'deliverable_outcomes',jsonb_build_array(jsonb_build_object('deliverable_id','count','required',true,
            'success',true,'step_status','completed','artifact_id',published,'digest',receipt->>'content_digest')));
    binding := binding-'execution_step_id';
    begin
        perform public.record_deliverable_artifact(workspace,actor,plan_key,target,null,null,
            'final','Summary',jsonb_set(content,'{deliverable_outcomes,0,digest}','"wrong"'),1,null,binding);
        raise exception 'Accepted a synthesis with an unrelated digest';
    exception when invalid_parameter_value then null;
    end;
    receipt := public.record_deliverable_artifact(workspace,actor,plan_key,target,null,null,
        'final','Summary',content,1,null,binding);
    draft := (receipt->>'artifact_id')::uuid;
    perform set_config('request.jwt.claim.role','authenticated',true);
    results := public.read_deliverable_artifacts(workspace,target,50);
    if jsonb_array_length(results) is distinct from 2 or results::text like '%provenance%'
       or public.publish_deliverable_artifact(workspace,published)->>'outcome' is distinct from 'PUBLISHED'
    then raise exception 'Invalid current results'; end if;
    update private.objective_intakes set version=3 where id=target;
    if public.publish_deliverable_artifact(workspace,draft)->>'outcome' is distinct from 'STALE_REVISION'
       or public.publish_deliverable_artifact(workspace,published)->>'outcome' is distinct from 'ALREADY_PUBLISHED'
    then raise exception 'Invalid historical publication'; end if;
    update private.objective_intakes set cancelled_at=clock_timestamp() where id=target;
    begin
        perform public.read_deliverable_artifacts(workspace,target,50);
        raise exception 'Read cancelled objective results';
    exception when insufficient_privilege then null;
    end;
    begin
        perform public.publish_deliverable_artifact(workspace,published);
        raise exception 'Replayed receipt after cancellation';
    exception when insufficient_privilege then null;
    end;
    update private.objective_intakes set cancelled_at=null where id=target;
    perform set_config('request.jwt.claim.role','service_role',true);
    if public.manage_aai_capability_fence(job_key,worker,2,plan_key,resource,next_token,false)->>'state'
        is distinct from 'released' then raise exception 'Cleanup denied after revision change'; end if;
    if public.read_claimed_aai_objective(job_key,worker,2) is not null
    then raise exception 'Worker followed a revision after claim'; end if;
end;
$reviewed$;

select pass('Reviewed AAI execution remains bound through dispatch and claim');
select * from finish();
rollback;
