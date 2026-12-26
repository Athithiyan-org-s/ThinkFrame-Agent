-- Context engineering tracking for Phase 14.
-- Advisory only; PostgreSQL admission remains authoritative.
begin;

-- Context budget allocations for model execution planning.
create table if not exists private.context_budget_allocations (
    id uuid primary key default gen_random_uuid(),
    workspace_id uuid not null,
    actor_id uuid not null,
    objective_id uuid not null,
    intake_version integer not null,
    model_max_context integer not null check (model_max_context >= 1),
    reserved_output_tokens integer not null check (reserved_output_tokens >= 0),
    reserved_input_tokens integer not null check (reserved_input_tokens >= 0),
    safety_margin_tokens integer not null default 128,
    available_context_tokens integer not null,
    total_allocated integer not null default 0,
    total_actual integer not null default 0,
    remaining_tokens integer not null default 0,
    can_fit boolean not null default false,
    overflow_components jsonb not null default '[]'::jsonb,
    truncated_components jsonb not null default '[]'::jsonb,
    dropped_components jsonb not null default '[]'::jsonb,
    created_at timestamptz not null default statement_timestamp()
);

alter table private.context_budget_allocations
    add constraint context_budget_allocations_workspace_fkey foreign key (workspace_id) references private.workspaces(id);

create index if not exists context_budget_allocations_workspace_idx on private.context_budget_allocations(workspace_id, actor_id, created_at desc);
create index if not exists context_budget_allocations_objective_idx on private.context_budget_allocations(objective_id);

alter table private.context_budget_allocations enable row level security;
create policy context_budget_allocations_owner_policy on private.context_budget_allocations
    for all to authenticated using (actor_id = auth.uid());

-- Component-level context allocations within a budget.
create table if not exists private.context_component_allocations (
    id uuid primary key default gen_random_uuid(),
    budget_id uuid not null references private.context_budget_allocations(id) on delete cascade,
    component text not null check (component in ('objective','constraints','knowledge','memory','tool_results','artifacts','conversation','system')),
    priority text not null check (priority in ('critical','high','medium','low')),
    allocated_tokens integer not null check (allocated_tokens >= 0),
    actual_tokens integer not null check (actual_tokens >= 0),
    can_truncate boolean not null default false,
    truncation_strategy text not null check (truncation_strategy in ('tail','head','middle','summarize','drop')),
    created_at timestamptz not null default statement_timestamp()
);

alter table private.context_component_allocations
    add constraint context_component_allocations_budget_fkey foreign key (budget_id) references private.context_budget_allocations(id);

create index if not exists context_component_allocations_budget_idx on private.context_component_allocations(budget_id, component);

alter table private.context_component_allocations enable row level security;
create policy context_component_allocations_owner_policy on private.context_component_allocations
    for all to authenticated using (
        actor_id = auth.uid() and workspace_id = (
            select workspace_id from private.context_budget_allocations where id = budget_id
        )
    );

-- Context compression history for tracking compression decisions and outcomes.
create table if not exists private.context_compression_history (
    id uuid primary key default gen_random_uuid(),
    workspace_id uuid not null,
    actor_id uuid not null,
    objective_id uuid not null,
    intake_version integer not null,
    original_tokens integer not null check (original_tokens >= 0),
    compressed_tokens integer not null check (compressed_tokens >= 0),
    compression_ratio double precision not null check (compression_ratio >= 0 and compression_ratio <= 1),
    method text not null check (method in ('hierarchical','semantic','extractive','abstractive')),
    preserved_sections jsonb not null default '[]'::jsonb,
    dropped_sections jsonb not null default '[]'::jsonb,
    provenance jsonb not null default '{}'::jsonb,
    created_at timestamptz not null default statement_timestamp()
);

alter table private.context_compression_history
    add constraint context_compression_history_workspace_fkey foreign key (workspace_id) references private.workspaces(id);

