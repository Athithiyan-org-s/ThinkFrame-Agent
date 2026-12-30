-- The compute lease is a logical reservation. Closing it cannot prove that
-- the native runtime exited or that CUDA returned memory to the device.
begin;
create table private.local_release_receipts (
    job_id uuid not null,
    fence bigint not null,
    allocation_id uuid not null default gen_random_uuid() unique,
    worker_id uuid not null,
    workspace_id uuid not null,
    actor_id uuid not null,
    objective_id uuid,
    objective_version integer,
    attempt integer not null,
    runtime text,
    model_digest text,
    route_identity text not null,
    physical_device text not null,
    reserved_at timestamptz not null,
    lease_until timestamptz not null,
    cancellation_requested_at timestamptz,
    released_at timestamptz not null,
    recorded_at timestamptz not null default clock_timestamp(),
    release_reason text not null,
    job_state text not null,
    error_code text,
    primary key(job_id,fence),
    foreign key(job_id,fence) references private.compute_intervals(job_id,fence) on delete cascade
);
alter table private.local_release_receipts enable row level security;
alter table private.local_release_receipts force row level security;
revoke all on private.local_release_receipts from public,anon,authenticated,service_role;

-- This AFTER trigger sorts after compute_tick. The original worker and fence
-- are still available through OLD, including on a reaper's retry transition.
-- No second release RPC or user-supplied resource identity is accepted.
create function private.local_capture_release() returns trigger
language plpgsql security definer set search_path='' as $$
begin
    insert into private.local_release_receipts(
        job_id,fence,worker_id,workspace_id,actor_id,objective_id,objective_version,
        attempt,runtime,model_digest,route_identity,physical_device,reserved_at,lease_until,
        cancellation_requested_at,released_at,release_reason,job_state,error_code
    )
    select old.id,old.fence,old.worker_id,old.workspace_id,old.actor_id,b.objective_id,b.objective_version,
        old.attempt,coalesce(l.route,b.route)->>'engine',
        coalesce(l.route,b.route)->>'artifact_digest',a.identity,a.device,i.started,i.reserved_until,
        coalesce(old.cancel_requested_at,new.cancel_requested_at),i.closed,
        case
            when old.cancel_requested_at is not null or new.cancel_requested_at is not null then 'cancellation_requested'
            when old.deadline <= i.closed then 'deadline'
            when old.lease_until <= i.closed then 'lease_expired'
            when new.fence <> old.fence then 'owner_replaced'
            when new.state = 'queued' then 'retry'
            when new.state = 'cancelled' then 'authority_or_job_cancelled'
            else new.state
        end,new.state,new.error_code
    from private.compute_intervals i
    join private.compute_allocations a on a.job_id=i.job_id and a.fence=i.fence
    left join private.compute_listeners l on l.identity=a.identity and l.device=a.device
    left join private.objective_model_runs b on b.run_id=old.id
        and b.workspace_id=old.workspace_id and b.actor_id=old.actor_id
    where i.job_id=old.id and i.fence=old.fence and i.workspace_id=old.workspace_id
      and i.workload='local_chat' and i.closed is not null
    on conflict(job_id,fence) do nothing;
    return new;
end;
$$;
revoke all on function private.local_capture_release() from public,anon,authenticated,service_role;
create trigger local_capture_release after update of state,fence on private.durable_jobs
for each row when (old.kind='local_chat' and old.state='running'
    and (new.state <> 'running' or new.fence <> old.fence))
execute function private.local_capture_release();

create function public.read_local_release_receipts(p_workspace uuid,p_id uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
    actor uuid := auth.uid();
    receipts jsonb;
begin
    if actor is null or p_id is null or p_workspace is null
       or private.job_actor_allowed(p_workspace,actor) is not true then
        raise exception 'Forbidden' using errcode='42501';
    end if;
    -- Reuse current owner and retention checks. Never expose the prompt,
    -- listener token, host path, worker identifier or physical GPU UUID.
    perform private.read_local_ai_run_impl(p_id,p_workspace);
    select coalesce(jsonb_agg(jsonb_build_object(
        'job_id',r.job_id,'objective_id',r.objective_id,'objective_version',r.objective_version,
        'allocation_id',r.allocation_id,'attempt',r.attempt,'fence',r.fence,
        'runtime',r.runtime,'device',case when r.physical_device='cpu' then 'cpu' else 'cuda' end,
        'reserved_at',r.reserved_at,'lease_until',r.lease_until,'released_at',r.released_at,
        'recorded_at',r.recorded_at,'release_reason',r.release_reason,'job_state',r.job_state,
        'cancellation_requested_at',r.cancellation_requested_at,'reservation_released',true,
        'generation_stopped',null,'native_terminated',null,'context_released',null,
        'physical_memory_reclaimed',null
    ) order by r.fence desc),'[]'::jsonb) into receipts
    from private.local_release_receipts r
    where r.job_id=p_id and r.workspace_id=p_workspace and r.actor_id=actor;
    return receipts;
end;
$$;
revoke all on function public.read_local_release_receipts(uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function public.read_local_release_receipts(uuid,uuid) to authenticated;
commit;
