begin;
-- Bind before the run becomes claimable. A worker on another resident model
-- must never consume an attempt just to discover a different objective route.
create function private.pin_objective_route() returns trigger
language plpgsql security definer set search_path='' as $$
declare
    p_route jsonb := new.route;
    maximum integer;
    engine text;
    identity text;
    expected text;
begin
    select max_output into strict maximum from private.local_ai_runs where id=new.run_id;
  if jsonb_typeof(p_route)='object' and p_route->>'mode'='registered'
    and (p_route-array['mode','alias','engine','artifact_digest','inventory_digest','revision','device','device_identity','max_output'])='{}'::jsonb
    and p_route ?& array['mode','alias','engine','artifact_digest','inventory_digest','revision','device','device_identity','max_output']
    and coalesce(p_route->>'artifact_digest','') ~ '^[0-9a-f]{64}$'
    and coalesce(p_route->>'inventory_digest','') ~ '^[0-9a-f]{64}$'
    and coalesce(p_route->>'revision','') ~ '^[a-zA-Z0-9._-]{1,80}$'
    and p_route->>'engine' in ('llama.cpp','transformers')
    and jsonb_typeof(p_route->'max_output')='number'
    and coalesce(p_route->>'max_output','') ~ '^[0-9]{1,3}$' then
    if (p_route->>'max_output')::integer not between maximum and 512 then
      raise exception 'Route budget denied' using errcode='22023';
    end if;
    engine:=case when p_route->>'engine'='llama.cpp' then 'llama' else 'transformers' end;
    identity:=p_route->>'device_identity';
    if not coalesce((p_route->>'device'='cpu' and identity='cpu') or
        (p_route->>'device'='cuda' and identity ~ '^GPU-[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$'
         and identity<>'GPU-00000000-0000-0000-0000-000000000000'),false) then
      raise exception 'Route device denied' using errcode='22023';
    end if;
    expected:='thinkframe-local-'||(p_route->>'artifact_digest')||'-'||engine||'-'||identity;
    if p_route->>'alias' is distinct from expected then
      raise exception 'Route alias denied' using errcode='22023';
    end if;
  else
    raise exception 'Invalid registered route';
  end if;
    update private.local_ai_runs r set model_route=new.route
    where r.id=new.run_id and (r.model_route is null or r.model_route=new.route)
      and exists(select from private.durable_jobs j where j.id=r.id and j.kind='local_chat'
          and j.workspace_id=new.workspace_id and j.actor_id=new.actor_id
          and j.state='queued' and j.attempt=0);
    if not found then raise exception 'Objective route conflict'; end if;
    return new;
end;
$$;
revoke all on function private.pin_objective_route() from public,anon,authenticated,service_role;
create trigger pin_objective_route after insert on private.objective_model_runs
for each row execute function private.pin_objective_route();

create table private.residency_requests (
    run_id uuid primary key references private.objective_model_runs(run_id) on delete cascade,
    worker_id uuid not null,
    fence integer not null check(fence between 1 and 3),
    lease_until timestamptz not null,
    requested_at timestamptz not null default clock_timestamp(),
    published_at timestamptz
);
alter table private.residency_requests enable row level security;
revoke all on private.residency_requests from public,anon,authenticated,service_role;

create function public.claim_pinned_residency(p_worker uuid,p_workspace uuid,p_actor uuid,
    p_routes jsonb,p_current jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
    binding private.objective_model_runs%rowtype;
    ticket private.residency_requests%rowtype;
    expires timestamptz;
begin
    if auth.role() is distinct from 'service_role' or p_worker is null
       or jsonb_typeof(p_routes) is distinct from 'array' or jsonb_array_length(p_routes)>32
       or p_current->>'mode' is distinct from 'registered' then raise exception 'Forbidden'; end if;
    if private.job_actor_allowed(p_workspace,p_actor) is not true then return '{}'::jsonb; end if;
    select b.* into binding from private.objective_model_runs b
      join private.local_ai_runs r on r.id=b.run_id and r.model_route=b.route
      join private.durable_jobs j on j.id=b.run_id and j.actor_id=b.actor_id and j.workspace_id=b.workspace_id
      join private.objective_intakes o on o.id=b.objective_id and o.version=b.objective_version
        and o.actor_id=b.actor_id and o.workspace_id=b.workspace_id
      left join private.residency_requests t on t.run_id=b.run_id
    where b.workspace_id=p_workspace and b.actor_id=p_actor and j.kind='local_chat'
      and j.state='queued' and j.attempt<j.max_attempts and j.available_at<=clock_timestamp()
      and j.deadline>clock_timestamp()+interval '15 seconds' and j.cancel_requested_at is null
      and j.effect_started_at is null and r.expires_at>clock_timestamp()
      and o.cancelled_at is null and o.erased_at is null and o.expires_at>clock_timestamp()
      and (t.run_id is null or (t.fence<3 and t.lease_until<clock_timestamp()))
      and exists(select from jsonb_array_elements(p_routes) a where a.value=b.route)
      and private.entitlement_job_allowed(j.workspace_id,j.kind,j.id,true)
      and (private.entitlement_subscription(j.workspace_id) is null or
           private.entitlement_compute_allowed(j.workspace_id,b.route->>'device',j.deadline))
    order by j.available_at,j.created_at,j.id limit 1 for update of j skip locked;
    if not found or binding.route=p_current then return '{}'::jsonb; end if;
    expires:=clock_timestamp()+interval '12 seconds';
    insert into private.residency_requests as t(run_id,worker_id,fence,lease_until)
      values(binding.run_id,p_worker,1,expires)
      on conflict(run_id) do update set worker_id=p_worker,fence=t.fence+1,
        lease_until=expires,requested_at=clock_timestamp(),published_at=null
      where t.lease_until<clock_timestamp() and t.fence<3 returning * into ticket;
    if not found then return '{}'::jsonb; end if;
    return jsonb_build_object('id',ticket.run_id,'fence',ticket.fence,'route',binding.route);
end;
$$;

create function public.record_pinned_residency(p_worker uuid,p_id uuid,p_fence integer)
returns boolean language plpgsql security definer set search_path='' as $$
begin
    if auth.role() is distinct from 'service_role' then raise exception 'Forbidden'; end if;
    update private.residency_requests set published_at=clock_timestamp(),
      lease_until=clock_timestamp()+interval '210 seconds'
    where run_id=p_id and worker_id=p_worker and fence=p_fence
      and lease_until>clock_timestamp() and published_at is null;
    return found;
end;
$$;
revoke all on function public.claim_pinned_residency(uuid,uuid,uuid,jsonb,jsonb),
    public.record_pinned_residency(uuid,uuid,integer) from public,anon,authenticated;
grant execute on function public.claim_pinned_residency(uuid,uuid,uuid,jsonb,jsonb),
    public.record_pinned_residency(uuid,uuid,integer) to service_role;
commit;
