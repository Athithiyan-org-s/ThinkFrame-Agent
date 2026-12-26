-- Track knowledge/media source bindings for objectives.
-- Advisory only; PostgreSQL admission remains authoritative.
begin;
create table if not exists private.objective_knowledge_media_binding (
    id uuid primary key default gen_random_uuid(),
    workspace_id uuid not null,
    actor_id uuid not null,
    objective_id uuid not null,
    intake_version integer not null,
    binding_type text not null check (binding_type in ('citation', 'memory_reference', 'media_operation', 'knowledge_query')),
    source_id uuid not null,
    source_kind text not null,
    source_version text not null,
    source_digest text not null,
    bound_node_id text,
    bound_at timestamptz not null default statement_timestamp(),
    released boolean not null default false
);

alter table private.objective_knowledge_media_binding
    add constraint objective_knowledge_media_binding_objective_fkey
    foreign key (objective_id) references private.objective_intakes(id);

create index if not exists objective_knowledge_media_binding_objective_idx
    on private.objective_knowledge_media_binding(objective_id, binding_type);

create index if not exists objective_knowledge_media_binding_node_idx
    on private.objective_knowledge_media_binding(bound_node_id);

alter table private.objective_knowledge_media_binding enable row level security;
create policy objective_knowledge_media_binding_owner_policy on private.objective_knowledge_media_binding
    for all to authenticated
    using (actor_id = auth.uid() and workspace_id = (select workspace_id from private.objective_intakes where id = objective_id));

commit;
