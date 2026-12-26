-- Track dynamic capability discovery across all approved connector types.
-- Records live capability observations including availability, expiration,
-- provenance, and runtime compatibility. Advisory only; PostgreSQL admission
-- remains authoritative.
begin;
create table if not exists private.objective_capability_registry (
    id uuid primary key default gen_random_uuid(),
    workspace_id uuid not null,
    actor_id uuid not null,
    capability_type text not null check (capability_type in (
        'connector', 'specialist', 'provider', 'local_model', 'mcp', 'tool', 'worker'
    )),
    capability_id text not null,
    capability_name text not null,
    capability_version text not null,
    advertised_capabilities jsonb not null default '[]'::jsonb,
    observed_capabilities jsonb not null default '[]'::jsonb,
    available boolean not null default false,
    reachable boolean not null default false,
    healthy boolean not null default false,
    expires_at timestamptz,
    invalidated boolean not null default false,
    invalidation_reason text,
    runtime_compatible boolean not null default false,
    permission_required boolean not null default false,
    resource_aware boolean not null default false,
    provenance text not null default '',
    observed_at timestamptz not null default statement_timestamp(),
    last_check timestamptz not null default statement_timestamp()
);

alter table private.objective_capability_registry
    add constraint objective_capability_registry_workspace_fkey
    foreign key (workspace_id) references private.workspaces(id);

create index if not exists objective_capability_registry_workspace_idx
    on private.objective_capability_registry(workspace_id, actor_id, observed_at desc);

create index if not exists objective_capability_registry_type_idx
    on private.objective_capability_registry(capability_type, capability_id);

create index if not exists objective_capability_registry_available_idx
    on private.objective_capability_registry(available, reachable, healthy);

alter table private.objective_capability_registry enable row level security;
create policy objective_capability_registry_owner_policy on private.objective_capability_registry
    for all to authenticated
    using (actor_id = auth.uid());

-- Track capability expiration and invalidation events.
create table if not exists private.objective_capability_lifecycle (
    id uuid primary key default gen_random_uuid(),
    workspace_id uuid not null,
    actor_id uuid not null,
    capability_type text not null,
    capability_id text not null,
    event_type text not null check (event_type in (
        'registered', 'refreshed', 'expired', 'invalidated', 'revoked', 'restored'
    )),
    previous_state jsonb not null default '{}'::jsonb,
    new_state jsonb not null default '{}'::jsonb,
    reason text,
    recorded_at timestamptz not null default statement_timestamp()
);

alter table private.objective_capability_lifecycle
    add constraint objective_capability_lifecycle_workspace_fkey
    foreign key (workspace_id) references private.workspaces(id);

create index if not exists objective_capability_lifecycle_workspace_idx
    on private.objective_capability_lifecycle(workspace_id, actor_id, recorded_at desc);

alter table private.objective_capability_lifecycle enable row level security;
create policy objective_capability_lifecycle_owner_policy on private.objective_capability_lifecycle
    for all to authenticated
    using (actor_id = auth.uid());

commit;
