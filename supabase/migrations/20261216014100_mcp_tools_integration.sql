-- MCP tools integration for Phase 16/30.
-- Advisory only; PostgreSQL admission remains authoritative.
begin;

-- Tool registry with definitions and metadata.
create table if not exists private.mcp_tools (
    id uuid primary key default gen_random_uuid(),
    workspace_id uuid not null,
    actor_id uuid not null,
    tool_id text not null unique,
    name text not null check (length(name) >= 1 and length(name) <= 160),
    description text not null,
    category text not null check (category in ('knowledge','memory','analysis','workflow','document','image','audio','video','system','custom')),
    parameters jsonb not null default '[]'::jsonb,
    returns jsonb not null default '{}'::jsonb,
    auth_type text not null check (auth_type in ('none','api_key','bearer_token','oauth2','mcp_auth')) default 'none',
    required_scopes text[] not null default '{}',
    rate_limit integer not null default 60 check (rate_limit >= 1 and rate_limit <= 1000),
    timeout_seconds integer not null default 30 check (timeout_seconds >= 1 and timeout_seconds <= 3600),
    version text not null default '1.0.0',
    status text not null check (status in ('available','deprecated','disabled','maintenance')) default 'available',
    tags text[] not null default '{}',
    examples jsonb not null default '[]'::jsonb,
    created_at timestamptz not null default statement_timestamp(),
    updated_at timestamptz not null default statement_timestamp()
);

alter table private.mcp_tools
    add constraint mcp_tools_workspace_fkey foreign key (workspace_id) references public.workspaces(id);

create index if not exists mcp_tools_workspace_idx on private.mcp_tools(workspace_id, actor_id, created_at desc);
create index if not exists mcp_tools_category_idx on private.mcp_tools(category);
create index if not exists mcp_tools_status_idx on private.mcp_tools(status);
create index if not exists mcp_tools_tags_idx on private.mcp_tools using gin(tags);

alter table private.mcp_tools enable row level security;
create policy mcp_tools_owner_policy on private.mcp_tools
    for all to authenticated using (actor_id = auth.uid());

-- Tool execution history and audit log.
create table if not exists private.mcp_tool_executions (
    id uuid primary key default gen_random_uuid(),
    workspace_id uuid not null,
    actor_id uuid not null,
    tool_id text not null,
    execution_id uuid not null,
    arguments jsonb not null default '{}'::jsonb,
    success boolean not null,
    result jsonb,
    error text,
    execution_time_ms integer not null default 0,
    started_at timestamptz not null,
    completed_at timestamptz not null
);

alter table private.mcp_tool_executions
    add constraint mcp_tool_executions_workspace_fkey foreign key (workspace_id) references public.workspaces(id);

create index if not exists mcp_tool_executions_workspace_idx on private.mcp_tool_executions(workspace_id, actor_id, started_at desc);
create index if not exists mcp_tool_executions_tool_idx on private.mcp_tool_executions(tool_id, started_at desc);
create index if not exists mcp_tool_executions_execution_idx on private.mcp_tool_executions(execution_id);

alter table private.mcp_tool_executions enable row level security;
create policy mcp_tool_executions_owner_policy on private.mcp_tool_executions
    for all to authenticated using (actor_id = auth.uid());

-- Rate limiting tracking.
create table if not exists private.mcp_rate_limits (
    id uuid primary key default gen_random_uuid(),
    workspace_id uuid not null,
    actor_id uuid not null,
    tool_id text not null,
    requests_made integer not null default 0,
    window_start timestamptz not null default statement_timestamp(),
    limit_count integer not null default 60,
    updated_at timestamptz not null default statement_timestamp(),
    unique(workspace_id, actor_id, tool_id, window_start)
);

alter table private.mcp_rate_limits
    add constraint mcp_rate_limits_workspace_fkey foreign key (workspace_id) references public.workspaces(id);

create index if not exists mcp_rate_limits_workspace_idx on private.mcp_rate_limits(workspace_id, actor_id, tool_id);

alter table private.mcp_rate_limits enable row level security;
create policy mcp_rate_limits_owner_policy on private.mcp_rate_limits
    for all to authenticated using (actor_id = auth.uid());

