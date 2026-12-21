begin;
-- A process is ephemeral. Host keys identify shared capacity, not users.
create table private.aai_live_workers (
    worker_id uuid primary key,
    host_id uuid not null,
    observed_at timestamptz not null,
    cpu_slots integer not null check(cpu_slots >= 0),
    ram_free_mb bigint check(ram_free_mb >= 0),
    gpu_free_mb bigint check(gpu_free_mb >= 0),
    sandbox_ready boolean not null,
    job_id uuid references private.durable_jobs(id) on delete set null,
    job_fence bigint
);
create index aai_live_host on private.aai_live_workers(host_id, observed_at);
alter table private.aai_live_workers enable row level security;
revoke all on private.aai_live_workers from public,anon,authenticated,service_role;

create function public.aai_capacity_tick(
    p_worker uuid, p_host uuid, p_sample jsonb, p_claim boolean
) returns jsonb language plpgsql security definer set search_path='' as $$
declare
    w private.aai_live_workers%rowtype;
    claimed jsonb;
    ready boolean;
begin
    if auth.role() is distinct from 'service_role' or p_worker is null or p_host is null then
        raise exception 'Forbidden' using errcode='42501';
    end if;
    perform pg_advisory_xact_lock(hashtextextended(p_host::text, 272));
    insert into private.aai_live_workers as current_worker
        (worker_id,host_id,observed_at,cpu_slots,ram_free_mb,gpu_free_mb,sandbox_ready)
    values (p_worker,p_host,statement_timestamp(),(p_sample->>'cpu_count')::integer,
        (p_sample->>'ram_free_mb')::bigint,(p_sample->>'gpu_free_mb')::bigint,
        (p_sample->>'sandbox_ready')::boolean)
    on conflict(worker_id) do update set observed_at=excluded.observed_at,
        cpu_slots=excluded.cpu_slots, ram_free_mb=excluded.ram_free_mb,
        gpu_free_mb=excluded.gpu_free_mb, sandbox_ready=excluded.sandbox_ready
    where current_worker.host_id=excluded.host_id and current_worker.observed_at<=excluded.observed_at
    returning * into w;
    if not found then return null; end if;
    ready := w.sandbox_ready and w.cpu_slots>0 and coalesce(w.ram_free_mb,0)>=128
        and w.observed_at > clock_timestamp()-interval '10 seconds';
    if not p_claim then return jsonb_build_object('ready',ready); end if;
    if not ready or exists (
        select 1 from private.aai_live_workers other_worker
        join private.durable_jobs j on j.id=other_worker.job_id and j.fence=other_worker.job_fence
            and j.worker_id=other_worker.worker_id
        where other_worker.host_id=p_host and j.state='running'
    ) then return null; end if;
    claimed := public.claim_durable_job(p_worker,30,array['team_run']);
    if claimed->>'id' is not null then
        update private.aai_live_workers set job_id=(claimed->>'id')::uuid,
            job_fence=(claimed->>'fence')::bigint where worker_id=p_worker;
    end if;
    return claimed;
end;
$$;
revoke all on function public.aai_capacity_tick(uuid,uuid,jsonb,boolean) from public,anon,authenticated;
grant execute on function public.aai_capacity_tick(uuid,uuid,jsonb,boolean) to service_role;

create function public.aai_worker_availability(p_workspace uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare snapshot jsonb;
begin
    if auth.uid() is null or private.job_actor_allowed(p_workspace,auth.uid()) is not true then
        raise exception 'Forbidden' using errcode='42501';
    end if;
    with hosts as (
        select w.host_id,
            bool_or(w.observed_at>statement_timestamp()-interval '15 seconds' and
                w.sandbox_ready and w.cpu_slots>0 and w.ram_free_mb>=128) as ready,
            bool_or(j.id is not null) as busy
        from private.aai_live_workers w
        left join private.durable_jobs j on j.id=w.job_id and j.worker_id=w.worker_id
            and j.fence=w.job_fence and j.state='running'
        group by w.host_id
        having max(w.observed_at)>statement_timestamp()-interval '15 seconds'
    )
    select jsonb_build_object('ready_workers',count(*) filter(where ready and not busy),
        'busy_workers',count(*) filter(where busy),'observed_at',statement_timestamp())
    into snapshot from hosts;
    return snapshot;
end;
$$;
revoke all on function public.aai_worker_availability(uuid) from public,anon,service_role;
grant execute on function public.aai_worker_availability(uuid) to authenticated;
commit;
