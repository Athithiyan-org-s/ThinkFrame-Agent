-- Track staged storage bytes attributed to objective roots.
-- Staged bytes are recorded independently of execution grants and do not
-- authorize any model inference or storage write.
begin;
create table if not exists private.objective_staged_storage (
    id uuid primary key default gen_random_uuid(),
    workspace_id uuid not null,
    actor_id uuid not null,
    objective_id uuid not null,
    intake_version integer not null,
    staged_bytes bigint not null check (staged_bytes >= 0),
    attributed_at timestamptz not null default statement_timestamp(),
    source_kind text not null,
    source_id uuid not null,
    digest text not null
);

alter table private.objective_staged_storage
    add constraint objective_staged_storage_objective_fkey
    foreign key (objective_id) references private.objective_intakes(id);

create index if not exists objective_staged_storage_objective_idx
    on private.objective_staged_storage(objective_id, attributed_at desc);

create index if not exists objective_staged_storage_workspace_idx
    on private.objective_staged_storage(workspace_id, actor_id, attributed_at desc);

alter table private.objective_staged_storage enable row level security;
create policy objective_staged_storage_owner_policy on private.objective_staged_storage
    for all to authenticated
    using (actor_id = auth.uid() and workspace_id = (select workspace_id from private.objective_intakes where id = objective_id));

commit;
