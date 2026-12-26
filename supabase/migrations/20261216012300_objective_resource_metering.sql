-- Track physical resource metering, aggregation, and enforcement.
-- Advisory only; PostgreSQL admission remains authoritative.
begin;
create table if not exists private.objective_resource_usage (
    id uuid primary key default gen_random_uuid(),
    workspace_id uuid not null,
    actor_id uuid not null,
    objective_id uuid not null,
    intake_version integer not null,
    cpu_millis bigint not null default 0,
    ram_mb integer not null default 0,
    gpu_millis bigint not null default 0,
    vram_mb integer not null default 0,
    disk_mb integer not null default 0,
    duration_ms bigint not null default 0,
    tokens_in bigint not null default 0,
    tokens_out bigint not null default 0,
    worker_occupancy integer not null default 0,
    measured boolean not null default false,
    measured_at timestamptz not null default statement_timestamp()
);

alter table private.objective_resource_usage
    add constraint objective_resource_usage_objective_fkey
    foreign key (objective_id) references private.objective_intakes(id);

create index if not exists objective_resource_usage_objective_idx
    on private.objective_resource_usage(objective_id, measured_at desc);

alter table private.objective_resource_usage enable row level security;
create policy objective_resource_usage_owner_policy on private.objective_resource_usage
    for all to authenticated
    using (actor_id = auth.uid() and workspace_id = (select workspace_id from private.objective_intakes where id = objective_id));

create table if not exists private.objective_resource_ceiling (
    id uuid primary key default gen_random_uuid(),
    workspace_id uuid not null,
    actor_id uuid not null,
    objective_id uuid not null,
    intake_version integer not null,
    cpu_millis bigint,
    gpu_millis bigint,
    ram_mb integer,
    vram_mb integer,
    disk_mb integer,
    tokens bigint,
    worker_occupancy integer,
    enforced boolean not null default false,
    violations jsonb not null default '[]'::jsonb,
    enforced_at timestamptz not null default statement_timestamp()
);

alter table private.objective_resource_ceiling
    add constraint objective_resource_ceiling_objective_fkey
    foreign key (objective_id) references private.objective_intakes(id);

create index if not exists objective_resource_ceiling_objective_idx
    on private.objective_resource_ceiling(objective_id, enforced_at desc);

alter table private.objective_resource_ceiling enable row level security;
create policy objective_resource_ceiling_owner_policy on private.objective_resource_ceiling
    for all to authenticated
    using (actor_id = auth.uid() and workspace_id = (select workspace_id from private.objective_intakes where id = objective_id));

commit;
