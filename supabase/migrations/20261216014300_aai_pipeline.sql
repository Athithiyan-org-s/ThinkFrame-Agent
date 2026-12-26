-- AAI Pipeline tables for AAI-02/03/04.
-- Advisory only; PostgreSQL admission remains authoritative.
begin;

-- Structured plans with validation status.
create table if not exists private.aai_structured_plans (
    id uuid primary key default gen_random_uuid(),
    workspace_id uuid not null,
    actor_id uuid not null,
    objective_id uuid not null,
    plan_id uuid not null unique,
    steps jsonb not null default '[]'::jsonb,
    dependencies jsonb not null default '{}'::jsonb,
    total_estimated_tokens integer not null default 0,
    total_estimated_vram_mb integer not null default 0,
    status text not null check (status in ('draft','validated','executing','completed','failed','replanning')) default 'draft',
    intent_complexity text not null check (intent_complexity in ('simple','moderate','complex')),
    intent_required_capabilities text[] not null default '{}',
    intent_estimated_steps integer not null default 0,
    intent_estimated_tokens integer not null default 0,
    intent_estimated_vram_mb integer not null default 0,
    intent_confidence double precision not null default 0,
    intent_reasoning text,
    created_at timestamptz not null default statement_timestamp(),
    updated_at timestamptz not null default statement_timestamp()
);

alter table private.aai_structured_plans
    add constraint aai_structured_plans_workspace_fkey foreign key (workspace_id) references private.workspaces(id);

create index if not exists aai_structured_plans_workspace_idx on private.aai_structured_plans(workspace_id, actor_id, created_at desc);
create index if not exists aai_structured_plans_objective_idx on private.aai_structured_plans(objective_id);
create index if not exists aai_structured_plans_status_idx on private.aai_structured_plans(status);

alter table private.aai_structured_plans enable row level security;
create policy aai_structured_plans_owner_policy on private.aai_structured_plans
    for all to authenticated using (actor_id = auth.uid());

-- Plan revisions for audit trail.
create table if not exists private.aai_plan_revisions (
    id uuid primary key default gen_random_uuid(),
    workspace_id uuid not null,
    actor_id uuid not null,
    plan_id uuid not null,
    revision_number integer not null check (revision_number >= 1),
    steps jsonb not null default '[]'::jsonb,
    dependencies jsonb not null default '{}'::jsonb,
    changed_by text not null,
    change_reason text not null,
    created_at timestamptz not null default statement_timestamp()
);

alter table private.aai_plan_revisions
    add constraint aai_plan_revisions_workspace_fkey foreign key (workspace_id) references private.workspaces(id);

create index if not exists aai_plan_revisions_plan_idx on private.aai_plan_revisions(plan_id, revision_number desc);

alter table private.aai_plan_revisions enable row level security;
create policy aai_plan_revisions_owner_policy on private.aai_plan_revisions
    for all to authenticated using (actor_id = auth.uid());

-- Agent identities for plan execution.
create table if not exists private.aai_agent_identities (
    id uuid primary key default gen_random_uuid(),
    workspace_id uuid not null,
    actor_id uuid not null,
    plan_id uuid not null,
    agent_id text not null,
    role text not null,
    capabilities text[] not null default '{}',
    assigned_steps text[] not null default '{}',
    budget_tokens integer not null default 0,
    budget_vram_mb integer not null default 0,
    created_at timestamptz not null default statement_timestamp()
);

alter table private.aai_agent_identities
    add constraint aai_agent_identities_workspace_fkey foreign key (workspace_id) references private.workspaces(id);

create index if not exists aai_agent_identities_plan_idx on private.aai_agent_identities(plan_id);

alter table private.aai_agent_identities enable row level security;
create policy aai_agent_identities_owner_policy on private.aai_agent_identities
    for all to authenticated using (actor_id = auth.uid());

-- Dependency graphs for plan execution.
create table if not exists private.aai_dependency_graphs (
    id uuid primary key default gen_random_uuid(),
    workspace_id uuid not null,
    actor_id uuid not null,
    plan_id uuid not null,
    nodes jsonb not null default '{}'::jsonb,
    edges jsonb not null default '[]'::jsonb,
    topological_order text[] not null default '{}',
    created_at timestamptz not null default statement_timestamp()
);

