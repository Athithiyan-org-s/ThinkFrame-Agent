-- Keep existing signatures and grants. Dispatch status and job outcome are independent.
create or replace function private.cancel_aai_execution_request_impl(
    p_workspace uuid,
    p_id uuid
) returns text
language plpgsql security definer set search_path='' as $$
declare
    actor uuid := auth.uid();
    current_status text;
    target_job uuid;
begin
    if actor is null or p_workspace is null or p_id is null
       or private.job_actor_allowed(p_workspace, actor) is not true then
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
    select j.id into target_job
    from private.aai_execution_requests r
    join private.durable_jobs j on j.id = r.job_id and j.workspace_id = r.workspace_id
        and j.actor_id = r.actor_id and j.resource_id = r.objective_id and j.kind = 'team_run'
    where r.id = p_id and r.workspace_id = p_workspace and r.actor_id = actor
        and r.status = 'dispatched';
    if not found then return 'NOT_FOUND'; end if;
    return private.cancel_durable_job_impl(target_job, p_workspace);
end;
$$;

create or replace function private.read_aai_execution_requests_impl(
    p_workspace uuid, p_id uuid, p_limit integer
) returns jsonb
language plpgsql security definer set search_path='' as $$
declare
    actor uuid := auth.uid();
    rows_json jsonb;
begin
    if actor is null or p_workspace is null
       or private.job_actor_allowed(p_workspace, actor) is not true then
        raise exception 'Forbidden' using errcode='42501';
    end if;
    select coalesce(jsonb_agg(item order by created_at desc, id), '[]'::jsonb)
    into rows_json from (
        select r.id, r.created_at, to_jsonb(r) || jsonb_build_object(
            'job_state', j.state, 'attempt', j.attempt,
            'cancel_requested', j.cancel_requested_at is not null,
            'finished_at', j.finished_at, 'job_error', j.error_code,
            'execution_status', j.result->>'status',
            'execution_success', j.result#>'{execution,success}'
        ) as item
        from private.aai_execution_requests r
        join private.objective_intakes o on o.id = r.objective_id
            and o.workspace_id = r.workspace_id and o.actor_id = r.actor_id
            and o.erased_at is null and o.expires_at > clock_timestamp()
        left join private.durable_jobs j on j.id = r.job_id and j.workspace_id = r.workspace_id
            and j.actor_id = r.actor_id and j.resource_id = r.objective_id and j.kind = 'team_run'
        where r.workspace_id = p_workspace and r.actor_id = actor and (p_id is null or r.id = p_id)
        order by r.created_at desc, r.id
        limit greatest(1, least(coalesce(p_limit, 20), 50))
    ) scoped;
    if p_id is not null then return rows_json->0; end if;
    return rows_json;
end;
$$;
