-- Multi-agent team coordination for Phase 13.
-- Advisory only; PostgreSQL admission remains authoritative.
begin;

-- Team definitions stored for replay and recovery.
create table if not exists private.agent_teams (
    id uuid primary key,
    workspace_id uuid not null,
    actor_id uuid not null,
    objective_digest text not null check (objective_digest ~ '^[0-9a-f]{64}$'),
    shared_budget_bytes bigint not null check (shared_budget_bytes >= 1024 and shared_budget_bytes <= 1048576),
    total_step_limit integer not null check (total_step_limit >= 1 and total_step_limit <= 100),
    allow_parallel boolean not null default false,
    require_consent boolean not null default true,
    created_at timestamptz not null default statement_timestamp(),
    expires_at timestamptz,
    state text not null check (state in ('pending','running','completed','failed','cancelled','blocked')) default 'pending'
);

alter table private.agent_teams
    add constraint agent_teams_workspace_fkey foreign key (workspace_id) references public.workspaces(id);

create index if not exists agent_teams_workspace_idx on private.agent_teams(workspace_id, created_at desc);
create index if not exists agent_teams_actor_idx on private.agent_teams(actor_id, created_at desc);

alter table private.agent_teams enable row level security;
create policy agent_teams_owner_policy on private.agent_teams
    for all to authenticated using (actor_id = auth.uid());

-- Team member definitions with role, capabilities and authorization state.
create table if not exists private.agent_team_members (
    id uuid primary key,
    team_id uuid not null references private.agent_teams(id) on delete cascade,
    member_id text not null check (member_id ~ '^[a-z][a-z0-9_-]{0,39}$'),
    role text not null check (role in ('coordinator','planner','reasoning','research','coding','data_analysis','knowledge','browser','computer_interaction','document','media','review','verification','final_synthesis')),
    capabilities text[] not null default '{}',
    max_steps integer not null check (max_steps >= 1 and max_steps <= 25),
    max_output_bytes integer not null check (max_output_bytes >= 1 and max_output_bytes <= 8192),
    parallelism integer not null check (parallelism >= 1 and parallelism <= 4),
    authorization_state text not null check (authorization_state in ('pending','authorized','revoked')) default 'pending',
    released_at timestamptz,
    completed_at timestamptz,
    unique (team_id, member_id)
);

alter table private.agent_team_members
    add constraint agent_team_members_team_fkey foreign key (team_id) references private.agent_teams(id) on delete cascade;

create index if not exists agent_team_members_team_idx on private.agent_team_members(team_id, member_id);

alter table private.agent_team_members enable row level security;
create policy agent_team_members_owner_policy on private.agent_team_members
    for all to authenticated using (exists (select 1 from private.agent_teams t where t.id=team_id and t.actor_id=auth.uid()));

-- Team execution results per member.
create table if not exists private.agent_team_results (
    id uuid primary key,
    team_id uuid not null references private.agent_teams(id) on delete cascade,
    member_id text not null,
    output text not null check (length(output) <= 8192),
    units_consumed bigint not null check (units_consumed >= 0),
    completed_at timestamptz not null default statement_timestamp(),
    failed boolean not null default false
);

alter table private.agent_team_results
    add constraint agent_team_results_team_fkey foreign key (team_id) references private.agent_teams(id) on delete cascade;

create index if not exists agent_team_results_team_idx on private.agent_team_results(team_id, completed_at desc);

alter table private.agent_team_results enable row level security;
create policy agent_team_results_owner_policy on private.agent_team_results
    for all to authenticated using (exists (select 1 from private.agent_teams t where t.id=team_id and t.actor_id=auth.uid()));

-- Register teams function.
create function private.register_agent_team_impl(
    p_workspace uuid,
    p_actor uuid,
    p_id uuid,
    p_members jsonb,
    p_objective_digest text,
    p_shared_budget_bytes bigint,
    p_total_step_limit integer,
    p_allow_parallel boolean,
    p_require_consent boolean
) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare
    existing jsonb;
    team_id uuid;
    member_count integer;
    total_steps integer := 0;
    total_output integer := 0;
    member_record jsonb;