alter table private.aai_dependency_graphs
    add constraint aai_dependency_graphs_workspace_fkey foreign key (workspace_id) references private.workspaces(id);

create index if not exists aai_dependency_graphs_plan_idx on private.aai_dependency_graphs(plan_id);

alter table private.aai_dependency_graphs enable row level security;
create policy aai_dependency_graphs_owner_policy on private.aai_dependency_graphs
    for all to authenticated using (actor_id = auth.uid());

-- Root budgets for plan execution.
create table if not exists private.aai_root_budgets (
    id uuid primary key default gen_random_uuid(),
    workspace_id uuid not null,
    actor_id uuid not null,
    plan_id uuid not null,
    budget_id uuid not null unique,
    total_tokens integer not null default 0,
    total_vram_mb integer not null default 0,
    allocated_tokens integer not null default 0,
    allocated_vram_mb integer not null default 0,
    shared_reserve_tokens integer not null default 0,
    shared_reserve_vram_mb integer not null default 0,
    created_at timestamptz not null default statement_timestamp(),
    updated_at timestamptz not null default statement_timestamp()
);

alter table private.aai_root_budgets
    add constraint aai_root_budgets_workspace_fkey foreign key (workspace_id) references private.workspaces(id);

create index if not exists aai_root_budgets_plan_idx on private.aai_root_budgets(plan_id);

alter table private.aai_root_budgets enable row level security;
create policy aai_root_budgets_owner_policy on private.aai_root_budgets
    for all to authenticated using (actor_id = auth.uid());

-- Intent assessments for objectives.
create table if not exists private.aai_intent_assessments (
    id uuid primary key default gen_random_uuid(),
    workspace_id uuid not null,
    actor_id uuid not null,
    objective_id uuid not null,
    complexity text not null check (complexity in ('simple','moderate','complex')),
    required_capabilities text[] not null default '{}',
    estimated_steps integer not null default 0,
    estimated_tokens integer not null default 0,
    estimated_vram_mb integer not null default 0,
    confidence double precision not null check (confidence >= 0 and confidence <= 1),
    reasoning text,
    assessed_at timestamptz not null default statement_timestamp()
);

alter table private.aai_intent_assessments
    add constraint aai_intent_assessments_workspace_fkey foreign key (workspace_id) references private.workspaces(id);

create index if not exists aai_intent_assessments_objective_idx on private.aai_intent_assessments(objective_id);

alter table private.aai_intent_assessments enable row level security;
create policy aai_intent_assessments_owner_policy on private.aai_intent_assessments
    for all to authenticated using (actor_id = auth.uid());

-- Plan validation results.
create table if not exists private.aai_plan_validations (
    id uuid primary key default gen_random_uuid(),
    workspace_id uuid not null,
    actor_id uuid not null,
    plan_id uuid not null,
    valid boolean not null,
    errors jsonb not null default '[]'::jsonb,
    warnings jsonb not null default '[]'::jsonb,
    validated_at timestamptz not null default statement_timestamp()
);

alter table private.aai_plan_validations
    add constraint aai_plan_validations_workspace_fkey foreign key (workspace_id) references private.workspaces(id);

create index if not exists aai_plan_validations_plan_idx on private.aai_plan_validations(plan_id);

alter table private.aai_plan_validations enable row level security;
create policy aai_plan_validations_owner_policy on private.aai_plan_validations
    for all to authenticated using (actor_id = auth.uid());

-- Record intent assessment.
create function private.record_intent_assessment_impl(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_objective_id uuid,
    p_complexity text,
    p_required_capabilities text[],
    p_estimated_steps integer,
    p_estimated_tokens integer,
    p_estimated_vram_mb integer,
    p_confidence double precision,
    p_reasoning text
) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare
    assessment_id uuid;
