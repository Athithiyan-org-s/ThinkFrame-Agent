-- A queued team_run carries the revision the caller reviewed. Do not backfill
-- authorization for older requests from mutable intake or caller-supplied config.
begin;

alter table private.aai_execution_requests
    add column objective_version integer check (objective_version between 1 and 16);

-- The new RPC name is deliberate. A new Core against an old database must
-- fail before enqueueing anything and an old Core cannot bypass revision checks.
revoke execute on function public.submit_aai_execution_request(uuid,uuid,uuid,jsonb) from authenticated;
revoke execute on function private.submit_aai_execution_request_impl(uuid,uuid,uuid,jsonb) from authenticated;

create function public.submit_reviewed_aai_execution(
    p_id uuid, p_workspace uuid, p_objective_id uuid, p_version integer, p_config jsonb
) returns jsonb language plpgsql security definer set search_path='' as $$
declare
    actor uuid := auth.uid();
    prior private.aai_execution_requests%rowtype;
begin
    if actor is null or p_id is null or p_workspace is null or p_objective_id is null
        or private.job_actor_allowed(p_workspace, actor) is not true then
        raise exception 'Request scope unavailable' using errcode='42501';
    end if;
    if p_version is null or p_version not between 1 and 16
        or jsonb_typeof(p_config) is distinct from 'object' or octet_length(p_config::text)>4096 then
        raise exception 'Invalid reviewed request' using errcode='22023';
    end if;

    -- Serialize competing request IDs for a single objective. The queue is
    -- unique on workspace, actor, kind and resource, even after completion.
    perform 1 from private.objective_intakes o
    where o.id=p_objective_id and o.workspace_id=p_workspace and o.actor_id=actor
      and o.version=p_version and o.erased_at is null and o.cancelled_at is null
      and o.expires_at>clock_timestamp() and o.answers ?& o.clarification_ids
    for update;
    if not found then
        raise exception 'Review the current objective' using errcode='23505';
    end if;
    select * into prior from private.aai_execution_requests where id=p_id;
    if found then
        if (prior.workspace_id,prior.actor_id,prior.objective_id,prior.objective_version,prior.config)
             is distinct from (p_workspace,actor,p_objective_id,p_version,p_config) then
            raise exception 'Request idempotency conflict' using errcode='23505';
        end if;
        return to_jsonb(prior);
    end if;
    if exists (select 1 from private.aai_execution_requests r
               where r.workspace_id=p_workspace and r.actor_id=actor and r.objective_id=p_objective_id
                 and r.status in ('pending','dispatched')) then
        raise exception 'Request already retained' using errcode='23505';
    end if;
    insert into private.aai_execution_requests(id,workspace_id,actor_id,objective_id,objective_version,config)
    values (p_id,p_workspace,actor,p_objective_id,p_version,p_config) returning * into prior;
    return to_jsonb(prior);
end;
$$;
revoke all on function public.submit_reviewed_aai_execution(uuid,uuid,uuid,integer,jsonb)
    from public,anon,authenticated,service_role;
grant execute on function public.submit_reviewed_aai_execution(uuid,uuid,uuid,integer,jsonb) to authenticated;

-- Workers running the old unbound read must fail closed during a rolling upgrade.
revoke execute on function public.read_objective_for_worker(uuid,uuid,uuid) from service_role;
revoke execute on function private.read_objective_for_worker_impl(uuid,uuid,uuid) from service_role;

-- Fence every worker read, including retries and reads immediately before
-- authorizing tools or storing evidence. No caller-provided actor or revision.
create function public.read_claimed_aai_objective(p_id uuid,p_worker uuid,p_fence bigint)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
    result jsonb;
begin
    if auth.role() is distinct from 'service_role' then
        raise exception 'Forbidden' using errcode='42501';
    end if;
    select jsonb_build_object('id',o.id,'workspace_id',o.workspace_id,'actor_id',o.actor_id,
        'version',o.version,'intake',o.intake,'cancelled_at',o.cancelled_at,
        'job_id',j.id,'worker_id',j.worker_id,'fence',j.fence,'objective_version',r.objective_version)
    into result
    from private.durable_jobs j
    join private.aai_execution_requests r on r.job_id=j.id and r.status='dispatched'
        and r.workspace_id=j.workspace_id and r.actor_id=j.actor_id and r.objective_id=j.resource_id
    join private.objective_intakes o on o.id=r.objective_id and o.workspace_id=r.workspace_id
        and o.actor_id=r.actor_id and o.version=r.objective_version
    where j.id=p_id and j.kind='team_run' and j.worker_id=p_worker and j.fence=p_fence
      and j.state='running' and j.cancel_requested_at is null
      and j.lease_until>clock_timestamp() and j.deadline>clock_timestamp()
      and o.erased_at is null and o.cancelled_at is null and o.expires_at>clock_timestamp()
      and o.answers ?& o.clarification_ids and private.job_actor_allowed(j.workspace_id,j.actor_id);
    return result;
end;
$$;
revoke all on function public.read_claimed_aai_objective(uuid,uuid,bigint) from public,anon,authenticated,service_role;
grant execute on function public.read_claimed_aai_objective(uuid,uuid,bigint) to service_role;

-- Preserve 15400 host accounting, bounded queue ordering and locked admission.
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
