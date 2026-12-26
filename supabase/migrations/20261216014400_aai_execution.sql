-- AAI Execution tables for AAI-05/06/07.
-- Advisory only; PostgreSQL admission remains authoritative.
begin;

-- Execution steps with results and metrics.
create table if not exists private.aai_execution_steps (
    id uuid primary key default gen_random_uuid(),
    workspace_id uuid not null,
    actor_id uuid not null,
    plan_id uuid not null,
    step_id text not null,
    agent_id text not null,
    capability text not null,
    arguments jsonb not null default '{}'::jsonb,
    status text not null check (status in ('pending','running','completed','failed','cancelled','skipped')) default 'pending',
    started_at timestamptz,
    completed_at timestamptz,
    result jsonb,
    error text,
    tokens_used integer not null default 0,
    vram_used_mb integer not null default 0,
    execution_time_ms integer not null default 0,
    retry_count integer not null default 0,
    created_at timestamptz not null default statement_timestamp()
);

alter table private.aai_execution_steps
    add constraint aai_execution_steps_workspace_fkey foreign key (workspace_id) references private.workspaces(id);

create index if not exists aai_execution_steps_plan_idx on private.aai_execution_steps(plan_id, step_id);
create index if not exists aai_execution_steps_workspace_idx on private.aai_execution_steps(workspace_id, actor_id, created_at desc);

alter table private.aai_execution_steps enable row level security;
create policy aai_execution_steps_owner_policy on private.aai_execution_steps
    for all to authenticated using (actor_id = auth.uid());

-- Delegations for bounded delegation and fan-in.
create table if not exists private.aai_delegations (
    id uuid primary key default gen_random_uuid(),
    workspace_id uuid not null,
    actor_id uuid not null,
    plan_id uuid not null,
    delegation_id text not null,
    parent_step_id text not null,
    child_steps text[] not null default '{}',
    delegation_type text not null check (delegation_type in ('parallel','sequential','conditional','synthesis')),
    condition text,
    status text not null check (status in ('pending','running','completed','failed','cancelled')) default 'pending',
    aggregated_result jsonb,
    created_at timestamptz not null default statement_timestamp(),
    completed_at timestamptz
);

alter table private.aai_delegations
    add constraint aai_delegations_workspace_fkey foreign key (workspace_id) references private.workspaces(id);

create index if not exists aai_delegations_plan_idx on private.aai_delegations(plan_id, parent_step_id);

alter table private.aai_delegations enable row level security;
create policy aai_delegations_owner_policy on private.aai_delegations
    for all to authenticated using (actor_id = auth.uid());

-- Fan-in results for delegation aggregation.
create table if not exists private.aai_fan_in_results (
    id uuid primary key default gen_random_uuid(),
    workspace_id uuid not null,
    actor_id uuid not null,
    delegation_id uuid not null references private.aai_delegations(id) on delete cascade,
    child_results jsonb not null default '[]'::jsonb,
    aggregated_result jsonb,
    success boolean not null default false,
    created_at timestamptz not null default statement_timestamp()
);

alter table private.aai_fan_in_results
    add constraint aai_fan_in_results_workspace_fkey foreign key (workspace_id) references private.workspaces(id);

create index if not exists aai_fan_in_results_delegation_idx on private.aai_fan_in_results(delegation_id);

alter table private.aai_fan_in_results enable row level security;
create policy aai_fan_in_results_owner_policy on private.aai_fan_in_results
    for all to authenticated using (actor_id = auth.uid());

-- Replan triggers for observe/evaluate/replan.
create table if not exists private.aai_replan_triggers (
    id uuid primary key default gen_random_uuid(),
    workspace_id uuid not null,
    actor_id uuid not null,
    plan_id uuid not null,
    trigger_type text not null check (trigger_type in ('failure','timeout','budget_exceeded','cancellation','recovery')),
    failed_step_id text,
    reason text not null,
    context jsonb not null default '{}'::jsonb,
    triggered_at timestamptz not null default statement_timestamp(),
    resolved_at timestamptz,
    resolution jsonb
);