begin
    if auth.role() is distinct from 'service_role' then
        raise exception 'Forbidden' using errcode='42501';
    end if;

    if p_complexity not in ('simple','moderate','complex') then
        raise exception 'Invalid complexity' using errcode='422';
    end if;

    if p_confidence < 0 or p_confidence > 1 then
        raise exception 'Confidence must be between 0 and 1' using errcode='422';
    end if;

    assessment_id := gen_random_uuid();

    insert into private.aai_intent_assessments (
        id, workspace_id, actor_id, objective_id, complexity,
        required_capabilities, estimated_steps, estimated_tokens,
        estimated_vram_mb, confidence, reasoning, assessed_at
    ) values (
        assessment_id, p_workspace, p_actor, p_objective_id, p_complexity,
        p_required_capabilities, p_estimated_steps, p_estimated_tokens,
        p_estimated_vram_mb, p_confidence, p_reasoning, statement_timestamp()
    );

    return jsonb_build_object(
        'assessment_id', assessment_id,
        'workspace_id', p_workspace,
        'actor_id', p_actor,
        'objective_id', p_objective_id,
        'complexity', p_complexity,
        'estimated_steps', p_estimated_steps,
        'state', 'recorded'
    );
end
$body$;
revoke all on function private.record_intent_assessment_impl(uuid,uuid,uuid,uuid,text,text[],integer,integer,integer,double precision,text) from public,anon,authenticated,service_role;
grant execute on function private.record_intent_assessment_impl(uuid,uuid,uuid,uuid,text,text[],integer,integer,integer,double precision,text) to service_role;

create function public.record_intent_assessment(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_objective_id uuid,
    p_complexity text,
    p_required_capabilities text[],
    p_estimated_steps integer,
    p_estimated_tokens integer,
    p_estimated_vram_mb integer,
    p_confidence double precision,
    p_reasoning text
) returns jsonb
language sql security invoker set search_path='' as $$
select private.record_intent_assessment_impl(
    p_id, p_workspace, p_actor, p_objective_id, p_complexity,
    p_required_capabilities, p_estimated_steps, p_estimated_tokens,
    p_estimated_vram_mb, p_confidence, p_reasoning
);
$$;
revoke all on function public.record_intent_assessment(uuid,uuid,uuid,uuid,text,text[],integer,integer,integer,double precision,text) from public,anon,authenticated,service_role;
grant execute on function public.record_intent_assessment(uuid,uuid,uuid,uuid,text,text[],integer,integer,integer,double precision,text) to authenticated;


-- Record structured plan.
create function private.record_structured_plan_impl(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_objective_id uuid,
    p_plan_id uuid,
    p_steps jsonb,
    p_dependencies jsonb,
    p_total_estimated_tokens integer,
    p_total_estimated_vram_mb integer,
    p_status text,
    p_intent_complexity text,
    p_intent_required_capabilities text[],
    p_intent_estimated_steps integer,
    p_intent_estimated_tokens integer,
    p_intent_estimated_vram_mb integer,
    p_intent_confidence double precision,
    p_intent_reasoning text
) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare
    plan_id uuid;
begin
    if auth.role() is distinct from 'service_role' then
        raise exception 'Forbidden' using errcode='42501';
    end if;

    if p_status not in ('draft','validated','executing','completed','failed','replanning') then
        raise exception 'Invalid status' using errcode='422';
    end if;

    if p_intent_complexity not in ('simple','moderate','complex') then
        raise exception 'Invalid complexity' using errcode='422';
    end if;

    if p_intent_confidence < 0 or p_intent_confidence > 1 then
        raise exception 'Confidence must be between 0 and 1' using errcode='422';
    end if;

    insert into private.aai_structured_plans (
        id, workspace_id, actor_id, objective_id, plan_id, steps, dependencies,
        total_estimated_tokens, total_estimated_vram_mb, status,
        intent_complexity, intent_required_capabilities, intent_estimated_steps,
        intent_estimated_tokens, intent_estimated_vram_mb, intent_confidence,
        intent_reasoning, created_at, updated_at
    ) values (
        gen_random_uuid(), p_workspace, p_actor, p_objective_id, p_plan_id, p_steps, p_dependencies,
        p_total_estimated_tokens, p_total_estimated_vram_mb, p_status,
        p_intent_complexity, p_intent_required_capabilities, p_intent_estimated_steps,
        p_intent_estimated_tokens, p_intent_estimated_vram_mb, p_intent_confidence,
        p_intent_reasoning, statement_timestamp(), statement_timestamp()
    ) returning id into plan_id;

    return jsonb_build_object(
        'plan_id', plan_id,
        'workspace_id', p_workspace,
        'actor_id', p_actor,
        'objective_id', p_objective_id,
        'plan_id_str', p_plan_id,
        'status', p_status,
        'state', 'recorded'
    );
