-- Track mixed joins and conditional assignments for dynamic specialist selection.
-- Mixed joins combine results from multiple specialists; conditional assignments
-- gate task execution on released dependency conditions.
-- Advisory only; PostgreSQL admission remains authoritative.
begin;
create table if not exists private.objective_mixed_joins (
    id uuid primary key default gen_random_uuid(),
    workspace_id uuid not null,
    actor_id uuid not null,
    objective_id uuid not null,
    intake_version integer not null,
    join_node_id text not null,
    predecessor_nodes jsonb not null default '[]'::jsonb,
    join_strategy text not null check (join_strategy in ('fan_in', 'sequential', 'conditional')),
    release_required boolean not null default true,
    created_at timestamptz not null default statement_timestamp()
);

alter table private.objective_mixed_joins
    add constraint objective_mixed_joins_objective_fkey
    foreign key (objective_id) references private.objective_intakes(id);

create index if not exists objective_mixed_joins_objective_idx
    on private.objective_mixed_joins(objective_id, join_node_id);

alter table private.objective_mixed_joins enable row level security;
create policy objective_mixed_joins_owner_policy on private.objective_mixed_joins
    for all to authenticated
    using (actor_id = auth.uid() and workspace_id = (select workspace_id from private.objective_intakes where id = objective_id));

create table if not exists private.objective_conditional_assignments (
    id uuid primary key default gen_random_uuid(),
    workspace_id uuid not null,
    actor_id uuid not null,
    objective_id uuid not null,
    intake_version integer not null,
    task_id text not null,
    condition_node text not null,
    condition_field text not null check (condition_field in ('kind', 'text')),
    condition_op text not null check (condition_op in ('exists', 'equals', 'not_equals', 'contains', 'not_contains')),
    condition_value text,
    satisfied boolean not null default false,
    satisfied_at timestamptz,
    created_at timestamptz not null default statement_timestamp()
);

alter table private.objective_conditional_assignments
    add constraint objective_conditional_assignments_objective_fkey
    foreign key (objective_id) references private.objective_intakes(id);

create index if not exists objective_conditional_assignments_objective_idx
    on private.objective_conditional_assignments(objective_id, task_id);

alter table private.objective_conditional_assignments enable row level security;
create policy objective_conditional_assignments_owner_policy on private.objective_conditional_assignments
    for all to authenticated
    using (actor_id = auth.uid() and workspace_id = (select workspace_id from private.objective_intakes where id = objective_id));

commit;
