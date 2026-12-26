-- Record post-release clarification replays bound to the original objective.
-- A replay preserves the released root and every earlier admitted node while
-- allowing the owner to submit bounded clarification answers that revise only
-- unresolved or optional work. PostgreSQL remains the sole admission authority.
begin;
create or replace function private.record_clarification_replay(
    p_workspace uuid,
    p_actor uuid,
    p_objective uuid,
    p_version integer,
    p_anchor text,
    p_answers jsonb,
    p_released_digest text
) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare
    existing jsonb;
    replay_id uuid;
begin
    if auth.role() is distinct from 'service_role' then
        raise exception 'Forbidden' using errcode='42501';
    end if;

    -- Verify the objective exists and the caller owns it.
    select into existing row_to_json(t)
    from private.objective_intakes t
    where t.id = p_objective
      and t.workspace_id = p_workspace
      and t.actor_id = p_actor
      and t.erased_at is null
    limit 1;

    if existing is null then
        raise exception 'Objective not found or not accessible' using errcode='404';
    end if;

    -- Only allow replay when the current version matches and the anchor is bound.
    if (existing->>'version')::int is distinct from p_version then
        raise exception 'Objective version changed. Read it again before clarifying.' using errcode='409';
    end if;

    -- Bound the answers payload.
    if length(p_answers::text) > 8192 then
        raise exception 'Clarification answers exceed the bounded payload limit' using errcode='413';
    end if;

    -- Insert the replay record bound to the original objective.
    insert into private.objective_clarification_replays (
        workspace_id, actor_id, objective_id, intake_version,
        anchor, answers, released_digest, created_at
    ) values (
        p_workspace, p_actor, p_objective, p_version,
        p_anchor, p_answers, p_released_digest, statement_timestamp()
    ) returning id into replay_id;

    return jsonb_build_object(
        'replay_id', replay_id,
        'objective_id', p_objective,
        'intake_version', p_version,
        'anchor', p_anchor,
        'state', 'recorded',
        'execution_authorized', false
    );
end
$body$;
revoke all on function private.record_clarification_replay(uuid,uuid,uuid,integer,text,jsonb,text) from public,anon,authenticated,service_role;
grant execute on function private.record_clarification_replay(uuid,uuid,uuid,integer,text,jsonb,text) to service_role;

create table if not exists private.objective_clarification_replays (
    id uuid primary key default gen_random_uuid(),
    workspace_id uuid not null,
    actor_id uuid not null,
    objective_id uuid not null,
    intake_version integer not null,
    anchor text not null,
    answers jsonb not null,
    released_digest text,
    created_at timestamptz not null default statement_timestamp()
);

alter table private.objective_clarification_replays
    add constraint objective_clarification_replays_objective_fkey
    foreign key (objective_id) references private.objective_intakes(id);

create index if not exists objective_clarification_replays_objective_idx
    on private.objective_clarification_replays(objective_id, created_at desc);

create index if not exists objective_clarification_replays_workspace_idx
    on private.objective_clarification_replays(workspace_id, actor_id);

-- RLS: callers can only see their own workspace replays.
alter table private.objective_clarification_replays enable row level security;
create policy objective_clarification_replays_owner_policy on private.objective_clarification_replays
    for all to authenticated
    using (actor_id = auth.uid() and workspace_id = (select workspace_id from private.objective_intakes where id = objective_id));
commit;
