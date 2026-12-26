-- Track specialist isolation validation results.
-- Isolation boundaries ensure each specialist sees only its own assigned
-- inputs and dependencies, never another specialist's context or tools.
-- Advisory only; PostgreSQL admission remains authoritative.
begin;
create table if not exists private.objective_specialist_isolation (
    id uuid primary key default gen_random_uuid(),
    workspace_id uuid not null,
    actor_id uuid not null,
    objective_id uuid not null,
    intake_version integer not null,
    isolated boolean not null,
    boundary_violations jsonb not null default '[]'::jsonb,
    shared_context_nodes jsonb not null default '[]'::jsonb,
    checked_at timestamptz not null default statement_timestamp()
);

alter table private.objective_specialist_isolation
    add constraint objective_specialist_isolation_objective_fkey
    foreign key (objective_id) references private.objective_intakes(id);

create index if not exists objective_specialist_isolation_objective_idx
    on private.objective_specialist_isolation(objective_id, checked_at desc);

alter table private.objective_specialist_isolation enable row level security;
create policy objective_specialist_isolation_owner_policy on private.objective_specialist_isolation
    for all to authenticated
    using (actor_id = auth.uid() and workspace_id = (select workspace_id from private.objective_intakes where id = objective_id));

commit;