create index if not exists context_compression_history_workspace_idx on private.context_compression_history(workspace_id, actor_id, created_at desc);
create index if not exists context_compression_history_objective_idx on private.context_compression_history(objective_id);
create index if not exists context_compression_history_method_idx on private.context_compression_history(method);

alter table private.context_compression_history enable row level security;
create policy context_compression_history_owner_policy on private.context_compression_history
    for all to authenticated using (actor_id = auth.uid());

-- Context reconstruction attempts for tracking reconstruction success/failure.
create table if not exists private.context_reconstruction_history (
    id uuid primary key default gen_random_uuid(),
    workspace_id uuid not null,
    actor_id uuid not null,
    objective_id uuid not null,
    intake_version integer not null,
    compressed_tokens integer not null check (compressed_tokens >= 0),
    reconstructed boolean not null default false,
    reconstruction_possible boolean not null default false,
    reason text not null,
    missing_sections jsonb not null default '[]'::jsonb,
    preserved_sections jsonb not null default '[]'::jsonb,
    dropped_sections jsonb not null default '[]'::jsonb,
    created_at timestamptz not null default statement_timestamp()
);

alter table private.context_reconstruction_history
    add constraint context_reconstruction_history_workspace_fkey foreign key (workspace_id) references private.workspaces(id);

create index if not exists context_reconstruction_history_workspace_idx on private.context_reconstruction_history(workspace_id, actor_id, created_at desc);
create index if not exists context_reconstruction_history_objective_idx on private.context_reconstruction_history(objective_id);

alter table private.context_reconstruction_history enable row level security;
create policy context_reconstruction_history_owner_policy on private.context_reconstruction_history
    for all to authenticated using (actor_id = auth.uid());

-- Register context budget allocation function.
create function private.register_context_budget_impl(
    p_workspace uuid,
    p_actor uuid,
    p_objective uuid,
    p_intake_version integer,
    p_model_max_context integer,
    p_reserved_output_tokens integer,
    p_reserved_input_tokens integer,
    p_safety_margin integer,
    p_available_context_tokens integer,
    p_total_allocated integer,
    p_total_actual integer,
    p_remaining_tokens integer,
    p_can_fit boolean,
    p_overflow_components jsonb,
    p_truncated_components jsonb,
    p_dropped_components jsonb
) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare
    budget_id uuid;
begin
    if auth.role() is distinct from 'service_role' then
        raise exception 'Forbidden' using errcode='42501';
    end if;

    budget_id := gen_random_uuid();

    insert into private.context_budget_allocations (
        id, workspace_id, actor_id, objective_id, intake_version,
        model_max_context, reserved_output_tokens, reserved_input_tokens,
        safety_margin_tokens, available_context_tokens, total_allocated,
        total_actual, remaining_tokens, can_fit,
        overflow_components, truncated_components, dropped_components,
        created_at
    ) values (
        budget_id, p_workspace, p_actor, p_objective, p_intake_version,
        p_model_max_context, p_reserved_output_tokens, p_reserved_input_tokens,
        p_safety_margin, p_available_context_tokens, p_total_allocated,
        p_total_actual, p_remaining_tokens, p_can_fit,
        p_overflow_components, p_truncated_components, p_dropped_components,
        statement_timestamp()
    );

    return jsonb_build_object(
        'budget_id', budget_id,
        'workspace_id', p_workspace,
        'actor_id', p_actor,
        'objective_id', p_objective,
        'model_max_context', p_model_max_context,
        'available_context_tokens', p_available_context_tokens,
        'total_allocated', p_total_allocated,
        'total_actual', p_total_actual,
        'remaining_tokens', p_remaining_tokens,
        'can_fit', p_can_fit,
        'overflow_components', p_overflow_components,
        'truncated_components', p_truncated_components,
        'dropped_components', p_dropped_components,
        'state', 'allocated'
    );