-- Register MCP tool function.
create function private.register_mcp_tool_impl(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_tool_id text,
    p_name text,
    p_description text,
    p_category text,
    p_parameters jsonb,
    p_returns jsonb,
    p_auth_type text,
    p_required_scopes text[],
    p_rate_limit integer,
    p_timeout_seconds integer,
    p_version text,
    p_status text,
    p_tags text[],
    p_examples jsonb
) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare
    tool_id uuid;
begin
    if auth.role() is distinct from 'service_role' then
        raise exception 'Forbidden' using errcode='42501';
    end if;

    if exists (select 1 from private.mcp_tools where tool_id = p_tool_id and workspace_id = p_workspace) then
        raise exception 'Tool already registered' using errcode='23505';
    end if;

    if p_category not in ('knowledge','memory','analysis','workflow','document','image','audio','video','system','custom') then
        raise exception 'Invalid category' using errcode='22023';
    end if;

    if p_auth_type not in ('none','api_key','bearer_token','oauth2','mcp_auth') then
        raise exception 'Invalid auth type' using errcode='22023';
    end if;

    if p_status not in ('available','deprecated','disabled','maintenance') then
        raise exception 'Invalid status' using errcode='22023';
    end if;

    if p_rate_limit < 1 or p_rate_limit > 1000 then
        raise exception 'Rate limit must be between 1 and 1000' using errcode='22023';
    end if;

    if p_timeout_seconds < 1 or p_timeout_seconds > 3600 then
        raise exception 'Timeout must be between 1 and 3600 seconds' using errcode='22023';
    end if;

    insert into private.mcp_tools (
        id, workspace_id, actor_id, tool_id, name, description, category,
        parameters, returns, auth_type, required_scopes, rate_limit,
        timeout_seconds, version, status, tags, examples, created_at, updated_at
    ) values (
        gen_random_uuid(), p_workspace, p_actor, p_tool_id, p_name, p_description, p_category,
        p_parameters, p_returns, p_auth_type, p_required_scopes, p_rate_limit,
        p_timeout_seconds, p_version, p_status, p_tags, p_examples,
        statement_timestamp(), statement_timestamp()
    ) returning id into tool_id;

    return jsonb_build_object(
        'tool_id', tool_id,
        'workspace_id', p_workspace,
        'actor_id', p_actor,
        'tool_id_str', p_tool_id,
        'name', p_name,
        'category', p_category,
        'status', p_status,
        'rate_limit', p_rate_limit,
        'state', 'registered'
    );
end
$body$;
revoke all on function private.register_mcp_tool_impl(uuid,uuid,uuid,text,text,text,text,jsonb,jsonb,text,text[],integer,integer,text,text,text[],jsonb) from public,anon,authenticated,service_role;
grant execute on function private.register_mcp_tool_impl(uuid,uuid,uuid,text,text,text,text,jsonb,jsonb,text,text[],integer,integer,text,text,text[],jsonb) to service_role;

create function public.register_mcp_tool(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_tool_id text,
    p_name text,
    p_description text,
    p_category text,
    p_parameters jsonb,
    p_returns jsonb,
    p_auth_type text,
    p_required_scopes text[],
    p_rate_limit integer,
    p_timeout_seconds integer,
    p_version text,
    p_status text,
    p_tags text[],
    p_examples jsonb
) returns jsonb
language sql security invoker set search_path='' as $$
select private.register_mcp_tool_impl(p_id, p_workspace, p_actor, p_tool_id, p_name, p_description, p_category, p_parameters, p_returns, p_auth_type, p_required_scopes, p_rate_limit, p_timeout_seconds, p_version, p_status, p_tags, p_examples);
$$;
revoke all on function public.register_mcp_tool(uuid,uuid,uuid,text,text,text,text,jsonb,jsonb,text,text[],integer,integer,text,text,text[],jsonb) from public,anon,authenticated,service_role;
grant execute on function public.register_mcp_tool(uuid,uuid,uuid,text,text,text,text,jsonb,jsonb,text,text[],integer,integer,text,text,text[],jsonb) to service_role;

-- Record tool execution.
create function private.record_tool_execution_impl(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_tool_id text,
    p_execution_id uuid,
    p_arguments jsonb,
    p_success boolean,
    p_result jsonb,
    p_error text,
    p_execution_time_ms integer,
    p_started_at timestamptz,
    p_completed_at timestamptz
) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare
    exec_id uuid;