end
$body$;
revoke all on function private.record_structured_plan_impl(uuid,uuid,uuid,uuid,uuid,jsonb,jsonb,integer,integer,text,text,text[],integer,integer,double precision,text) from public,anon,authenticated,service_role;
grant execute on function private.record_structured_plan_impl(uuid,uuid,uuid,uuid,uuid,jsonb,jsonb,integer,integer,text,text,text[],integer,integer,double precision,text) to service_role;

create function public.record_structured_plan(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_objective_id uuid,
    p_plan_id uuid,
    p_steps jsonb,
    p_dependencies jsonb,
    p_total_estimated_tokens integer,
    p_total_estimated_vram_mb integer,
    p_status text,
    p_intent_complexity text,
    p_intent_required_capabilities text[],
    p_intent_estimated_steps integer,
    p_intent_estimated_tokens integer,
    p_intent_estimated_vram_mb integer,
    p_intent_confidence double precision,
    p_intent_reasoning text
) returns jsonb
language sql security invoker set search_path='' as $$
select private.record_structured_plan_impl(
    p_id, p_workspace, p_actor, p_objective_id, p_plan_id, p_steps, p_dependencies,
    p_total_estimated_tokens, p_total_estimated_vram_mb, p_status,
    p_intent_complexity, p_intent_required_capabilities, p_intent_estimated_steps,
    p_intent_estimated_tokens, p_intent_estimated_vram_mb, p_intent_confidence,
    p_intent_reasoning
);
$$;
revoke all on function public.record_structured_plan(uuid,uuid,uuid,uuid,uuid,jsonb,jsonb,integer,integer,text,text,text[],integer,integer,double precision,text) from public,anon,authenticated,service_role;
grant execute on function public.record_structured_plan(uuid,uuid,uuid,uuid,uuid,jsonb,jsonb,integer,integer,text,text,text[],integer,integer,double precision,text) to authenticated;


-- Record plan revision.
create function private.record_plan_revision_impl(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_plan_id uuid,
    p_revision_number integer,
    p_steps jsonb,
    p_dependencies jsonb,
    p_changed_by text,
    p_change_reason text
) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare
    revision_id uuid;
begin
    if auth.role() is distinct from 'service_role' then
        raise exception 'Forbidden' using errcode='42501';
    end if;

    if p_revision_number < 1 then
        raise exception 'Revision number must be >= 1' using errcode='422';
    end if;

    revision_id := gen_random_uuid();

    insert into private.aai_plan_revisions (
        id, workspace_id, actor_id, plan_id, revision_number,
        steps, dependencies, changed_by, change_reason, created_at
    ) values (
        revision_id, p_workspace, p_actor, p_plan_id, p_revision_number,
        p_steps, p_dependencies, p_changed_by, p_change_reason, statement_timestamp()
    );

    return jsonb_build_object(
        'revision_id', revision_id,
        'plan_id', p_plan_id,
        'revision_number', p_revision_number,
        'state', 'recorded'
    );
end
$body$;
revoke all on function private.record_plan_revision_impl(uuid,uuid,uuid,uuid,integer,jsonb,jsonb,text,text) from public,anon,authenticated,service_role;
grant execute on function private.record_plan_revision_impl(uuid,uuid,uuid,uuid,integer,jsonb,jsonb,text,text) to service_role;

create function public.record_plan_revision(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_plan_id uuid,
    p_revision_number integer,
    p_steps jsonb,
    p_dependencies jsonb,
    p_changed_by text,
    p_change_reason text
) returns jsonb
language sql security invoker set search_path='' as $$
select private.record_plan_revision_impl(p_id, p_workspace, p_actor, p_plan_id, p_revision_number, p_steps, p_dependencies, p_changed_by, p_change_reason)
$$;
revoke all on function public.record_plan_revision(uuid,uuid,uuid,uuid,integer,jsonb,jsonb,text,text) from public,anon,authenticated,service_role;
grant execute on function public.record_plan_revision(uuid,uuid,uuid,uuid,integer,jsonb,jsonb,text,text) to authenticated;