begin
    if auth.role() is distinct from 'service_role' then
        raise exception 'Forbidden' using errcode='42501';
    end if;

    select into existing row_to_json(w)
    from public.workspace_members w
    where w.workspace_id = p_workspace and w.user_id = p_actor and w.status = 'active' and w.role <> 'viewer'
    limit 1;

    if existing is null then
        raise exception 'Workspace not found or not accessible' using errcode='P0002';
    end if;

    select count(*) into member_count from jsonb_array_elements(p_members) as m(member);

    if member_count < 1 or member_count > 8 then
        raise exception 'Team must have between 1 and 8 members' using errcode='22023';
    end if;

    for member_record in select value from jsonb_array_elements(p_members) as m(member) loop
        total_steps := total_steps + (member->>'max_steps')::integer;
        total_output := total_output + (member->>'max_output_bytes')::integer;
    end loop;

    if total_steps > p_total_step_limit then
        raise exception 'Team step limit exceeded' using errcode='22023';
    end if;

    if total_output > p_shared_budget_bytes then
        raise exception 'Team output budget exceeded' using errcode='22023';
    end if;

    team_id := p_id;

    insert into private.agent_teams (id, workspace_id, actor_id, objective_digest,
        shared_budget_bytes, total_step_limit, allow_parallel, require_consent, state, created_at)
    values (p_id, p_workspace, p_actor, p_objective_digest, p_shared_budget_bytes,
        p_total_step_limit, p_allow_parallel, p_require_consent, 'pending', statement_timestamp());

    for member_record in select value from jsonb_array_elements(p_members) as m(member) loop
        insert into private.agent_team_members (id, team_id, member_id, role, capabilities,
            max_steps, max_output_bytes, parallelism, authorization_state)
        values (gen_random_uuid(), p_id,
            member->>'member_id',
            member->>'role',
            member->'capabilities',
            (member->>'max_steps')::integer,
            (member->>'max_output_bytes')::integer,
            (member->>'parallelism')::integer,
            'pending');
    end loop;

    return jsonb_build_object(
        'team_id', p_id,
        'workspace_id', p_workspace,
        'actor_id', p_actor,
        'state', 'pending',
        'member_count', member_count,
        'total_steps', total_steps,
        'total_output', total_output,
        'shared_budget_bytes', p_shared_budget_bytes,
        'total_step_limit', p_total_step_limit,
        'created_at', statement_timestamp()
    );
end
$body$;
revoke all on function private.register_agent_team_impl(uuid,uuid,uuid,jsonb,text,bigint,integer,boolean,boolean) from public,anon,authenticated,service_role;
grant execute on function private.register_agent_team_impl(uuid,uuid,uuid,jsonb,text,bigint,integer,boolean,boolean) to service_role;

create function public.register_agent_team(p_id uuid,p_workspace uuid,p_actor uuid,p_members jsonb,p_objective_digest text,p_shared_budget_bytes bigint,p_total_step_limit integer,p_allow_parallel boolean,p_require_consent boolean)
returns jsonb language sql security invoker set search_path='' as $$
select private.register_agent_team_impl(p_workspace, p_actor, p_id, p_members, p_objective_digest, p_shared_budget_bytes, p_total_step_limit, p_allow_parallel, p_require_consent)
$$;
revoke all on function public.register_agent_team(uuid,uuid,uuid,jsonb,text,bigint,integer,boolean,boolean) from public,anon,authenticated,service_role;
grant execute on function public.register_agent_team(uuid,uuid,uuid,jsonb,text,bigint,integer,boolean,boolean) to service_role;

-- Authorize a team member for execution.
create function private.authorize_agent_team_member_impl(
    p_workspace uuid,
    p_actor uuid,
    p_team_id uuid,
    p_member_id text,
    p_role text,
    p_content_digest text
) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare
    existing jsonb;
    member_record jsonb;
begin
    if auth.role() is distinct from 'service_role' then
        raise exception 'Forbidden' using errcode='42501';
    end if;

    select into existing row_to_json(t)
    from private.agent_teams t
    where t.id = p_team_id and t.workspace_id = p_workspace and t.actor_id = p_actor
    limit 1;

    if existing is null then
        raise exception 'Team not found or not accessible' using errcode='P0002';
    end if;

    update private.agent_team_members
    set authorization_state = 'authorized', released_at = statement_timestamp()
    where team_id = p_team_id and member_id = p_member_id and role = p_role
      and authorization_state = 'pending';

    if not found then
        raise exception 'Team member not found or already authorized' using errcode='P0002';
    end if;

    return jsonb_build_object(
        'team_id', p_team_id,
        'member_id', p_member_id,
        'role', p_role,
        'authorization_state', 'authorized',
        'released_at', statement_timestamp()
    );
end
$body$;
revoke all on function private.authorize_agent_team_member_impl(uuid,uuid,uuid,text,text,text) from public,anon,authenticated,service_role;
grant execute on function private.authorize_agent_team_member_impl(uuid,uuid,uuid,text,text,text) to service_role;

create function public.authorize_agent_team_member(p_id uuid,p_workspace uuid,p_actor uuid,p_member_id text,p_role text,p_content_digest text)
returns jsonb language sql security invoker set search_path='' as $$
select private.authorize_agent_team_member_impl(p_workspace, p_actor, p_id, p_member_id, p_role, p_content_digest)
$$;
revoke all on function public.authorize_agent_team_member(uuid,uuid,uuid,text,text,text) from public,anon,authenticated,service_role;
grant execute on function public.authorize_agent_team_member(uuid,uuid,uuid,text,text,text) to service_role;

commit;
