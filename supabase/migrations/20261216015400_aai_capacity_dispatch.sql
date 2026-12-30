create or replace function private.dispatch_aai_execution_requests_impl(
    p_limit integer
) returns jsonb
language plpgsql security definer set search_path='' as $$
declare
    req record;
    available_slots integer;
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

    -- Serialize queue admission, not execution. Count running and queued
    -- jobs in a single snapshot, including retries awaiting their next lease.
    perform pg_advisory_xact_lock(hashtextextended('thinkframe.aai.queue', 273));
    delete from private.aai_live_workers w
    where w.observed_at < clock_timestamp()-interval '24 hours'
      and not exists (select 1 from private.durable_jobs j where j.id=w.job_id
            and j.worker_id=w.worker_id and j.fence=w.job_fence and j.state='running');
    select greatest(0, count(distinct w.host_id) - (
        select count(*) from private.durable_jobs j
        where j.kind='team_run' and j.state in ('queued','running')
    )) into available_slots
    from private.aai_live_workers w
    where w.observed_at > clock_timestamp()-interval '15 seconds'
      and w.sandbox_ready and w.cpu_slots > 0 and w.ram_free_mb >= 128;

    for req in
        select r.id, r.workspace_id, r.actor_id, r.objective_id
        from private.aai_execution_requests r
        where r.status = 'pending'
        order by r.created_at, r.id
        limit least(p_limit, available_slots)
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