alter table private.aai_replan_triggers
    add constraint aai_replan_triggers_workspace_fkey foreign key (workspace_id) references private.workspaces(id);

create index if not exists aai_replan_triggers_plan_idx on private.aai_replan_triggers(plan_id, triggered_at desc);

alter table private.aai_replan_triggers enable row level security;
create policy aai_replan_triggers_owner_policy on private.aai_replan_triggers
    for all to authenticated using (actor_id = auth.uid());

-- Execution fences for resource isolation.
create table if not exists private.aai_execution_fences (
    id uuid primary key default gen_random_uuid(),
    workspace_id uuid not null,
    actor_id uuid not null,
    resource_id text not null,
    execution_id uuid not null,
    acquired_at timestamptz not null default statement_timestamp(),
    timeout_seconds integer not null default 30,
    released_at timestamptz,
    unique (workspace_id, resource_id)
);

alter table private.aai_execution_fences
    add constraint aai_execution_fences_workspace_fkey foreign key (workspace_id) references private.workspaces(id);

create index if not exists aai_execution_fences_resource_idx on private.aai_execution_fences(resource_id, execution_id);

alter table private.aai_execution_fences enable row level security;
create policy aai_execution_fences_owner_policy on private.aai_execution_fences
    for all to authenticated using (actor_id = auth.uid());

-- Redis dispatch coordination.
create table if not exists private.aai_redis_dispatch (
    id uuid primary key default gen_random_uuid(),
    workspace_id uuid not null,
    actor_id uuid not null,
    queue_name text not null,
    channel_name text not null,
    task_payload jsonb not null default '{}'::jsonb,
    status text not null check (status in ('queued','dispatched','processing','completed','failed')) default 'queued',
    dispatched_at timestamptz,
    completed_at timestamptz,
    created_at timestamptz not null default statement_timestamp()
);

alter table private.aai_redis_dispatch
    add constraint aai_redis_dispatch_workspace_fkey foreign key (workspace_id) references private.workspaces(id);

create index if not exists aai_redis_dispatch_queue_idx on private.aai_redis_dispatch(queue_name, status);
create index if not exists aai_redis_dispatch_workspace_idx on private.aai_redis_dispatch(workspace_id, actor_id, created_at desc);

alter table private.aai_redis_dispatch enable row level security;
create policy aai_redis_dispatch_owner_policy on private.aai_redis_dispatch
    for all to authenticated using (actor_id = auth.uid());

-- Tool execution with approval tracking.
create table if not exists private.aai_tool_executions (
    id uuid primary key default gen_random_uuid(),
    workspace_id uuid not null,
    actor_id uuid not null,
    step_id uuid references private.aai_execution_steps(id) on delete set null,
    tool_name text not null,
    arguments jsonb not null default '{}'::jsonb,
    approval_id uuid,
    approval_status text not null check (approval_status in ('pending','approved','rejected','revoked','executed')) default 'pending',
    approval_reason text,
    result jsonb,
    error text,
    executed_at timestamptz,
    created_at timestamptz not null default statement_timestamp()
);

alter table private.aai_tool_executions
    add constraint aai_tool_executions_workspace_fkey foreign key (workspace_id) references private.workspaces(id);

create index if not exists aai_tool_executions_workspace_idx on private.aai_tool_executions(workspace_id, actor_id, created_at desc);
create index if not exists aai_tool_executions_step_idx on private.aai_tool_executions(step_id);

alter table private.aai_tool_executions enable row level security;
create policy aai_tool_executions_owner_policy on private.aai_tool_executions
    for all to authenticated using (actor_id = auth.uid());

-- Knowledge/memory scoped operations.
create table if not exists private.aai_knowledge_operations (
    id uuid primary key default gen_random_uuid(),
    workspace_id uuid not null,
    actor_id uuid not null,
    operation text not null check (operation in ('search','store','retrieve','delete')),
    scope text not null check (scope in ('personal','workspace','shared')),
    query text,
    content text,
    result jsonb,
    created_at timestamptz not null default statement_timestamp()
);