end
$body$;
revoke all on function private.register_context_budget_impl(uuid,uuid,uuid,integer,integer,integer,integer,integer,integer,integer,integer,integer,boolean,jsonb,jsonb,jsonb) from public,anon,authenticated,service_role;
grant execute on function private.register_context_budget_impl(uuid,uuid,uuid,integer,integer,integer,integer,integer,integer,integer,integer,boolean,jsonb,jsonb,jsonb) to service_role;

create function public.register_context_budget(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_objective uuid,
    p_intake_version integer,
    p_model_max_context integer,
    p_reserved_output_tokens integer,
    p_reserved_input_tokens integer,
    p_safety_margin integer,
    p_available_context_tokens integer,
    p_total_allocated integer,
    p_total_actual integer,
    p_remaining_tokens integer,
    p_can_fit boolean,
    p_overflow_components jsonb,
    p_truncated_components jsonb,
    p_dropped_components jsonb
) returns jsonb
language sql security invoker set search_path='' as $$
select private.register_context_budget_impl(
    p_id, p_workspace, p_actor, p_objective, p_intake_version,
    p_model_max_context, p_reserved_output_tokens, p_reserved_input_tokens,
    p_safety_margin, p_available_context_tokens, p_total_allocated,
    p_total_actual, p_remaining_tokens, p_can_fit,
    p_overflow_components, p_truncated_components, p_dropped_components
);
$$;
revoke all on function public.register_context_budget(uuid,uuid,uuid,integer,integer,integer,integer,integer,integer,integer,integer,boolean,jsonb,jsonb,jsonb) from public,anon,authenticated,service_role;
grant execute on function public.register_context_budget(uuid,uuid,uuid,integer,integer,integer,integer,integer,integer,integer,integer,boolean,jsonb,jsonb,jsonb) to authenticated;

-- Register context compression history.
create function private.register_context_compression_impl(
    p_workspace uuid,
    p_actor uuid,
    p_objective uuid,
    p_intake_version integer,
    p_original_tokens integer,
    p_compressed_tokens integer,
    p_compression_ratio double precision,
    p_method text,
    p_preserved_sections jsonb,
    p_dropped_sections jsonb,
    p_provenance jsonb
) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare
    compression_id uuid;
begin
    if auth.role() is distinct from 'service_role' then
        raise exception 'Forbidden' using errcode='42501';
    end if;

    compression_id := gen_random_uuid();

    insert into private.context_compression_history (
        id, workspace_id, actor_id, objective_id, intake_version,
        original_tokens, compressed_tokens, compression_ratio, method,
        preserved_sections, dropped_sections, provenance, created_at
    ) values (
        compression_id, p_workspace, p_actor, p_objective, p_intake_version,
        p_original_tokens, p_compressed_tokens, p_compression_ratio, p_method,
        p_preserved_sections, p_dropped_sections, p_provenance, statement_timestamp()
    );

    return jsonb_build_object(
        'compression_id', compression_id,
        'workspace_id', p_workspace,
        'actor_id', p_actor,
        'objective_id', p_objective,
        'original_tokens', p_original_tokens,
        'compressed_tokens', p_compressed_tokens,
        'compression_ratio', p_compression_ratio,
        'method', p_method,
        'preserved_sections', p_preserved_sections,
        'dropped_sections', p_dropped_sections,
        'provenance', p_provenance,
        'created_at', statement_timestamp(),
        'state', 'compressed'
    );
end
$body$;
revoke all on function private.register_context_compression_impl(uuid,uuid,uuid,integer,integer,integer,double precision,text,jsonb,jsonb,jsonb) from public,anon,authenticated,service_role;
grant execute on function private.register_context_compression_impl(uuid,uuid,uuid,integer,integer,integer,double precision,text,jsonb,jsonb,jsonb) to service_role;