-- Record agent identity.
create function private.record_agent_identity_impl(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_plan_id uuid,
    p_agent_id text,
    p_role text,
    p_capabilities text[],
    p_assigned_steps text[],
    p_budget_tokens integer,
    p_budget_vram_mb integer
) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare
    identity_id uuid;
begin
    if auth.role() is distinct from 'service_role' then
        raise exception 'Forbidden' using errcode='42501';
    end if;

    identity_id := gen_random_uuid();

    insert into private.aai_agent_identities (
        id, workspace_id, actor_id, plan_id, agent_id, role,
        capabilities, assigned_steps, budget_tokens, budget_vram_mb, created_at
    ) values (
        identity_id, p_workspace, p_actor, p_plan_id, p_agent_id, p_role,
        p_capabilities, p_assigned_steps, p_budget_tokens, p_budget_vram_mb, statement_timestamp()
    );

    return jsonb_build_object(
        'identity_id', identity_id,
        'plan_id', p_plan_id,
        'agent_id', p_agent_id,
        'role', p_role,
        'state', 'recorded'
    );
end
$body$;
revoke all on function private.record_agent_identity_impl(uuid,uuid,uuid,uuid,text,text,text[],text[],integer,integer) from public,anon,authenticated,service_role;
grant execute on function private.record_agent_identity_impl(uuid,uuid,uuid,uuid,text,text,text[],text[],integer,integer) to service_role;

create function public.record_agent_identity(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_plan_id uuid,
    p_agent_id text,
    p_role text,
    p_capabilities text[],
    p_assigned_steps text[],
    p_budget_tokens integer,
    p_budget_vram_mb integer
) returns jsonb
language sql security invoker set search_path='' as $$
select private.record_agent_identity_impl(p_id, p_workspace, p_actor, p_plan_id, p_agent_id, p_role, p_capabilities, p_assigned_steps, p_budget_tokens, p_budget_vram_mb)
$$;
revoke all on function public.record_agent_identity(uuid,uuid,uuid,uuid,text,text,text[],text[],integer,integer) from public,anon,authenticated,service_role;
grant execute on function public.record_agent_identity(uuid,uuid,uuid,uuid,text,text,text[],text[],integer,integer) to authenticated;


-- Record dependency graph.
create function private.record_dependency_graph_impl(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_plan_id uuid,
    p_nodes jsonb,
    p_edges jsonb,
    p_topological_order text[]
) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare
    graph_id uuid;
begin
    if auth.role() is distinct from 'service_role' then
        raise exception 'Forbidden' using errcode='42501';
    end if;

    graph_id := gen_random_uuid();

    insert into private.aai_dependency_graphs (
        id, workspace_id, actor_id, plan_id, nodes, edges, topological_order, created_at
    ) values (
        graph_id, p_workspace, p_actor, p_plan_id, p_nodes, p_edges, p_topological_order, statement_timestamp()
    );

    return jsonb_build_object(
        'graph_id', graph_id,
        'plan_id', p_plan_id,
        'node_count', jsonb_array_length(p_edges),
        'state', 'recorded'
    );
end
$body$;
revoke all on function private.record_dependency_graph_impl(uuid,uuid,uuid,uuid,jsonb,jsonb,text[]) from public,anon,authenticated,service_role;
grant execute on function private.record_dependency_graph_impl(uuid,uuid,uuid,uuid,jsonb,jsonb,text[]) to service_role;

create function public.record_dependency_graph(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_plan_id uuid,
    p_nodes jsonb,
    p_edges jsonb,
    p_topological_order text[]
) returns jsonb
language sql security invoker set search_path='' as $$
select private.record_dependency_graph_impl(p_id, p_workspace, p_actor, p_plan_id, p_nodes, p_edges, p_topological_order)
$$;
revoke all on function public.record_dependency_graph(uuid,uuid,uuid,uuid,jsonb,jsonb,text[]) from public,anon,authenticated,service_role;
grant execute on function public.record_dependency_graph(uuid,uuid,uuid,uuid,jsonb,jsonb,text[]) to authenticated;


-- Record root budget.
create function private.record_root_budget_impl(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_plan_id uuid,
    p_budget_id uuid,
    p_total_tokens integer,
    p_total_vram_mb integer,
    p_allocated_tokens integer,
    p_allocated_vram_mb integer,
    p_shared_reserve_tokens integer,
    p_shared_reserve_vram_mb integer
) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare
    budget_id uuid;