alter table private.aai_knowledge_operations
    add constraint aai_knowledge_operations_workspace_fkey foreign key (workspace_id) references private.workspaces(id);

create index if not exists aai_knowledge_operations_workspace_idx on private.aai_knowledge_operations(workspace_id, actor_id, created_at desc);

alter table private.aai_knowledge_operations enable row level security;
create policy aai_knowledge_operations_owner_policy on private.aai_knowledge_operations
    for all to authenticated using (actor_id = auth.uid());

-- Record execution step.
create function private.record_execution_step_impl(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_plan_id uuid,
    p_step_id text,
    p_agent_id text,
    p_capability text,
    p_arguments jsonb,
    p_status text,
    p_started_at timestamptz,
    p_completed_at timestamptz,
    p_result jsonb,
    p_error text,
    p_tokens_used integer,
    p_vram_used_mb integer,
    p_execution_time_ms integer,
    p_retry_count integer
) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare
    step_id uuid;
begin
    if auth.role() is distinct from 'service_role' then
        raise exception 'Forbidden' using errcode='42501';
    end if;

    if p_status not in ('pending','running','completed','failed','cancelled','skipped') then
        raise exception 'Invalid status' using errcode='422';
    end if;

    insert into private.aai_execution_steps (
        id, workspace_id, actor_id, plan_id, step_id, agent_id, capability,
        arguments, status, started_at, completed_at, result, error,
        tokens_used, vram_used_mb, execution_time_ms, retry_count, created_at
    ) values (
        gen_random_uuid(), p_workspace, p_actor, p_plan_id, p_step_id, p_agent_id, p_capability,
        p_arguments, p_status, p_started_at, p_completed_at, p_result, p_error,
        p_tokens_used, p_vram_used_mb, p_execution_time_ms, p_retry_count, statement_timestamp()
    ) returning id into step_id;

    return jsonb_build_object(
        'step_id', step_id,
        'plan_id', p_plan_id,
        'step_id_str', p_step_id,
        'status', p_status,
        'state', 'recorded'
    );
end
$body$;
revoke all on function private.record_execution_step_impl(uuid,uuid,uuid,uuid,text,text,text,jsonb,text,timestamptz,timestamptz,jsonb,text,integer,integer,integer,integer) from public,anon,authenticated,service_role;
grant execute on function private.record_execution_step_impl(uuid,uuid,uuid,uuid,text,text,text,jsonb,text,timestamptz,timestamptz,jsonb,text,integer,integer,integer,integer) to service_role;

create function public.record_execution_step(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_plan_id uuid,
    p_step_id text,
    p_agent_id text,
    p_capability text,
    p_arguments jsonb,
    p_status text,
    p_started_at timestamptz,
    p_completed_at timestamptz,
    p_result jsonb,
    p_error text,
    p_tokens_used integer,
    p_vram_used_mb integer,
    p_execution_time_ms integer,
    p_retry_count integer
) returns jsonb
language sql security invoker set search_path='' as $$
select private.record_execution_step_impl(
    p_id, p_workspace, p_actor, p_plan_id, p_step_id, p_agent_id, p_capability,
    p_arguments, p_status, p_started_at, p_completed_at, p_result, p_error,
    p_tokens_used, p_vram_used_mb, p_execution_time_ms, p_retry_count
);
$$;
revoke all on function public.record_execution_step(uuid,uuid,uuid,uuid,text,text,text,jsonb,text,timestamptz,timestamptz,jsonb,text,integer,integer,integer,integer) from public,anon,authenticated,service_role;
grant execute on function public.record_execution_step(uuid,uuid,uuid,uuid,text,text,text,jsonb,text,timestamptz,timestamptz,jsonb,text,integer,integer,integer,integer) to authenticated;