begin
    if auth.role() is distinct from 'service_role' then
        raise exception 'Forbidden' using errcode='42501';
    end if;

    insert into private.mcp_tool_executions (
        id, workspace_id, actor_id, tool_id, execution_id, arguments,
        success, result, error, execution_time_ms, started_at, completed_at
    ) values (
        gen_random_uuid(), p_workspace, p_actor, p_tool_id, p_execution_id, p_arguments,
        p_success, p_result, p_error, p_execution_time_ms, p_started_at, p_completed_at
    ) returning id into exec_id;

    return jsonb_build_object(
        'execution_id', exec_id,
        'workspace_id', p_workspace,
        'actor_id', p_actor,
        'tool_id', p_tool_id,
        'execution_id_str', p_execution_id,
        'success', p_success,
        'execution_time_ms', p_execution_time_ms,
        'state', 'recorded'
    );
end
$body$;
revoke all on function private.record_tool_execution_impl(uuid,uuid,uuid,text,uuid,jsonb,boolean,jsonb,text,integer,timestamptz,timestamptz) from public,anon,authenticated,service_role;
grant execute on function private.record_tool_execution_impl(uuid,uuid,uuid,text,uuid,jsonb,boolean,jsonb,text,integer,timestamptz,timestamptz) to service_role;

create function public.record_tool_execution(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_tool_id text,
    p_execution_id uuid,
    p_arguments jsonb,
    p_success boolean,
    p_result jsonb,
    p_error text,
    p_execution_time_ms integer,
    p_started_at timestamptz,
    p_completed_at timestamptz
) returns jsonb
language sql security invoker set search_path='' as $$
select private.record_tool_execution_impl(p_id, p_workspace, p_actor, p_tool_id, p_execution_id, p_arguments, p_success, p_result, p_error, p_execution_time_ms, p_started_at, p_completed_at);
$$;
revoke all on function public.record_tool_execution(uuid,uuid,uuid,text,uuid,jsonb,boolean,jsonb,text,integer,timestamptz,timestamptz) from public,anon,authenticated,service_role;
grant execute on function public.record_tool_execution(uuid,uuid,uuid,text,uuid,jsonb,boolean,jsonb,text,integer,timestamptz,timestamptz) to service_role;

-- Check and update rate limit.
create function private.check_rate_limit_impl(
    p_workspace uuid,
    p_actor uuid,
    p_tool_id text,
    p_limit integer
) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare
    allowed boolean := true;
    current_count integer := 0;
begin
    if auth.role() is distinct from 'service_role' then
        raise exception 'Forbidden' using errcode='42501';
    end if;

    -- Clean old windows (older than 1 minute)
    delete from private.mcp_rate_limits
    where window_start < statement_timestamp() - interval '1 minute';

    -- Check current count in window
    select into current_count requests_made
    from private.mcp_rate_limits
    where workspace_id = p_workspace
      and actor_id = p_actor
      and tool_id = p_tool_id
      and window_start >= statement_timestamp() - interval '1 minute'
    limit 1;

    if current_count >= p_limit then
        allowed := false;
    else
        -- Increment or insert
        insert into private.mcp_rate_limits (
            workspace_id, actor_id, tool_id, requests_made, window_start, limit_count, updated_at
        ) values (
            p_workspace, p_actor, p_tool_id, current_count + 1, statement_timestamp(), p_limit, statement_timestamp()
        )
        on conflict (workspace_id, actor_id, tool_id, window_start) do update set
            requests_made = mcp_rate_limits.requests_made + 1,
            updated_at = statement_timestamp();
    end if;

    return jsonb_build_object(
        'allowed', allowed,
        'current_count', current_count,
        'limit', p_limit,
        'remaining', greatest(0, p_limit - current_count - 1)
    );
end
$body$;
revoke all on function private.check_rate_limit_impl(uuid,uuid,text,integer) from public,anon,authenticated,service_role;
grant execute on function private.check_rate_limit_impl(uuid,uuid,text,integer) to service_role;

create function public.check_rate_limit(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_tool_id text,
    p_limit integer
) returns jsonb
language sql security invoker set search_path='' as $$
select private.check_rate_limit_impl(p_workspace, p_actor, p_tool_id, p_limit)
$$;
revoke all on function public.check_rate_limit(uuid,uuid,uuid,text,integer) from public,anon,authenticated,service_role;
grant execute on function public.check_rate_limit(uuid,uuid,uuid,text,integer) to service_role;

commit;