begin
    if auth.role() is distinct from 'service_role' then
        raise exception 'Forbidden' using errcode='42501';
    end if;

    budget_id := gen_random_uuid();

    insert into private.aai_root_budgets (
        id, workspace_id, actor_id, plan_id, budget_id,
        total_tokens, total_vram_mb, allocated_tokens, allocated_vram_mb,
        shared_reserve_tokens, shared_reserve_vram_mb, created_at, updated_at
    ) values (
        budget_id, p_workspace, p_actor, p_plan_id, p_budget_id,
        p_total_tokens, p_total_vram_mb, p_allocated_tokens, p_allocated_vram_mb,
        p_shared_reserve_tokens, p_shared_reserve_vram_mb, statement_timestamp(), statement_timestamp()
    );

    return jsonb_build_object(
        'budget_id', budget_id,
        'plan_id', p_plan_id,
        'total_tokens', p_total_tokens,
        'total_vram_mb', p_total_vram_mb,
        'state', 'recorded'
    );
end
$body$;
revoke all on function private.record_root_budget_impl(uuid,uuid,uuid,uuid,uuid,integer,integer,integer,integer,integer,integer) from public,anon,authenticated,service_role;
grant execute on function private.record_root_budget_impl(uuid,uuid,uuid,uuid,uuid,integer,integer,integer,integer,integer,integer) to service_role;

create function public.record_root_budget(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_plan_id uuid,
    p_budget_id uuid,
    p_total_tokens integer,
    p_total_vram_mb integer,
    p_allocated_tokens integer,
    p_allocated_vram_mb integer,
    p_shared_reserve_tokens integer,
    p_shared_reserve_vram_mb integer
) returns jsonb
language sql security invoker set search_path='' as $$
select private.record_root_budget_impl(p_id, p_workspace, p_actor, p_plan_id, p_budget_id, p_total_tokens, p_total_vram_mb, p_allocated_tokens, p_allocated_vram_mb, p_shared_reserve_tokens, p_shared_reserve_vram_mb)
$$;
revoke all on function public.record_root_budget(uuid,uuid,uuid,uuid,uuid,integer,integer,integer,integer,integer,integer) from public,anon,authenticated,service_role;
grant execute on function public.record_root_budget(uuid,uuid,uuid,uuid,uuid,integer,integer,integer,integer,integer,integer) to authenticated;


-- Record plan validation.
create function private.record_plan_validation_impl(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_plan_id uuid,
    p_valid boolean,
    p_errors jsonb,
    p_warnings jsonb
) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare
    validation_id uuid;
begin
    if auth.role() is distinct from 'service_role' then
        raise exception 'Forbidden' using errcode='42501';
    end if;

    validation_id := gen_random_uuid();

    insert into private.aai_plan_validations (
        id, workspace_id, actor_id, plan_id, valid, errors, warnings, validated_at
    ) values (
        validation_id, p_workspace, p_actor, p_plan_id, p_valid, p_errors, p_warnings, statement_timestamp()
    );

    return jsonb_build_object(
        'validation_id', validation_id,
        'plan_id', p_plan_id,
        'valid', p_valid,
        'state', 'recorded'
    );
end
$body$;
revoke all on function private.record_plan_validation_impl(uuid,uuid,uuid,uuid,boolean,jsonb,jsonb) from public,anon,authenticated,service_role;
grant execute on function private.record_plan_validation_impl(uuid,uuid,uuid,uuid,boolean,jsonb,jsonb) to service_role;

create function public.record_plan_validation(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_plan_id uuid,
    p_valid boolean,
    p_errors jsonb,
    p_warnings jsonb
) returns jsonb
language sql security invoker set search_path='' as $$
select private.record_plan_validation_impl(p_id, p_workspace, p_actor, p_plan_id, p_valid, p_errors, p_warnings)
$$;
revoke all on function public.record_plan_validation(uuid,uuid,uuid,uuid,boolean,jsonb,jsonb) from public,anon,authenticated,service_role;
grant execute on function public.record_plan_validation(uuid,uuid,uuid,uuid,boolean,jsonb,jsonb) to authenticated;

commit;
