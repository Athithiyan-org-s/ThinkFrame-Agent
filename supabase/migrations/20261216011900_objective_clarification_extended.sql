-- Track cross-turn clarification candidates for intelligent clarification.
-- Candidates are discovered from conversation history, ranked by relevance,
-- and bound to objectives without granting execution authority.
begin;
create table if not exists private.objective_clarification_candidates_ext (
    id uuid primary key default gen_random_uuid(),
    workspace_id uuid not null,
    actor_id uuid not null,
    objective_id uuid not null,
    intake_version integer not null,
    anchor_turn_id uuid not null,
    candidate_turn_id uuid not null,
    candidate_text_digest text not null,
    candidate_text_preview text not null,
    relevance_score numeric(4,3) not null default 0,
    recency_score numeric(4,3) not null default 0,
    semantic_score numeric(4,3) not null default 0,
    ambiguity_score numeric(4,3) not null default 0,
    combined_score numeric(4,3) not null default 0,
    selected boolean not null default false,
    corrected boolean not null default false,
    invalidated boolean not null default false,
    invalidation_reason text,
    selected_at timestamptz,
    corrected_at timestamptz,
    invalidated_at timestamptz,
    created_at timestamptz not null default statement_timestamp()
);

alter table private.objective_clarification_candidates_ext
    add constraint objective_clarification_candidates_ext_objective_fkey
    foreign key (objective_id) references private.objective_intakes(id);

create index if not exists objective_clarification_candidates_ext_objective_idx
    on private.objective_clarification_candidates_ext(objective_id, created_at desc);

create index if not exists objective_clarification_candidates_ext_anchor_idx
    on private.objective_clarification_candidates_ext(anchor_turn_id);

create index if not exists objective_clarification_candidates_ext_candidate_idx
    on private.objective_clarification_candidates_ext(candidate_turn_id);

alter table private.objective_clarification_candidates_ext enable row level security;
create policy objective_clarification_candidates_ext_owner_policy on private.objective_clarification_candidates_ext
    for all to authenticated
    using (actor_id = auth.uid() and workspace_id = (select workspace_id from private.objective_intakes where id = objective_id));

-- Track clarification history for objectives.
create table if not exists private.objective_clarification_history (
    id uuid primary key default gen_random_uuid(),
    workspace_id uuid not null,
    actor_id uuid not null,
    objective_id uuid not null,
    intake_version integer not null,
    clarification_type text not null check (clarification_type in ('post_release', 'cross_turn', 'candidate_selection', 'candidate_correction', 'candidate_invalidation', 'replan')),
    anchor_turn_id uuid,
    candidate_turn_id uuid,
    answers jsonb not null default '[]'::jsonb,
    replanned boolean not null default false,
    created_at timestamptz not null default statement_timestamp()
);

alter table private.objective_clarification_history
    add constraint objective_clarification_history_objective_fkey
    foreign key (objective_id) references private.objective_intakes(id);

create index if not exists objective_clarification_history_objective_idx
    on private.objective_clarification_history(objective_id, created_at desc);

alter table private.objective_clarification_history enable row level security;
create policy objective_clarification_history_owner_policy on private.objective_clarification_history
    for all to authenticated
    using (actor_id = auth.uid() and workspace_id = (select workspace_id from private.objective_intakes where id = objective_id));

commit;