-- Record delegation.
create function private.record_delegation_impl(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_plan_id uuid,
    p_delegation_id text,
    p_parent_step_id text,
    p_child_steps text[],
    p_delegation_type text,
    p_condition text,
    p_status text
) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare
    delegation_id uuid;
begin
    if auth.role() is distinct from 'service_role' then
        raise exception 'Forbidden' using errcode='42501';
    end if;

    if p_delegation_type not in ('parallel','sequential','conditional','synthesis') then
        raise exception 'Invalid delegation type' using errcode='422';
    end if;

    if p_status not in ('pending','running','completed','failed','cancelled') then
        raise exception 'Invalid status' using errcode='422';
    end if;

    insert into private.aai_delegations (
        id, workspace_id, actor_id, plan_id, delegation_id, parent_step_id,
        child_steps, delegation_type, condition, status, created_at
    ) values (
        gen_random_uuid(), p_workspace, p_actor, p_plan_id, p_delegation_id, p_parent_step_id,
        p_child_steps, p_delegation_type, p_condition, p_status, statement_timestamp()
    ) returning id into delegation_id;

    return jsonb_build_object(
        'delegation_id', delegation_id,
        'plan_id', p_plan_id,
        'delegation_id_str', p_delegation_id,
        'delegation_type', p_delegation_type,
        'state', 'recorded'
    );
end
$body$;
revoke all on function private.record_delegation_impl(uuid,uuid,uuid,uuid,text,text[],text,text,text) from public,anon,authenticated,service_role;
grant execute on function private.record_delegation_impl(uuid,uuid,uuid,uuid,text,text[],text,text,text) to service_role;

create function public.record_delegation(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_plan_id uuid,
    p_delegation_id text,
    p_parent_step_id text,
    p_child_steps text[],
    p_delegation_type text,
    p_condition text,
    p_status text
) returns jsonb
language sql security invoker set search_path='' as $$
select private.record_delegation_impl(p_id, p_workspace, p_actor, p_plan_id, p_delegation_id, p_parent_step_id, p_child_steps, p_delegation_type, p_condition, p_status)
$$;
revoke all on function public.record_delegation(uuid,uuid,uuid,uuid,text,text[],text,text,text) from public,anon,authenticated,service_role;
grant execute on function public.record_delegation(uuid,uuid,uuid,uuid,text,text[],text,text,text) to authenticated;


-- Record fan-in result.
create function private.record_fan_in_result_impl(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_delegation_id uuid,
    p_child_results jsonb,
    p_aggregated_result jsonb,
    p_success boolean
) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare
    fan_in_id uuid;
begin
    if auth.role() is distinct from 'service_role' then
        raise exception 'Forbidden' using errcode='42501';
    end if;

    fan_in_id := gen_random_uuid();

    insert into private.aai_fan_in_results (
        id, workspace_id, actor_id, delegation_id, child_results,
        aggregated_result, success, created_at
    ) values (
        fan_in_id, p_workspace, p_actor, p_delegation_id, p_child_results,
        p_aggregated_result, p_success, statement_timestamp()
    );

    return jsonb_build_object(
        'fan_in_id', fan_in_id,
        'delegation_id', p_delegation_id,
        'success', p_success,
        'state', 'recorded'
    );
end
$body$;
revoke all on function private.record_fan_in_result_impl(uuid,uuid,uuid,uuid,jsonb,jsonb,boolean) from public,anon,authenticated,service_role;
grant execute on function private.record_fan_in_result_impl(uuid,uuid,uuid,uuid,jsonb,jsonb,boolean) to service_role;

create function public.record_fan_in_result(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_delegation_id uuid,
    p_child_results jsonb,
    p_aggregated_result jsonb,
    p_success boolean
) returns jsonb
language sql security invoker set search_path='' as $$
select private.record_fan_in_result_impl(p_id, p_workspace, p_actor, p_delegation_id, p_child_results, p_aggregated_result, p_success)
$$;
revoke all on function public.record_fan_in_result(uuid,uuid,uuid,uuid,jsonb,jsonb,boolean) from public,anon,authenticated,service_role;
grant execute on function public.record_fan_in_result(uuid,uuid,uuid,uuid,jsonb,jsonb,boolean) to authenticated;


