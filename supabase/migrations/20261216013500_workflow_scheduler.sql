-- Durable workflow scheduling for Phase 14.
-- Advisory only; PostgreSQL admission remains authoritative.
begin;

-- Workflow definitions with triggers, schedules, and retry policies.
create table if not exists private.workflow_definitions (
    id uuid primary key,
    workspace_id uuid not null,
    actor_id uuid not null,
    name text not null check (length(name) >= 1 and length(name) <= 160),
    description text,
    trigger_type text not null check (trigger_type in ('user_request','time_based','workflow_event','file_availability','completed_objective','dependency_ready')),
    schedule_frequency text check (schedule_frequency in ('once','daily','weekly','monthly','custom')),
    cron_expression text,
    schedule_start_time timestamptz,
    schedule_end_time timestamptz,
    schedule_timezone text not null default 'UTC',
    schedule_interval_minutes integer check (schedule_interval_minutes >= 1 and schedule_interval_minutes <= 525600),
    schedule_days_of_week int[],
    schedule_days_of_month int[],
    schedule_max_occurrences integer check (schedule_max_occurrences >= 1 and schedule_max_occurrences <= 10000),
    retry_max_retries integer not null check (retry_max_retries >= 0 and retry_max_retries <= 10) default 3,
    retry_initial_backoff_seconds integer not null check (retry_initial_backoff_seconds >= 1 and retry_initial_backoff_seconds <= 86400) default 60,
    retry_max_backoff_seconds integer not null check (retry_max_backoff_seconds >= 1 and retry_max_backoff_seconds <= 604800) default 3600,
    retry_backoff_multiplier double precision not null check (retry_backoff_multiplier >= 1.0 and retry_backoff_multiplier <= 10.0) default 2.0,
    retryable_errors text[] not null default '{}',
    nodes jsonb not null default '[]'::jsonb,
    dependencies jsonb not null default '{}'::jsonb,
    conditions jsonb not null default '{}'::jsonb,
    max_steps integer not null check (max_steps >= 1 and max_steps <= 100) default 25,
    timeout_seconds integer not null check (timeout_seconds >= 1 and timeout_seconds <= 86400) default 300,
    created_at timestamptz not null default statement_timestamp(),
    updated_at timestamptz not null default statement_timestamp(),
    expires_at timestamptz
);

alter table private.workflow_definitions
    add constraint workflow_definitions_workspace_fkey foreign key (workspace_id) references public.workspaces(id);

create index if not exists workflow_definitions_workspace_idx on private.workflow_definitions(workspace_id, actor_id, created_at desc);

alter table private.workflow_definitions enable row level security;
create policy workflow_definitions_owner_policy on private.workflow_definitions
    for all to authenticated using (actor_id = auth.uid());

-- Workflow executions with status, retry tracking, and results.
create table if not exists private.workflow_executions (
    id uuid primary key,
    workflow_id uuid not null references private.workflow_definitions(id) on delete cascade,
    workspace_id uuid not null,
    actor_id uuid not null,
    status text not null check (status in ('pending','scheduled','running','succeeded','failed','cancelled','paused','reconciliation_required')) default 'pending',
    current_step integer not null check (current_step >= 0) default 0,
    total_steps integer not null check (total_steps >= 0) default 0,
    attempt integer not null check (attempt >= 1) default 1,
    max_attempts integer not null check (max_attempts >= 1) default 1,
    started_at timestamptz,
    completed_at timestamptz,
    error_message text,
    result jsonb,
    created_at timestamptz not null default statement_timestamp()
);

alter table private.workflow_executions
    add constraint workflow_executions_workflow_fkey foreign key (workflow_id) references private.workflow_definitions(id);

create index if not exists workflow_executions_workflow_idx on private.workflow_executions(workflow_id, created_at desc);
create index if not exists workflow_executions_workspace_idx on private.workflow_executions(workspace_id, actor_id, created_at desc);

alter table private.workflow_executions enable row level security;
create policy workflow_executions_owner_policy on private.workflow_executions
    for all to authenticated using (actor_id = auth.uid() and workspace_id = (
        select workspace_id from private.workflow_definitions where id = workflow_id
    ));

-- Workflow notifications for execution events.
create table if not exists private.workflow_notifications (
    id uuid primary key default gen_random_uuid(),
    workspace_id uuid not null,
    actor_id uuid not null,
    execution_id uuid,
    notification_type text not null check (notification_type in ('workflow_started','workflow_succeeded','workflow_failed','workflow_paused','workflow_resumed','workflow_cancelled')),
    data jsonb not null default '{}'::jsonb,
    read boolean not null default false,
    created_at timestamptz not null default statement_timestamp()
);

alter table private.workflow_notifications
    add constraint workflow_notifications_workspace_fkey foreign key (workspace_id) references public.workspaces(id);

create index if not exists workflow_notifications_workspace_idx on private.workflow_notifications(workspace_id, actor_id, created_at desc);

alter table private.workflow_notifications enable row level security;
create policy workflow_notifications_owner_policy on private.workflow_notifications
    for all to authenticated using (actor_id = auth.uid());

-- Schedule management functions
create function private.schedule_workflow_impl(
    p_workspace uuid,
    p_actor uuid,
    p_workflow_id uuid,
    p_scheduled_at timestamptz
) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare
    schedule_id uuid;
begin
    if auth.role() is distinct from 'service_role' then
        raise exception 'Forbidden' using errcode='42501';
    end if;

    schedule_id := gen_random_uuid();

    insert into private.workflow_schedules (
        id, workflow_id, workspace_id, actor_id, scheduled_at, status, retry_count, created_at
    ) values (
        schedule_id, p_workflow_id, p_workspace, p_actor, p_scheduled_at, 'scheduled', 0, statement_timestamp()
    );

    return jsonb_build_object(
        'schedule_id', schedule_id,
        'workflow_id', p_workflow_id,
        'workspace_id', p_workspace,
        'actor_id', p_actor,
        'scheduled_at', p_scheduled_at,
        'status', 'scheduled',
        'retry_count', 0
    );
end
$body$;
revoke all on function private.schedule_workflow_impl(uuid,uuid,uuid,timestamptz) from public,anon,authenticated,service_role;
grant execute on function private.schedule_workflow_impl(uuid,uuid,uuid,timestamptz) to service_role;

create function public.schedule_workflow(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_workflow_id uuid,
    p_scheduled_at timestamptz
) returns jsonb
language sql security invoker set search_path='' as $$
select private.schedule_workflow_impl(p_workspace, p_actor, p_workflow_id, p_scheduled_at);
$$;
revoke all on function public.schedule_workflow(uuid,uuid,uuid,uuid,timestamptz) from public,anon,authenticated,service_role;
grant execute on function public.schedule_workflow(uuid,uuid,uuid,uuid,timestamptz) to service_role;

commit;
