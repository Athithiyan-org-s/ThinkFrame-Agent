-- Track multi-stage compaction groups and specialist alternatives.
-- Compaction groups are bounded alternatives offered during revision; they do
-- not grant execution or rewrite released evidence.
begin;
create table if not exists private.objective_compaction_stages (
    id uuid primary key default gen_random_uuid(),
    workspace_id uuid not null,
    actor_id uuid not null,
    objective_id uuid not null,
    intake_version integer not null,
    stage_index integer not null check (stage_index >= 0),
    method text not null,
    groups jsonb not null,
    omitted jsonb not null default '[]'::jsonb,
    alternatives jsonb not null default '[]'::jsonb,
    requires_revision boolean not null default true,
    created_at timestamptz not null default statement_timestamp()
);

alter table private.objective_compaction_stages
    add constraint objective_compaction_stages_objective_fkey
    foreign key (objective_id) references private.objective_intakes(id);

create index if not exists objective_compaction_stages_objective_idx
    on private.objective_compaction_stages(objective_id, stage_index);

alter table private.objective_compaction_stages enable row level security;
create policy objective_compaction_stages_owner_policy on private.objective_compaction_stages
    for all to authenticated
    using (actor_id = auth.uid() and workspace_id = (select workspace_id from private.objective_intakes where id = objective_id));

create table if not exists private.objective_specialist_alternatives (
    id uuid primary key default gen_random_uuid(),
    workspace_id uuid not null,
    actor_id uuid not null,
    objective_id uuid not null,
    node_id text not null,
    role text not null,
    model text,
    reason text not null,
    selected boolean not null default false,
    created_at timestamptz not null default statement_timestamp()
);

alter table private.objective_specialist_alternatives
    add constraint objective_specialist_alternatives_objective_fkey
    foreign key (objective_id) references private.objective_intakes(id);

create index if not exists objective_specialist_alternatives_objective_idx
    on private.objective_specialist_alternatives(objective_id, node_id);

alter table private.objective_specialist_alternatives enable row level security;
create policy objective_specialist_alternatives_owner_policy on private.objective_specialist_alternatives
    for all to authenticated
    using (actor_id = auth.uid() and workspace_id = (select workspace_id from private.objective_intakes where id = objective_id));

commit;