-- Record replan trigger.
create function private.record_replan_trigger_impl(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_plan_id uuid,
    p_trigger_type text,
    p_failed_step_id text,
    p_reason text,
    p_context jsonb
) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare
    trigger_id uuid;
begin
    if auth.role() is distinct from 'service_role' then
        raise exception 'Forbidden' using errcode='42501';
    end if.

    if p_trigger_type not in ('failure','timeout','budget_exceeded','cancellation','recovery') then
        raise exception 'Invalid trigger type' using errcode='422';
    end if.

    trigger_id := gen_random_uuid();

    insert into private.aai_replan_triggers (
        id, workspace_id, actor_id, plan_id, trigger_type, failed_step_id,
        reason, context, triggered_at
    ) values (
        trigger_id, p_workspace, p_actor, p_plan_id, p_trigger_type, p_failed_step_id,
        p_reason, p_context, statement_timestamp()
    );

    return jsonb_build_object(
        'trigger_id', trigger_id,
        'plan_id', p_plan_id,
        'trigger_type', p_trigger_type,
        'state', 'recorded'
    );
end
$body$;
revoke all on function private.record_replan_trigger_impl(uuid,uuid,uuid,uuid,text,text,text,jsonb) from public,anon,authenticated,service_role;
grant execute on function private.record_replan_trigger_impl(uuid,uuid,uuid,uuid,text,text,text,jsonb) to service_role;

create function public.record_replan_trigger(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_plan_id uuid,
    p_trigger_type text,
    p_failed_step_id text,
    p_reason text,
    p_context jsonb
) returns jsonb
language sql security invoker set search_path='' as $$
select private.record_replan_trigger_impl(p_id, p_workspace, p_actor, p_plan_id, p_trigger_type, p_failed_step_id, p_reason, p_context)
$$;
revoke all on function public.record_replan_trigger(uuid,uuid,uuid,uuid,text,text,text,jsonb) from public,anon,authenticated,service_role;
grant execute on function public.record_replan_trigger(uuid,uuid,uuid,uuid,text,text,text,jsonb) to authenticated;


-- Record execution fence.
create function private.record_execution_fence_impl(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_resource_id text,
    p_execution_id uuid,
    p_timeout_seconds integer
) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare
    fence_id uuid;
begin
    if auth.role() is distinct from 'service_role' then
        raise exception 'Forbidden' using errcode='42501';
    end if.

    -- Check if fence already exists
    if exists (select 1 from private.aai_execution_fences where resource_id = p_resource_id and workspace_id = p_workspace) then
        raise exception 'Fence already exists' using errcode='409';
    end if.

    insert into private.aai_execution_fences (
        id, workspace_id, actor_id, resource_id, execution_id, acquired_at, timeout_seconds
    ) values (
        gen_random_uuid(), p_workspace, p_actor, p_resource_id, p_execution_id, statement_timestamp(), p_timeout_seconds
    ) returning id into fence_id;

    return jsonb_build_object(
        'fence_id', fence_id,
        'resource_id', p_resource_id,
        'execution_id', p_execution_id,
        'state', 'acquired'
    );
end
$body$;
revoke all on function private.record_execution_fence_impl(uuid,uuid,uuid,text,uuid,integer) from public,anon,authenticated,service_role;
grant execute on function private.record_execution_fence_impl(uuid,uuid,uuid,text,uuid,integer) to service_role;

create function public.record_execution_fence(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_resource_id text,
    p_execution_id uuid,
    p_timeout_seconds integer
) returns jsonb
language sql security invoker set search_path='' as $$
select private.record_execution_fence_impl(p_id, p_workspace, p_actor, p_resource_id, p_execution_id, p_timeout_seconds)
$$;
revoke all on function public.record_execution_fence(uuid,uuid,uuid,uuid,text,uuid,integer) from public,anon,authenticated,service_role;
grant execute on function public.record_execution_fence(uuid,uuid,uuid,uuid,text,uuid,integer) to authenticated;


