-- Discovery is advisory. Only the worker can claim a job or reserve a slot.
begin;

create function private.aai_host_snapshot() returns jsonb
language sql security definer set search_path='' as $$
    with sample as materialized (select clock_timestamp() as observed),
    hosts as (
        select w.host_id,
            bool_or(w.observed_at > s.observed - interval '10 seconds'
                    and w.observed_at <= s.observed and w.sandbox_ready
                    and w.cpu_slots > 0 and w.ram_free_mb >= 128) as ready,
            bool_or(j.id is not null) as busy
        from private.aai_live_workers w cross join sample s
        left join private.durable_jobs j on j.id=w.job_id and j.worker_id=w.worker_id
            and j.fence=w.job_fence and j.state='running'
        group by w.host_id
    )
    select jsonb_build_object('ready_workers',count(*) filter(where ready and not busy),
        'busy_workers',count(*) filter(where busy),'observed_at',(select observed from sample))
    from hosts
$$;
revoke all on function private.aai_host_snapshot() from public,anon,authenticated,service_role;

create or replace function public.aai_worker_availability(p_workspace uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
begin
    if auth.uid() is null or private.job_actor_allowed(p_workspace,auth.uid()) is not true then
        raise exception 'Forbidden' using errcode='42501';
    end if;
    return private.aai_host_snapshot();
end;
$$;

create or replace function private.check_permission_aware_discovery(
    p_id uuid, p_workspace uuid, p_actor uuid, p_capabilities jsonb
) returns jsonb language plpgsql security definer set search_path='' as $$
declare item jsonb; decision jsonb;
begin
    if auth.role() is distinct from 'service_role' or p_id is null
       or private.job_actor_allowed(p_workspace,p_actor) is not true then
        raise exception 'Forbidden' using errcode='42501';
    end if;
    if jsonb_typeof(p_capabilities) is distinct from 'array' then
        raise exception 'Expected capabilities' using errcode='22023';
    end if;
    if jsonb_array_length(p_capabilities) not between 1 and 128 then
        raise exception 'Invalid capability count' using errcode='22023';
    end if;
    for item in select value from jsonb_array_elements(p_capabilities) loop
        if jsonb_typeof(item->'name') is distinct from 'string'
           or length(btrim(item->>'name')) not between 1 and 128 then
            raise exception 'Invalid capability' using errcode='22023';
        end if;
        decision:=private.evaluate_capability_eligibility(p_id,p_workspace,p_actor,item->>'name');
        if decision->'eligible' is distinct from 'true'::jsonb then
            return jsonb_build_object('allowed',false,'reasons',jsonb_build_array('Capability permission unavailable'));
        end if;
    end loop;
    return jsonb_build_object('allowed',true,'reasons','[]'::jsonb);
end;
$$;

create function private.aai_idle_capacity() returns bigint
language sql security definer set search_path='' as $$
    -- The snapshot already excludes hosts holding a live fence. Subtract
    -- queued retries and unbound jobs once, without charging a busy host twice.
    select greatest(0, (private.aai_host_snapshot()->>'ready_workers')::bigint - count(*))
    from private.durable_jobs j
    where j.kind='team_run' and (j.state='queued' or (
        j.state='running' and not exists (
            select 1 from private.aai_live_workers w
            where w.job_id=j.id and w.worker_id=j.worker_id and w.job_fence=j.fence
        )
    ));
$$;
revoke all on function private.aai_idle_capacity() from public,anon,authenticated,service_role;

create or replace function private.check_resource_aware_discovery(
    p_id uuid, p_workspace uuid, p_actor uuid, p_capabilities jsonb
) returns jsonb language plpgsql security definer set search_path='' as $$
declare permission jsonb;
begin
    permission:=private.check_permission_aware_discovery(p_id,p_workspace,p_actor,p_capabilities);
    if permission->'allowed' is distinct from 'true'::jsonb then
        return jsonb_build_object('available',false,'reasons',permission->'reasons');
    end if;
    -- Sandbox samples cannot establish availability of a connector or model.
    if exists (select from jsonb_array_elements(p_capabilities) c
        where c->>'name' not in ('sha256','line_diff','text_stats')
           or (c ? 'source' and c->>'source' is distinct from 'rust')) then
        return jsonb_build_object('available',false,'reasons',jsonb_build_array('Unconfirmed runtime'));
    end if;
    if private.aai_idle_capacity() > 0 then
        return jsonb_build_object('available',true,'reasons','[]'::jsonb);
    end if;
    return jsonb_build_object('available',false,'reasons',jsonb_build_array('No idle sandbox host'));
end;
$$;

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
    available_slots:=private.aai_idle_capacity();

    for req in
        select r.id, r.workspace_id, r.actor_id, r.objective_id, r.objective_version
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
        perform 1 from private.objective_intakes o
        where o.id=req.objective_id and o.workspace_id=req.workspace_id and o.actor_id=req.actor_id
          and o.version=req.objective_version and o.answers ?& o.clarification_ids
          and o.erased_at is null and o.cancelled_at is null and o.expires_at>clock_timestamp()
        for share;
        if not found or exists (
            select 1 from private.durable_jobs j where j.workspace_id=req.workspace_id
                and j.actor_id=req.actor_id and j.kind='team_run' and j.resource_id=req.objective_id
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

commit;
