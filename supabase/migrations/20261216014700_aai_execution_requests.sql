-- Durable AAI execution requests and trusted dispatch (Mission v11.0 Unit 252).
-- Connects authenticated objective submissions to the trusted AAI worker:
-- user-scoped request records, then a service-role dispatcher that revalidates
-- current authority and enqueues the existing team_run durable job through
-- enqueue_durable_job's authorized boundary. Forward-only; preserves all prior
-- migrations, schemas, RLS boundaries and RPC contracts.
begin;

create table private.aai_execution_requests (
    id uuid primary key,
    workspace_id uuid not null references public.workspaces(id) on delete cascade,
    actor_id uuid not null references auth.users(id) on delete cascade,
    objective_id uuid not null,
    config jsonb not null default '{}'::jsonb,
    status text not null default 'pending'
        check (status in ('pending','dispatched','cancelled','failed')),
    job_id uuid,
    dispatched_at timestamptz,
    dispatch_error text check (dispatch_error is null or octet_length(dispatch_error) <= 200),
    cancelled_at timestamptz,
    created_at timestamptz not null default statement_timestamp(),
    updated_at timestamptz not null default statement_timestamp(),
    check (status <> 'dispatched' or (job_id is not null and dispatched_at is not null)),
    check (status <> 'cancelled' or cancelled_at is not null),
    check (status <> 'failed' or dispatch_error is not null),
    check (jsonb_typeof(config) = 'object' and octet_length(config::text) <= 4096)
);

create index aai_execution_requests_pending on private.aai_execution_requests(created_at)
    where status = 'pending';
create index aai_execution_requests_owner on private.aai_execution_requests(workspace_id, actor_id, created_at desc);
create index aai_execution_requests_objective on private.aai_execution_requests(objective_id);

-- Deny-by-default at the table level (same pattern as private.objective_intakes):
-- every access path is a scoped, narrowly granted RPC below.
alter table private.aai_execution_requests enable row level security;
alter table private.aai_execution_requests force row level security;
revoke all on private.aai_execution_requests from public,anon,authenticated,service_role;

-- User-scoped submission. The actor derives from the authenticated server
-- context (auth.uid()); client-supplied identities are never trusted. Workspace
-- membership and objective ownership are both enforced. Idempotent on p_id.
create or replace function private.submit_aai_execution_request_impl(
    p_id uuid,
    p_workspace uuid,
    p_objective_id uuid,
    p_config jsonb
) returns jsonb
language plpgsql security definer set search_path='' as $$
declare
    actor uuid := auth.uid();
    existing jsonb;
begin
    if actor is null or p_id is null or p_workspace is null or p_objective_id is null then
        raise exception 'Request scope unavailable' using errcode='42501';
    end if;
    if private.job_actor_allowed(p_workspace, actor) is not true then
        raise exception 'Forbidden' using errcode='42501';
    end if;
    if p_config is not null and (jsonb_typeof(p_config) is distinct from 'object'
            or octet_length(p_config::text) > 4096) then
        raise exception 'Invalid execution configuration' using errcode='22023';
    end if;
    if not exists (
        select 1 from private.objective_intakes o
        where o.id = p_objective_id and o.workspace_id = p_workspace and o.actor_id = actor
          and o.erased_at is null and o.cancelled_at is null
          and o.expires_at > clock_timestamp()
    ) then
        raise exception 'Objective not available for execution' using errcode='22023';
    end if;

    select row_to_json(r) into existing
    from private.aai_execution_requests r
    where r.id = p_id;
    if existing is not null then
        if ((existing->>'workspace_id')::uuid, (existing->>'actor_id')::uuid,
            (existing->>'objective_id')::uuid)
           is distinct from (p_workspace, actor, p_objective_id) then
            raise exception 'Request idempotency conflict' using errcode='23505';
        end if;
        return existing;
    end if;

    insert into private.aai_execution_requests (id, workspace_id, actor_id, objective_id, config)
    values (p_id, p_workspace, actor, p_objective_id, coalesce(p_config, '{}'::jsonb));

    select row_to_json(r) into existing
    from private.aai_execution_requests r
    where r.id = p_id;
    return existing;
