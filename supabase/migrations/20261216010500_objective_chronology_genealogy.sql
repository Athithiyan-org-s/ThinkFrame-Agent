-- Track upload chronology, project genealogy and past specialist usage.
-- These tables record observable history only; they do not grant execution
-- authority and never rewrite released evidence.
begin;
create table if not exists private.objective_upload_chronology (
    id uuid primary key default gen_random_uuid(),
    workspace_id uuid not null,
    actor_id uuid not null,
    objective_id uuid not null,
    source_id uuid not null,
    source_kind text not null,
    version text not null,
    digest text not null,
    uploaded_at timestamptz not null default statement_timestamp(),
    size_bytes integer not null,
    mime text not null
);

alter table private.objective_upload_chronology
    add constraint objective_upload_chronology_objective_fkey
    foreign key (objective_id) references private.objective_intakes(id);

create index if not exists objective_upload_chronology_objective_idx
    on private.objective_upload_chronology(objective_id, uploaded_at desc);

create index if not exists objective_upload_chronology_workspace_idx
    on private.objective_upload_chronology(workspace_id, actor_id, uploaded_at desc);

alter table private.objective_upload_chronology enable row level security;
create policy objective_upload_chronology_owner_policy on private.objective_upload_chronology
    for all to authenticated
    using (actor_id = auth.uid() and workspace_id = (select workspace_id from private.objective_intakes where id = objective_id));

create table if not exists private.objective_project_genealogy (
    id uuid primary key default gen_random_uuid(),
    workspace_id uuid not null,
    actor_id uuid not null,
    objective_id uuid not null,
    ancestor_objective uuid,
    relationship text not null check (relationship in ('follow_up', 'revision', 'continuation', 'branch', 'synthesis')),
    created_at timestamptz not null default statement_timestamp()
);

alter table private.objective_project_genealogy
    add constraint objective_project_genealogy_objective_fkey
    foreign key (objective_id) references private.objective_intakes(id);

alter table private.objective_project_genealogy
    add constraint objective_project_genealogy_ancestor_fkey
    foreign key (ancestor_objective) references private.objective_intakes(id);

create index if not exists objective_project_genealogy_objective_idx
    on private.objective_project_genealogy(objective_id);

create index if not exists objective_project_genealogy_ancestor_idx
    on private.objective_project_genealogy(ancestor_objective);

alter table private.objective_project_genealogy enable row level security;
create policy objective_project_genealogy_owner_policy on private.objective_project_genealogy
    for all to authenticated
    using (actor_id = auth.uid() and workspace_id = (select workspace_id from private.objective_intakes where id = objective_id));

create table if not exists private.objective_specialist_usage (
    id uuid primary key default gen_random_uuid(),
    workspace_id uuid not null,
    actor_id uuid not null,
    objective_id uuid not null,
    specialist_id text not null,
    role text not null,
    action text not null,
    released boolean not null default false,
    used_at timestamptz not null default statement_timestamp()
);

alter table private.objective_specialist_usage
    add constraint objective_specialist_usage_objective_fkey
    foreign key (objective_id) references private.objective_intakes(id);

create index if not exists objective_specialist_usage_objective_idx
    on private.objective_specialist_usage(objective_id, used_at desc);

create index if not exists objective_specialist_usage_workspace_idx
    on private.objective_specialist_usage(workspace_id, actor_id, used_at desc);

alter table private.objective_specialist_usage enable row level security;
create policy objective_specialist_usage_owner_policy on private.objective_specialist_usage
    for all to authenticated
    using (actor_id = auth.uid() and workspace_id = (select workspace_id from private.objective_intakes where id = objective_id));

commit;