-- Release execution fence.
create function private.release_execution_fence_impl(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_resource_id text,
    p_execution_id uuid
) returns jsonb
language plpgsql security definer set search_path='' as $body$
begin
    if auth.role() is distinct from 'service_role' then
        raise exception 'Forbidden' using errcode='42501';
    end if.

    delete from private.aai_execution_fences
    where resource_id = p_resource_id
      and execution_id = p_execution_id
      and workspace_id = p_workspace
      and actor_id = p_actor;

    return jsonb_build_object(
        'resource_id', p_resource_id,
        'execution_id', p_execution_id,
        'state', 'released'
    );
end
$body$;
revoke all on function private.release_execution_fence_impl(uuid,uuid,uuid,text,uuid) from public,anon,authenticated,service_role;
grant execute on function private.release_execution_fence_impl(uuid,uuid,uuid,text,uuid) to service_role;

create function public.release_execution_fence(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_resource_id text,
    p_execution_id uuid
) returns jsonb
language sql security invoker set search_path='' as $$
select private.release_execution_fence_impl(p_id, p_workspace, p_actor, p_resource_id, p_execution_id)
$$;
revoke all on function public.release_execution_fence(uuid,uuid,uuid,text,uuid) from public,anon,authenticated,service_role;
grant execute on function public.release_execution_fence(uuid,uuid,uuid,text,uuid) to authenticated;


-- Record redis dispatch.
create function private.record_redis_dispatch_impl(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_queue_name text,
    p_channel_name text,
    p_task_payload jsonb,
    p_status text
) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare
    dispatch_id uuid;
begin
    if auth.role() is distinct from 'service_role' then
        raise exception 'Forbidden' using errcode='42501';
    end if.

    if p_status not in ('queued','dispatched','processing','completed','failed') then
        raise exception 'Invalid status' using errcode='422';
    end if.

    dispatch_id := gen_random_uuid();

    insert into private.aai_redis_dispatch (
        id, workspace_id, actor_id, queue_name, channel_name, task_payload, status, created_at
    ) values (
        dispatch_id, p_workspace, p_actor, p_queue_name, p_channel_name, p_task_payload, p_status, statement_timestamp()
    );

    return jsonb_build_object(
        'dispatch_id', dispatch_id,
        'queue_name', p_queue_name,
        'channel_name', p_channel_name,
        'status', p_status,
        'state', 'recorded'
    );
end
$body$;
revoke all on function private.record_redis_dispatch_impl(uuid,uuid,uuid,text,text,jsonb,text) from public,anon,authenticated,service_role;
grant execute on function private.record_redis_dispatch_impl(uuid,uuid,uuid,text,text,jsonb,text) to service_role;

create function public.record_redis_dispatch(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_queue_name text,
    p_channel_name text,
    p_task_payload jsonb,
    p_status text
) returns jsonb
language sql security invoker set search_path='' as $$
select private.record_redis_dispatch_impl(p_id, p_workspace, p_actor, p_queue_name, p_channel_name, p_task_payload, p_status)
$$;
revoke all on function public.record_redis_dispatch(uuid,uuid,uuid,text,text,jsonb,text) from public,anon,authenticated,service_role;
grant execute on function public.record_redis_dispatch(uuid,uuid,uuid,text,text,jsonb,text) to authenticated;


-- Record tool execution with approval.
create function private.record_tool_execution_impl(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_step_id uuid,
    p_tool_name text,
    p_arguments jsonb,
    p_approval_id uuid,
    p_approval_status text,
    p_approval_reason text,
    p_result jsonb,
    p_error text,
    p_executed_at timestamptz
) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare
    exec_id uuid;
