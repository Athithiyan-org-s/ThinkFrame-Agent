-- Track aggregate staged bytes per workspace for resource-aware planning.
-- Aggregate staged bytes enforce total staged storage limits across all
-- objectives in a workspace, preventing staged byte accumulation beyond
-- configured ceilings.
-- Advisory only; PostgreSQL admission remains authoritative.
begin;
create table if not exists private.objective_staged_storage_aggregate (
    workspace_id uuid primary key,
    actor_id uuid not null,
    total_staged_bytes bigint not null default 0,
    staged_objective_count integer not null default 0,
    ceiling_bytes bigint not null default 1073741824,
    last_updated timestamptz not null default statement_timestamp()
);

alter table private.objective_staged_storage_aggregate
    add constraint objective_staged_storage_aggregate_workspace_fkey
    foreign key (workspace_id) references private.workspaces(id);

alter table private.objective_staged_storage_aggregate enable row level security;
create policy objective_staged_storage_aggregate_owner_policy on private.objective_staged_storage_aggregate
    for all to authenticated
    using (actor_id = auth.uid());

commit;