create function public.register_context_compression(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_objective uuid,
    p_intake_version integer,
    p_original_tokens integer,
    p_compressed_tokens integer,
    p_compression_ratio double precision,
    p_method text,
    p_preserved_sections jsonb,
    p_dropped_sections jsonb,
    p_provenance jsonb
) returns jsonb
language sql security invoker set search_path='' as $$
select private.register_context_compression_impl(
    p_id, p_workspace, p_actor, p_objective, p_intake_version,
    p_original_tokens, p_compressed_tokens, p_compression_ratio,
    p_method, p_preserved_sections, p_dropped_sections, p_provenance
);
$$;
revoke all on function public.register_context_compression(uuid,uuid,uuid,integer,integer,integer,double precision,text,jsonb,jsonb,jsonb) from public,anon,authenticated,service_role;
grant execute on function public.register_context_compression(uuid,uuid,uuid,integer,integer,integer,double precision,text,jsonb,jsonb,jsonb) to authenticated;

-- Register context reconstruction attempt.
create function private.register_context_reconstruction_impl(
    p_workspace uuid,
    p_actor uuid,
    p_objective uuid,
    p_intake_version integer,
    p_compressed_tokens integer,
    p_reconstructed boolean,
    p_reconstruction_possible boolean,
    p_reason text,
    p_missing_sections jsonb,
    p_preserved_sections jsonb,
    p_dropped_sections jsonb
) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare
    reconstruction_id uuid;
begin
    if auth.role() is distinct from 'service_role' then
        raise exception 'Forbidden' using errcode='42501';
    end if;

    reconstruction_id := gen_random_uuid();

    insert into private.context_reconstruction_history (
        id, workspace_id, actor_id, objective_id, intake_version,
        compressed_tokens, reconstructed, reconstruction_possible, reason,
        missing_sections, preserved_sections, dropped_sections, created_at
    ) values (
        reconstruction_id, p_workspace, p_actor, p_objective, p_intake_version,
        p_compressed_tokens, p_reconstructed, p_reconstruction_possible, p_reason,
        p_missing_sections, p_preserved_sections, p_dropped_sections, statement_timestamp()
    );

    return jsonb_build_object(
        'reconstruction_id', reconstruction_id,
        'workspace_id', p_workspace,
        'actor_id', p_actor,
        'objective_id', p_objective,
        'compressed_tokens', p_compressed_tokens,
        'reconstructed', p_reconstructed,
        'reconstruction_possible', p_reconstruction_possible,
        'reason', p_reason,
        'missing_sections', p_missing_sections,
        'preserved_sections', p_preserved_sections,
        'dropped_sections', p_dropped_sections,
        'created_at', statement_timestamp(),
        'state', 'reconstructed'
    );
end
$body$;
revoke all on function private.register_context_reconstruction_impl(uuid,uuid,uuid,integer,integer,boolean,boolean,text,jsonb,jsonb,jsonb) from public,anon,authenticated,service_role;
grant execute on function private.register_context_reconstruction_impl(uuid,uuid,uuid,integer,integer,boolean,boolean,text,jsonb,jsonb,jsonb) to service_role;

create function public.register_context_reconstruction(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_objective uuid,
    p_intake_version integer,
    p_compressed_tokens integer,
    p_reconstructed boolean,
    p_reconstruction_possible boolean,
    p_reason text,
    p_missing_sections jsonb,
    p_preserved_sections jsonb,
    p_dropped_sections jsonb
) returns jsonb
language sql security invoker set search_path='' as $$
select private.register_context_reconstruction_impl(
    p_id, p_workspace, p_actor, p_objective, p_intake_version,
    p_compressed_tokens, p_reconstructed, p_reconstruction_possible,
    p_reason, p_missing_sections, p_preserved_sections, p_dropped_sections
);
$$;
revoke all on function public.register_context_reconstruction(uuid,uuid,uuid,integer,integer,boolean,boolean,text,jsonb,jsonb,jsonb) from public,anon,authenticated,service_role;
grant execute on function public.register_context_reconstruction(uuid,uuid,uuid,integer,integer,boolean,boolean,text,jsonb,jsonb,jsonb) to authenticated;

commit;