begin
    if auth.role() is distinct from 'service_role' then
        raise exception 'Forbidden' using errcode='42501';
    end if.

    if p_approval_status not in ('pending','approved','rejected','revoked','executed') then
        raise exception 'Invalid approval status' using errcode='422';
    end if.

    exec_id := gen_random_uuid();

    insert into private.aai_tool_executions (
        id, workspace_id, actor_id, step_id, tool_name, arguments,
        approval_id, approval_status, approval_reason, result, error, executed_at, created_at
    ) values (
        exec_id, p_workspace, p_actor, p_step_id, p_tool_name, p_arguments,
        p_approval_id, p_approval_status, p_approval_reason, p_result, p_error, p_executed_at, statement_timestamp()
    ) returning id into exec_id;

    return jsonb_build_object(
        'execution_id', exec_id,
        'tool_name', p_tool_name,
        'approval_status', p_approval_status,
        'state', 'recorded'
    );
end
$body$;
revoke all on function private.record_tool_execution_impl(uuid,uuid,uuid,uuid,text,jsonb,uuid,text,text,jsonb,text,timestamptz) from public,anon,authenticated,service_role;
grant execute on function private.record_tool_execution_impl(uuid,uuid,uuid,uuid,text,jsonb,uuid,text,text,jsonb,text,timestamptz) to service_role;

create function public.record_tool_execution(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_step_id uuid,
    p_tool_name text,
    p_arguments jsonb,
    p_approval_id uuid,
    p_approval_status text,
    p_approval_reason text,
    p_result jsonb,
    p_error text,
    p_executed_at timestamptz
) returns jsonb
language sql security invoker set search_path='' as $$
select private.record_tool_execution_impl(p_id, p_workspace, p_actor, p_step_id, p_tool_name, p_arguments, p_approval_id, p_approval_status, p_approval_reason, p_result, p_error, p_executed_at)
$$;
revoke all on function public.record_tool_execution(uuid,uuid,uuid,uuid,text,jsonb,uuid,text,text,jsonb,text,timestamptz) from public,anon,authenticated,service_role;
grant execute on function public.record_tool_execution(uuid,uuid,uuid,uuid,text,jsonb,uuid,text,text,jsonb,text,timestamptz) to authenticated;


-- Record knowledge operation.
create function private.record_knowledge_operation_impl(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_operation text,
    p_scope text,
    p_query text,
    p_content text,
    p_result jsonb
) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare
    op_id uuid;
begin
    if auth.role() is distinct from 'service_role' then
        raise exception 'Forbidden' using errcode='42501';
    end if.

    if p_operation not in ('search','store','retrieve','delete') then
        raise exception 'Invalid operation' using errcode='422';
    end if.

    if p_scope not in ('personal','workspace','shared') then
        raise exception 'Invalid scope' using errcode='422';
    end if.

    op_id := gen_random_uuid();

    insert into private.aai_knowledge_operations (
        id, workspace_id, actor_id, operation, scope, query, content, result, created_at
    ) values (
        op_id, p_workspace, p_actor, p_operation, p_scope, p_query, p_content, p_result, statement_timestamp()
    );

    return jsonb_build_object(
        'operation_id', op_id,
        'operation', p_operation,
        'scope', p_scope,
        'state', 'recorded'
    );
end
$body$;
revoke all on function private.record_knowledge_operation_impl(uuid,uuid,uuid,text,text,text,text,jsonb) from public,anon,authenticated,service_role;
grant execute on function private.record_knowledge_operation_impl(uuid,uuid,uuid,text,text,text,text,jsonb) to service_role;

create function public.record_knowledge_operation(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_operation text,
    p_scope text,
    p_query text,
    p_content text,
    p_result jsonb
) returns jsonb
language sql security invoker set search_path='' as $$
select private.record_knowledge_operation_impl(p_id, p_workspace, p_actor, p_operation, p_scope, p_query, p_content, p_result)
$$;
revoke all on function public.record_knowledge_operation(uuid,uuid,uuid,text,text,text,text,jsonb) from public,anon,authenticated,service_role;
grant execute on function public.record_knowledge_operation(uuid,uuid,uuid,text,text,text,text,jsonb) to authenticated;

commit;
