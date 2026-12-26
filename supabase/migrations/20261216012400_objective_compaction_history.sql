-- Track context compaction, prioritization, and convergence.
-- Advisory only; PostgreSQL admission remains authoritative.
begin;
create table if not exists private.objective_compaction_history (
    id uuid primary key default gen_random_uuid(),
    workspace_id uuid not null,
    actor_id uuid not null,
    objective_id uuid not null,
    intake_version integer not null,
    stage_index integer not null,
    method text not null,
    tokens_before bigint not null,
    tokens_after bigint not null,
    sources_kept integer not null,
    sources_compacted integer not null,
    converged boolean not null default false,
    created_at timestamptz not null default statement_timestamp()
);

alter table private.objective_compaction_history
    add constraint objective_compaction_history_objective_fkey
    foreign key (objective_id) references private.objective_intakes(id);

create index if not exists objective_compaction_history_objective_idx
    on private.objective_compaction_history(objective_id, stage_index);

alter table private.objective_compaction_history enable row level security;
create policy objective_compaction_history_owner_policy on private.objective_compaction_history
    for all to authenticated
    using (actor_id = auth.uid() and workspace_id = (select workspace_id from private.objective_intakes where id = objective_id));

commit;
