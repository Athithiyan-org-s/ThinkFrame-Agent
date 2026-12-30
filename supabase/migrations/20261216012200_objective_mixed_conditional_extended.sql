-- Track mixed joins, conditional assignments, and specialist reassignment.
-- Advisory only; PostgreSQL admission remains authoritative.
begin;
create table if not exists private.objective_mixed_join_extended (
    id uuid primary key default gen_random_uuid(),
    workspace_id uuid not null,
    actor_id uuid not null,
    objective_id uuid not null,
    intake_version integer not null,
    join_node_id text not null,
    predecessor_nodes jsonb not null default '[]'::jsonb,
    join_strategy text not null check (join_strategy in ('fan_in', 'sequential', 'conditional', 'all_required', 'any_success', 'threshold', 'conditional_join')),
    threshold integer,
    any_success boolean not null default false,
    release_required boolean not null default true,
    created_at timestamptz not null default statement_timestamp()
);

alter table private.objective_mixed_join_extended
    add constraint objective_mixed_join_extended_objective_fkey
    foreign key (objective_id) references private.objective_intakes(id);

create index if not exists objective_mixed_join_extended_objective_idx
    on private.objective_mixed_join_extended(objective_id, join_node_id);

alter table private.objective_mixed_join_extended enable row level security;
create policy objective_mixed_join_extended_owner_policy on private.objective_mixed_join_extended
    for all to authenticated
    using (actor_id = auth.uid() and workspace_id = (select workspace_id from private.objective_intakes where id = objective_id));

create table if not exists private.objective_conditional_assignment_extended (
    id uuid primary key default gen_random_uuid(),
    workspace_id uuid not null,
    actor_id uuid not null,
    objective_id uuid not null,
    intake_version integer not null,
    task_id text not null,
    condition_node text not null,
    condition_field text not null check (condition_field in ('kind', 'text', 'output')),
    condition_op text not null check (condition_op in ('exists', 'equals', 'not_equals', 'contains', 'not_contains', 'starts_with', 'ends_with', 'matches_regex', 'gt', 'lt', 'gte', 'lte')),
    condition_value text,
    satisfied boolean not null default false,
    partial boolean not null default false,
    evaluated_at timestamptz not null default statement_timestamp()
);

alter table private.objective_conditional_assignment_extended
    add constraint objective_conditional_assignment_extended_objective_fkey
    foreign key (objective_id) references private.objective_intakes(id);

create index if not exists objective_conditional_assignment_extended_objective_idx
    on private.objective_conditional_assignment_extended(objective_id, task_id);

alter table private.objective_conditional_assignment_extended enable row level security;
create policy objective_conditional_assignment_extended_owner_policy on private.objective_conditional_assignment_extended
    for all to authenticated
    using (actor_id = auth.uid() and workspace_id = (select workspace_id from private.objective_intakes where id = objective_id));

create table if not exists private.objective_specialist_reassignment (
    id uuid primary key default gen_random_uuid(),
    workspace_id uuid not null,
    actor_id uuid not null,
    objective_id uuid not null,
    intake_version integer not null,
    original_task_id text not null,
    new_specialist_id text not null,
    reason text not null,
    reassigned_at timestamptz not null default statement_timestamp()
);

alter table private.objective_specialist_reassignment
    add constraint objective_specialist_reassignment_objective_fkey
    foreign key (objective_id) references private.objective_intakes(id);

create index if not exists objective_specialist_reassignment_objective_idx
    on private.objective_specialist_reassignment(objective_id, original_task_id);

alter table private.objective_specialist_reassignment enable row level security;
create policy objective_specialist_reassignment_owner_policy on private.objective_specialist_reassignment
    for all to authenticated
    using (actor_id = auth.uid() and workspace_id = (select workspace_id from private.objective_intakes where id = objective_id));

commit;
