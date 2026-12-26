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
    update private.objective_intakes set version=3 where id=target;
    if public.read_claimed_aai_objective((job->>'id')::uuid,worker,1) is not null
    then raise exception 'Worker followed a revision after claim'; end if;
end;
$reviewed$;

select pass('Reviewed AAI execution remains bound through dispatch and claim');
select * from finish();
rollback;
