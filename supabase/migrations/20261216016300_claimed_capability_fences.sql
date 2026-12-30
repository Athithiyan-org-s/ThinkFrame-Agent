-- Reservations are owned by a durable attempt. A heartbeat extends ownership
-- without refreshing a second clock or trusting a worker-supplied timeout.
begin;
alter table private.aai_execution_fences
    add column job_id uuid,
    add column worker_id uuid,
    add column job_fence bigint,
    add constraint aai_fence_binding check (
        num_nonnulls(job_id, worker_id, job_fence) in (0, 3)
    );

-- The original release accepted an execution ID without a worker generation.
revoke execute on function public.record_execution_fence(uuid,uuid,uuid,text,uuid,integer),
    public.release_execution_fence(uuid,uuid,uuid,text,uuid),
    private.record_execution_fence_impl(uuid,uuid,uuid,text,uuid,integer),
    private.release_execution_fence_impl(uuid,uuid,uuid,text,uuid)
    from public, anon, authenticated, service_role;

create function public.manage_aai_capability_fence(
    p_id uuid, p_worker uuid, p_fence bigint, p_plan uuid,
    p_resource text, p_token uuid, p_acquire boolean
) returns jsonb language plpgsql security definer set search_path='' as $$
declare
    claimed jsonb;
    token uuid;
    outcome text;
begin
    if auth.role() is distinct from 'service_role' then
        raise exception 'Forbidden' using errcode='42501';
    end if;
    if p_acquire is null or p_token is null or p_plan is null
       or p_resource is null or length(p_resource) not between 12 and 256 then
        raise exception 'Invalid capability reservation' using errcode='22023';
    end if;
    if p_acquire then
        perform 1 from private.durable_jobs where id=p_id for update;
        claimed := public.read_claimed_aai_objective(p_id,p_worker,p_fence);
        if claimed is null or not exists (
            select 1 from private.aai_structured_plans p
            join private.aai_plan_validations v using (plan_id,workspace_id,actor_id)
            where p.plan_id=p_plan and p.status='validated' and v.valid
              and p.workspace_id=(claimed->>'workspace_id')::uuid
              and p.actor_id=(claimed->>'actor_id')::uuid
              and p.objective_id=(claimed->>'id')::uuid
              and exists (select 1 from jsonb_array_elements(p.steps) s
                          where 'capability:' || (s->>'capability') = p_resource)
        ) then
            raise exception 'Reservation unavailable' using errcode='42501';
        end if;

        insert into private.aai_execution_fences as prior
            (id,workspace_id,actor_id,resource_id,execution_id,job_id,worker_id,job_fence)
        values (p_token,(claimed->>'workspace_id')::uuid,(claimed->>'actor_id')::uuid,
                p_resource,p_plan,p_id,p_worker,p_fence)
        on conflict (workspace_id,resource_id) do update set
            id=excluded.id, actor_id=excluded.actor_id, execution_id=excluded.execution_id,
            job_id=excluded.job_id, worker_id=excluded.worker_id, job_fence=excluded.job_fence,
            acquired_at=clock_timestamp(), released_at=null
        where (prior.job_id is null and prior.acquired_at +
                   make_interval(secs => prior.timeout_seconds) <= clock_timestamp())
           or (prior.job_id is not null and not exists (
               select 1 from private.durable_jobs j
               where j.id=prior.job_id and j.worker_id=prior.worker_id and j.fence=prior.job_fence
                 and j.state='running' and j.lease_until>clock_timestamp() and j.deadline>clock_timestamp()
           ))
        returning id into token;
        outcome := case when token is null then 'busy' else 'acquired' end;
    else
        -- Cancellation must still allow cleanup of this exact attempt.
        delete from private.aai_execution_fences
        where id=p_token and execution_id=p_plan and resource_id=p_resource
          and job_id=p_id and worker_id=p_worker and job_fence=p_fence
        returning id into token;
        outcome := case when token is null then 'absent' else 'released' end;
    end if;
    return jsonb_build_object('state',outcome,'fence_id',token,'resource_id',p_resource,
        'execution_id',p_plan,'job_id',p_id,'worker_id',p_worker,'job_fence',p_fence);
end;
$$;
revoke all on function public.manage_aai_capability_fence(uuid,uuid,bigint,uuid,text,uuid,boolean)
    from public,anon,authenticated,service_role;
grant execute on function public.manage_aai_capability_fence(uuid,uuid,bigint,uuid,text,uuid,boolean) to service_role;
commit;
