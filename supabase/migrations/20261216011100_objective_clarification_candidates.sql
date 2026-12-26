-- Track conversation-relative candidate answers for intelligent clarification.
-- Candidates are selected relative to an anchor turn in the conversation,
-- preserving the released root and never rewriting released evidence.
begin;
create table if not exists private.objective_clarification_candidates (
    id uuid primary key default gen_random_uuid(),
    workspace_id uuid not null,
    actor_id uuid not null,
    objective_id uuid not null,
    intake_version integer not null,
    anchor_turn_id uuid not null,
    anchor_turn_timestamp timestamptz not null,
    candidate_turn_id uuid not null,
    candidate_turn_timestamp timestamptz not null,
    candidate_digest text not null,
    candidate_text text not null,
    selected boolean not null default false,
    selected_at timestamptz,
    created_at timestamptz not null default statement_timestamp()
);

alter table private.objective_clarification_candidates
    add constraint objective_clarification_candidates_objective_fkey
    foreign key (objective_id) references private.objective_intakes(id);

create index if not exists objective_clarification_candidates_objective_idx
    on private.objective_clarification_candidates(objective_id, created_at desc);

create index if not exists objective_clarification_candidates_anchor_idx
    on private.objective_clarification_candidates(anchor_turn_id);

alter table private.objective_clarification_candidates enable row level security;
create policy objective_clarification_candidates_owner_policy on private.objective_clarification_candidates
    for all to authenticated
    using (actor_id = auth.uid() and workspace_id = (select workspace_id from private.objective_intakes where id = objective_id));

commit;
