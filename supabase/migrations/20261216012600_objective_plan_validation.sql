-- Track plan validation results for strict plan validation.
-- Advisory only; PostgreSQL admission remains authoritative.
begin;
create table if not exists private.objective_plan_validation (
    id uuid primary key default gen_random_uuid(),
    workspace_id uuid not null,
    actor_id uuid not null,
    objective_id uuid not null,
    intake_version integer not null,
    plan_digest text not null,
    validation_type text not null check (validation_type in (
        'transformation', 'model_capability', 'runtime', 'tool', 'connector',
        'resource', 'dependency', 'authorization', 'context', 'artifact',
        'publication', 'conversion_chain'
    )),
    passed boolean not null default false,
    details jsonb not null default '{}'::jsonb,
    alternatives jsonb not null default '[]'::jsonb,
    validated_at timestamptz not null default statement_timestamp()
);

alter table private.objective_plan_validation
    add constraint objective_plan_validation_objective_fkey
    foreign key (objective_id) references private.objective_intakes(id);

create index if not exists objective_plan_validation_objective_idx
    on private.objective_plan_validation(objective_id, validated_at desc);

create index if not exists objective_plan_validation_type_idx
    on private.objective_plan_validation(validation_type, passed);

alter table private.objective_plan_validation enable row level security;
create policy objective_plan_validation_owner_policy on private.objective_plan_validation
    for all to authenticated
    using (actor_id = auth.uid() and workspace_id = (select workspace_id from private.objective_intakes where id = objective_id));

commit;
