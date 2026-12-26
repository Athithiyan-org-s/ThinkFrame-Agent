-- Track whole-plan feasibility validations and type compatibility checks.
-- These are advisory observations only; PostgreSQL admission remains authoritative.
begin;
create table if not exists private.objective_plan_feasibility (
    id uuid primary key default gen_random_uuid(),
    workspace_id uuid not null,
    actor_id uuid not null,
    objective_id uuid not null,
    intake_version integer not null,
    plan_digest text not null,
    feasible boolean not null,
    blocking_reasons jsonb not null default '[]'::jsonb,
    type_compatibility boolean not null default false,
    checked_at timestamptz not null default statement_timestamp()
);

alter table private.objective_plan_feasibility
    add constraint objective_plan_feasibility_objective_fkey
    foreign key (objective_id) references private.objective_intakes(id);

create index if not exists objective_plan_feasibility_objective_idx
    on private.objective_plan_feasibility(objective_id, checked_at desc);

alter table private.objective_plan_feasibility enable row level security;
create policy objective_plan_feasibility_owner_policy on private.objective_plan_feasibility
    for all to authenticated
    using (actor_id = auth.uid() and workspace_id = (select workspace_id from private.objective_intakes where id = objective_id));

commit;
