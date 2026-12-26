-- Extend objective compaction stages with weighted strategy tracking.
-- Adds weight_strategy and stage_bytes columns for deeper multi-stage
-- compaction support. No existing data is modified.
begin;
alter table private.objective_compaction_stages
    add column if not exists weight_strategy text not null default 'size';

alter table private.objective_compaction_stages
    add column if not exists stage_bytes bigint not null default 0;

commit;
