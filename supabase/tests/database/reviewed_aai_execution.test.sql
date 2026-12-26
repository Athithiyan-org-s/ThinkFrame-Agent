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
    select item,workspace,actor,'{"instructions":"Count the words"}','{}',2,now(),now()+interval '1 hour'
    from unnest(array[stale,target]) item;
    perform set_config('request.jwt.claim.sub',actor::text,true);
    perform set_config('request.jwt.claim.role','authenticated',true);
    begin
        perform public.submit_reviewed_aai_execution(target,workspace,target,1,'{}');
        raise exception 'Accepted a superseded revision';
    exception when unique_violation then null;
    end;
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
    values (workspace,actor,target,plan_key,'[{"capability":"text_stats"}]','validated','simple');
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
    update private.objective_intakes set version=3 where id=target;
    if public.manage_aai_capability_fence(job_key,worker,2,plan_key,resource,next_token,false)->>'state'
        is distinct from 'released' then raise exception 'Cleanup denied after revision change'; end if;
    if public.read_claimed_aai_objective(job_key,worker,2) is not null
    then raise exception 'Worker followed a revision after claim'; end if;
end;
$reviewed$;

select pass('Reviewed AAI execution remains bound through dispatch and claim');
select * from finish();
rollback;
