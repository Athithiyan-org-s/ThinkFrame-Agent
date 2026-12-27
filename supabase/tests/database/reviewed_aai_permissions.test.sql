begin;
create extension if not exists pgtap with schema extensions;
select plan(1);

insert into auth.users(id,email,email_confirmed_at,raw_user_meta_data) values
 ('ee300000-0000-4000-8000-000000000001','owner-review@example.test',now(),'{}'),
 ('ee300000-0000-4000-8000-000000000002','foreign-review@example.test',now(),'{}');

do $permissions$
declare
    actor constant uuid := 'ee300000-0000-4000-8000-000000000001';
    other_actor constant uuid := 'ee300000-0000-4000-8000-000000000002';
    target constant uuid := 'ee300000-0000-4000-8000-000000000003';
    change constant text := 'public.change_reviewed_aai_permission(uuid,uuid,integer,text,boolean,timestamptz)';
    workspace uuid;
    receipt jsonb;
    original timestamptz;
    renewed timestamptz;
begin
    if has_function_privilege('anon',change,'execute') or has_function_privilege('service_role',change,'execute')
       or not has_function_privilege('authenticated',change,'execute') then
        raise exception 'Unexpected permission role grants';
    end if;
    select id into strict workspace from public.workspaces where created_by=actor and kind='personal';
    insert into private.objective_intakes(id,workspace_id,actor_id,intake,clarification_ids,version,created_at,expires_at)
    values(target,workspace,actor,'{"instructions":"Count","deliverables":[{"id":"count","operation":{"action":"tool","tool":"text_stats","input":"hello"}}]}',
           '{}',2,now(),now()+interval '1 hour');
    perform set_config('request.jwt.claim.role','authenticated',true);
    perform set_config('request.jwt.claim.sub',other_actor::text,true);
    begin
        perform public.change_reviewed_aai_permission(workspace,target,2,'text_stats',true,null);
        raise exception 'Foreign user granted a tool';
    exception when insufficient_privilege then null; end;
    perform set_config('request.jwt.claim.sub',actor::text,true);
    begin
        perform public.change_reviewed_aai_permission(workspace,target,1,'text_stats',true,null);
        raise exception 'Stale objective granted a tool';
    exception when unique_violation then null; end;
    begin
        perform public.change_reviewed_aai_permission(workspace,target,2,'sha256',true,null);
        raise exception 'Granted a tool outside the objective';
    exception when unique_violation then null; end;
    begin
        perform public.change_reviewed_aai_permission(workspace,target,2,'text_stats',false,null);
        raise exception 'Missing expiry on revoke';
    exception when invalid_parameter_value then null; end;
    receipt := public.change_reviewed_aai_permission(workspace,target,2,'text_stats',true,null);
    original := (receipt->>'expires_at')::timestamptz;
    if original is null or original <= clock_timestamp() or receipt->'enabled' is distinct from 'true'::jsonb
        or receipt->>'capability' is distinct from 'text_stats' then raise exception 'Bad grant receipt'; end if;
    begin
        perform public.change_reviewed_aai_permission(workspace,target,2,'text_stats',true,null);
        raise exception 'Accepted duplicate grant';
    exception when unique_violation then null; end;

    -- Model a concurrent replacement through the standalone workspace settings.
    update private.aai_sandbox_permissions set expires_at=original+interval '1 minute'
        where workspace_id=workspace and capability='text_stats' returning expires_at into strict renewed;
    begin
        perform public.change_reviewed_aai_permission(workspace,target,2,'text_stats',false,original);
        raise exception 'Stale decision revoked renewed permission';
    exception when unique_violation then null; end;
    receipt := public.change_reviewed_aai_permission(workspace,target,2,'text_stats',false,renewed);
    if receipt->'enabled' is distinct from 'false'::jsonb or (receipt->>'expires_at')::timestamptz>clock_timestamp()
       then raise exception 'Bad revocation receipt'; end if;
    begin
        perform public.change_reviewed_aai_permission(workspace,target,2,'text_stats',false,renewed);
        raise exception 'Accepted duplicate revocation';
    exception when unique_violation then null; end;
    perform public.change_reviewed_aai_permission(workspace,target,2,'text_stats',true,null);
    if exists(select from private.aai_execution_requests where workspace_id=workspace) then
        raise exception 'Changing a permission submitted work';
    end if;
end $permissions$;

select pass('Only a current scoped owner review may change the expected grant');
select * from finish();
rollback;
