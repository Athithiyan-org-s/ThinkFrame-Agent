-- Independent durable query receipt binding and cross-engine media operation admission.
-- Query receipts bind retrieval evidence to an objective without granting execution.
-- Media operation admission checks both local and Gemini engine availability.
begin;
create table if not exists private.objective_query_receipts (
    id uuid primary key default gen_random_uuid(),
    workspace_id uuid not null,
    actor_id uuid not null,
    objective_id uuid not null,
    intake_version integer not null,
    method text not null check (method in ('text', 'vector', 'hybrid')),
    query_digest text not null,
    collection text,
    embedding_version text,
    model_revision text,
    request_digest text,
    vectors_digest text,
    receipt_id uuid,
    bound_at timestamptz not null default statement_timestamp()
);

alter table private.objective_query_receipts
    add constraint objective_query_receipts_objective_fkey
    foreign key (objective_id) references private.objective_intakes(id);

create index if not exists objective_query_receipts_objective_idx
    on private.objective_query_receipts(objective_id, bound_at desc);

alter table private.objective_query_receipts enable row level security;
create policy objective_query_receipts_owner_policy on private.objective_query_receipts
    for all to authenticated
    using (actor_id = auth.uid() and workspace_id = (select workspace_id from private.objective_intakes where id = objective_id));

create table if not exists private.objective_cross_engine_media (
    id uuid primary key default gen_random_uuid(),
    workspace_id uuid not null,
    actor_id uuid not null,
    objective_id uuid not null,
    node_id text not null,
    family text not null,
    engine text not null check (engine in ('local', 'gemini')),
    route_digest text not null,
    source_digest text,
    admitted boolean not null default false,
    admitted_at timestamptz
);

alter table private.objective_cross_engine_media
    add constraint objective_cross_engine_media_objective_fkey
    foreign key (objective_id) references private.objective_intakes(id);

create index if not exists objective_cross_engine_media_objective_idx
    on private.objective_cross_engine_media(objective_id, node_id);

alter table private.objective_cross_engine_media enable row level security;
create policy objective_cross_engine_media_owner_policy on private.objective_cross_engine_media
    for all to authenticated
    using (actor_id = auth.uid() and workspace_id = (select workspace_id from private.objective_intakes where id = objective_id));

commit;