end;
$$;

revoke all on function private.submit_aai_execution_request_impl(uuid,uuid,uuid,jsonb) from public,anon,authenticated,service_role;
grant execute on function private.submit_aai_execution_request_impl(uuid,uuid,uuid,jsonb) to service_role;

create or replace function public.submit_aai_execution_request(
    p_id uuid,
    p_workspace uuid,
    p_objective_id uuid,
    p_config jsonb
) returns jsonb
language sql security invoker set search_path='' as $$
select private.submit_aai_execution_request_impl(p_id, p_workspace, p_objective_id, p_config);
$$;

revoke all on function public.submit_aai_execution_request(uuid,uuid,uuid,jsonb) from public,anon,authenticated,service_role;
grant execute on function public.submit_aai_execution_request(uuid,uuid,uuid,jsonb) to authenticated;

-- User-scoped status retrieval. p_id null returns the caller's recent requests
-- (bounded); otherwise the single retained request. Only the caller's own rows.
create or replace function private.read_aai_execution_requests_impl(
    p_workspace uuid,
    p_id uuid,
    p_limit integer
) returns jsonb
language plpgsql security definer set search_path='' as $$
declare
    actor uuid := auth.uid();
    result jsonb;
begin
    if actor is null or p_workspace is null then
        raise exception 'Request scope unavailable' using errcode='42501';
    end if;
    if p_id is not null then
        select row_to_json(r) into result
        from private.aai_execution_requests r
        where r.id = p_id and r.workspace_id = p_workspace and r.actor_id = actor;
        return result;
    end if;
    select coalesce(jsonb_agg(row_to_json(x) order by x.created_at desc), '[]'::jsonb) into result
    from (
        select r.* from private.aai_execution_requests r
        where r.workspace_id = p_workspace and r.actor_id = actor
        order by r.created_at desc
        limit least(coalesce(p_limit, 20), 50)
    ) x;
    return result;
end;
$$;

revoke all on function private.read_aai_execution_requests_impl(uuid,uuid,integer) from public,anon,authenticated,service_role;
grant execute on function private.read_aai_execution_requests_impl(uuid,uuid,integer) to service_role;

create or replace function public.read_aai_execution_request(
    p_workspace uuid,
    p_id uuid,
    p_limit integer
) returns jsonb
language sql security invoker set search_path='' as $$
select private.read_aai_execution_requests_impl(p_workspace, p_id, p_limit);
$$;

revoke all on function public.read_aai_execution_request(uuid,uuid,integer) from public,anon,authenticated,service_role;
grant execute on function public.read_aai_execution_request(uuid,uuid,integer) to authenticated;

-- User-scoped cancellation before dispatch only. A dispatched request reports
-- its durable job identity; job-level cancellation remains the job lifecycle's
-- concern and is never inferred here.
create or replace function private.cancel_aai_execution_request_impl(
    p_workspace uuid,
    p_id uuid
) returns text
language plpgsql security definer set search_path='' as $$
declare
    actor uuid := auth.uid();
    current_status text;
begin
    if actor is null or p_workspace is null or p_id is null then
        raise exception 'Request scope unavailable' using errcode='42501';
    end if;
    update private.aai_execution_requests
    set status = 'cancelled', cancelled_at = clock_timestamp(), updated_at = clock_timestamp()
    where id = p_id and workspace_id = p_workspace and actor_id = actor and status = 'pending';
    if found then
        return 'CANCELLED';
    end if;
    select status into current_status
    from private.aai_execution_requests
    where id = p_id and workspace_id = p_workspace and actor_id = actor;
    if current_status is null then
        return 'NOT_FOUND';
    end if;
    if current_status = 'cancelled' then
        return 'ALREADY_CANCELLED';
    end if;
    if current_status = 'failed' then
        return 'ALREADY_FAILED';
    end if;
    return 'ALREADY_DISPATCHED';
end;
$$;

