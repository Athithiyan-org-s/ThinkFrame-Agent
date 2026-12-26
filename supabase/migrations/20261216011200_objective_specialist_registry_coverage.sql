-- Track live specialist registry coverage for dynamic capability discovery.
-- Coverage observations record which specialist registries are reachable and
-- what capabilities they advertise, without granting execution authority.
begin;
create table if not exists private.objective_specialist_registry_coverage (
    id uuid primary key default gen_random_uuid(),
    workspace_id uuid not null,
    actor_id uuid not null,
    registry_alias text not null,
    registry_revision text not null,
    coverage_scope text not null,
    capabilities jsonb not null default '[]'::jsonb,
    observed_at timestamptz not null default statement_timestamp(),
    reachable boolean not null default false,
    last_check timestamptz not null default statement_timestamp()
);

alter table private.objective_specialist_registry_coverage
    add constraint objective_specialist_registry_coverage_workspace_fkey
    foreign key (workspace_id) references private.workspaces(id);

create index if not exists objective_specialist_registry_coverage_workspace_idx
    on private.objective_specialist_registry_coverage(workspace_id, actor_id, observed_at desc);

create index if not exists objective_specialist_registry_coverage_alias_idx
    on private.objective_specialist_registry_coverage(registry_alias, registry_revision);

alter table private.objective_specialist_registry_coverage enable row level security;
create policy objective_specialist_registry_coverage_owner_policy on private.objective_specialist_registry_coverage
    for all to authenticated
    using (actor_id = auth.uid());

commit;
