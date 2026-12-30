-- Track aggregate physical resource feasibility for strict plan validation.
-- Physical resource checks verify CPU/GPU time and storage against observed
-- capacity before plan admission.
-- Advisory only; PostgreSQL admission remains authoritative.
begin;
create table if not exists private.objective_physical_feasibility (
    id uuid primary key default gen_random_uuid(),
    workspace_id uuid not null,
    actor_id uuid not null,
    objective_id uuid not null,
    intake_version integer not null,
    plan_digest text not null,
    cpu_feasible boolean not null default false,
    gpu_feasible boolean not null default false,
    storage_feasible boolean not null default false,
    aggregate_feasible boolean not null default false,
    blocking_reasons jsonb not null default '[]'::jsonb,
    observed_cpu_millis bigint,
    observed_gpu_millis bigint,
    observed_storage_bytes bigint,
    checked_at timestamptz not null default statement_timestamp()
);

alter table private.objective_physical_feasibility
    add constraint objective_physical_feasibility_objective_fkey
    foreign key (objective_id) references private.objective_intakes(id);

create index if not exists objective_physical_feasibility_objective_idx
    on private.objective_physical_feasibility(objective_id, checked_at desc);

alter table private.objective_physical_feasibility enable row level security;
create policy objective_physical_feasibility_owner_policy on private.objective_physical_feasibility
    for all to authenticated
    using (actor_id = auth.uid());

commit;