revoke all on function private.cancel_aai_execution_request_impl(uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function private.cancel_aai_execution_request_impl(uuid,uuid) to service_role;

create or replace function public.cancel_aai_execution_request(
    p_workspace uuid,
    p_id uuid
) returns text
language sql security invoker set search_path='' as $$
select private.cancel_aai_execution_request_impl(p_workspace, p_id);
$$;

revoke all on function public.cancel_aai_execution_request(uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function public.cancel_aai_execution_request(uuid,uuid) to authenticated;

-- Trusted dispatch (service-role only). Discovers authorized pending requests,
-- claims them atomically (row locks with skip-locked for concurrent
-- dispatchers), revalidates current authority and objective availability, then
-- enqueues the existing team_run durable job through the authorized
-- enqueue_durable_job_impl boundary. Job insert and request status transition
-- commit in one transaction, so an interrupted dispatch rolls back cleanly and
-- is retried on a later tick; a dispatched request is never dispatched twice.
create or replace function private.dispatch_aai_execution_requests_impl(
    p_limit integer
) returns jsonb
language plpgsql security definer set search_path='' as $$
declare
    req record;
    v_job_id uuid;
    v_dispatched integer := 0;
    v_failed integer := 0;
    v_jobs jsonb := '[]'::jsonb;
begin
    if auth.role() is distinct from 'service_role' then
        raise exception 'Forbidden' using errcode='42501';
    end if;
    if p_limit is null or p_limit not between 1 and 20 then
        raise exception 'Invalid dispatch limit' using errcode='22023';
    end if;

    for req in
        select r.id, r.workspace_id, r.actor_id, r.objective_id
        from private.aai_execution_requests r
        where r.status = 'pending'
        order by r.created_at
        limit p_limit
        for update of r skip locked
    loop
        if private.job_actor_allowed(req.workspace_id, req.actor_id) is not true then
            update private.aai_execution_requests
            set status = 'failed', dispatch_error = 'AUTHORITY_REVOKED',
                updated_at = clock_timestamp()
            where id = req.id;
            v_failed := v_failed + 1;
            continue;
        end if;
        if not exists (
            select 1 from private.objective_intakes o
            where o.id = req.objective_id and o.workspace_id = req.workspace_id
              and o.actor_id = req.actor_id
              and o.erased_at is null and o.cancelled_at is null
              and o.expires_at > clock_timestamp()
        ) then
            update private.aai_execution_requests
            set status = 'failed', dispatch_error = 'OBJECTIVE_UNAVAILABLE',
                updated_at = clock_timestamp()
            where id = req.id;
            v_failed := v_failed + 1;
            continue;
        end if;
        v_job_id := gen_random_uuid();
        perform private.enqueue_durable_job_impl(
            v_job_id, req.workspace_id, req.actor_id, 'team_run', req.objective_id,
            clock_timestamp() + interval '4 minutes', 3
        );
        update private.aai_execution_requests
        set status = 'dispatched', job_id = v_job_id,
            dispatched_at = clock_timestamp(), dispatch_error = null,
            updated_at = clock_timestamp()
        where id = req.id;
        v_dispatched := v_dispatched + 1;
        v_jobs := v_jobs || jsonb_build_object('request_id', req.id, 'job_id', v_job_id);
    end loop;

    return jsonb_build_object('dispatched', v_dispatched, 'failed', v_failed, 'jobs', v_jobs);
end;
$$;

revoke all on function private.dispatch_aai_execution_requests_impl(integer) from public,anon,authenticated,service_role;
grant execute on function private.dispatch_aai_execution_requests_impl(integer) to service_role;

create or replace function public.dispatch_aai_execution_requests(
    p_limit integer
) returns jsonb
language sql security invoker set search_path='' as $$
select private.dispatch_aai_execution_requests_impl(p_limit);
$$;

revoke all on function public.dispatch_aai_execution_requests(integer) from public,anon,authenticated,service_role;
grant execute on function public.dispatch_aai_execution_requests(integer) to service_role;

commit;