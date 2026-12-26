-- Track capability eligibility and authorization decisions across all policy dimensions.
-- Advisory only; PostgreSQL admission remains authoritative.
begin;
create table if not exists private.objective_authorization_decision (
    id uuid primary key default gen_random_uuid(),
    workspace_id uuid not null,
    actor_id uuid not null,
    objective_id uuid not null,
    intake_version integer not null,
    capability_type text not null check (capability_type in (
        'connector', 'specialist', 'provider', 'local_model', 'mcp', 'tool', 'worker'
    )),
    capability_id text not null,
    operation text not null,
    authorized boolean not null default false,
    checks jsonb not null default '[]'::jsonb,
    reason text not null default '',
    decided_at timestamptz not null default statement_timestamp()
);

alter table private.objective_authorization_decision
    add constraint objective_authorization_decision_objective_fkey
    foreign key (objective_id) references private.objective_intakes(id);

create index if not exists objective_authorization_decision_objective_idx
    on private.objective_authorization_decision(objective_id, decided_at desc);

create index if not exists objective_authorization_decision_capability_idx
    on private.objective_authorization_decision(capability_type, capability_id);

alter table private.objective_authorization_decision enable row level security;
create policy objective_authorization_decision_owner_policy on private.objective_authorization_decision
    for all to authenticated
    using (actor_id = auth.uid() and workspace_id = (select workspace_id from private.objective_intakes where id = objective_id));

commit;
