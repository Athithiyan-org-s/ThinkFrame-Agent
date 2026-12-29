-- Autonomous execution tracking for Phase 10/13/14/21.
-- Advisory only; PostgreSQL admission remains authoritative.
begin;

-- Autonomous execution records tracking the full execution lifecycle.
create table if not exists private.autonomous_executions (
    id uuid primary key,
    workspace_id uuid not null,
    actor_id uuid not null,
    objective_digest text,
    state text not null check (state in (
        'pending','understanding','retrieving_context','discovering_capabilities',
        'planning','validating','allocating','selecting_specialists','executing',
        'observing','evaluating','correcting','replanning','finalizing','releasing',
        'publishing','completed','failed','cancelled','blocked'
    )) default 'pending',
    current_step text,
    total_units bigint not null default 0,
    total_output_bytes bigint not null default 0,
    created_at timestamptz not null default statement_timestamp(),
    updated_at timestamptz not null default statement_timestamp(),
    completed_at timestamptz,
    final_output text,
    cancellation_requested boolean not null default false
);

alter table private.autonomous_executions
    add constraint autonomous_executions_workspace_fkey foreign key (workspace_id) references public.workspaces(id);

create index if not exists autonomous_executions_workspace_idx on private.autonomous_executions(workspace_id, actor_id, created_at desc);
create index if not exists autonomous_executions_objective_idx on private.autonomous_executions(objective_digest);
create index if not exists autonomous_executions_state_idx on private.autonomous_executions(state);

alter table private.autonomous_executions enable row level security;
create policy autonomous_executions_owner_policy on private.autonomous_executions
    for all to authenticated using (actor_id = auth.uid());

-- Execution step records for audit trail.
create table if not exists private.autonomous_execution_steps (
    id uuid primary key default gen_random_uuid(),
    execution_id uuid not null references private.autonomous_executions(id) on delete cascade,
    step text not null,
    started_at timestamptz not null default statement_timestamp(),
    completed_at timestamptz,
    result text,
    error text,
    evidence jsonb not null default '{}'::jsonb,
    units_consumed bigint not null default 0,
    output_bytes bigint not null default 0
);

alter table private.autonomous_execution_steps
    add constraint autonomous_execution_steps_execution_fkey foreign key (execution_id) references private.autonomous_executions(id);

create index if not exists autonomous_execution_steps_execution_idx on private.autonomous_execution_steps(execution_id, started_at);

alter table private.autonomous_execution_steps enable row level security;
create policy autonomous_execution_steps_owner_policy on private.autonomous_execution_steps
    for all to authenticated using (
        exists (
            select 1
            from private.autonomous_executions e
            where e.id = autonomous_execution_steps.execution_id
              and e.actor_id = auth.uid()
        )
    );

-- Register autonomous execution function.
create function private.register_autonomous_execution_impl(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_objective_digest text,
    p_max_steps integer,
    p_max_output_bytes bigint,
    p_allow_replan boolean,
    p_require_consent boolean
) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare
    existing jsonb;
begin
    if auth.role() is distinct from 'service_role' then
        raise exception 'Forbidden' using errcode='42501';
    end if;

    select into existing row_to_json(w)
    from public.workspace_members w
    where w.workspace_id = p_workspace and w.user_id = p_actor and w.status = 'active' and w.role <> 'viewer'
    limit 1;

    if existing is null then
        raise exception 'Workspace not found or not accessible' using errcode='P0002';
    end if;

    insert into private.autonomous_executions (
        id, workspace_id, actor_id, objective_digest, state,
        total_units, total_output_bytes, created_at, updated_at,
        cancellation_requested
    ) values (
        p_id, p_workspace, p_actor, p_objective_digest, 'pending',
        0, 0, statement_timestamp(), statement_timestamp(),
        false
    );

    return jsonb_build_object(
        'execution_id', p_id,
        'workspace_id', p_workspace,
        'actor_id', p_actor,
        'objective_digest', p_objective_digest,
        'state', 'pending',
        'max_steps', p_max_steps,
        'max_output_bytes', p_max_output_bytes,
        'allow_replan', p_allow_replan,
        'require_consent', p_require_consent,
        'created_at', statement_timestamp(),
        'state', 'pending'
    );
end
$body$;
revoke all on function private.register_autonomous_execution_impl(uuid,uuid,uuid,text,integer,bigint,boolean,boolean) from public,anon,authenticated,service_role;
grant execute on function private.register_autonomous_execution_impl(uuid,uuid,uuid,text,integer,bigint,boolean,boolean) to service_role;

create function public.register_autonomous_execution(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_objective_digest text,
    p_max_steps integer,
    p_max_output_bytes bigint,
    p_allow_replan boolean,
    p_require_consent boolean
) returns jsonb
language sql security invoker set search_path='' as $$
select private.register_autonomous_execution_impl(p_id, p_workspace, p_actor, p_objective_digest, p_max_steps, p_max_output_bytes, p_allow_replan, p_require_consent);
$$;
revoke all on function public.register_autonomous_execution(uuid,uuid,uuid,text,integer,bigint,boolean,boolean) from public,anon,authenticated,service_role;
grant execute on function public.register_autonomous_execution(uuid,uuid,uuid,text,integer,bigint,boolean,boolean) to service_role;

commit;
