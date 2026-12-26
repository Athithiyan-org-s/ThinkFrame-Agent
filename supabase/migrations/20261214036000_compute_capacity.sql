-- Registered deployments advertise only during an authenticated worker poll.
-- A reservation is the existing durable job lease, including its fence.
begin;
create table private.compute_listeners (
  identity text primary key,
  device text not null,
  route jsonb not null,
  workspaces uuid[] not null,
  slots integer not null check(slots between 1 and 2),
  seen_at timestamptz not null
);
create table private.compute_allocations (
  job_id uuid primary key references private.durable_jobs on delete cascade,
  fence bigint not null,
  identity text not null,
  device text not null,
  opened_at timestamptz not null default clock_timestamp()
);
create index compute_device on private.compute_allocations(device,job_id);
alter table private.compute_listeners enable row level security;
alter table private.compute_listeners force row level security;
alter table private.compute_allocations enable row level security;
alter table private.compute_allocations force row level security;
revoke all on private.compute_listeners,private.compute_allocations from public,anon,authenticated,service_role;

create function private.compute_free(device_id text,route_key text,capacity integer)
returns boolean language sql security definer set search_path='' as $$
  select count(*)<capacity and coalesce(bool_and(a.identity=route_key),true)
    from private.compute_allocations a join private.durable_jobs j on j.id=a.job_id and j.fence=a.fence
    where a.device=device_id and j.state='running' and j.lease_until>clock_timestamp()
$$;
create function private.compute_admit(r jsonb,w uuid[],capacity integer)
returns boolean language plpgsql security definer set search_path='' as $$
declare device_id text:=coalesce(r->>'device_identity',r->>'device');
  k text:=encode(sha256(convert_to(r::text,'UTF8')),'hex');
begin
  if device_id is null or device_id !~ '^(cpu|GPU-[a-f0-9-]{36})$' or w is null
    or cardinality(w) not between 1 and 100 or array_position(w,null) is not null
    or capacity is null or capacity not between 1 and 2 or octet_length(r::text)>1024 then
    raise exception 'Invalid resource' using errcode='22023'; end if;
  if not pg_try_advisory_xact_lock(hashtextextended(device_id,3901)) then return false; end if;
  insert into private.compute_listeners as l values(k,device_id,r,w,capacity,clock_timestamp())
    on conflict(identity) do update set seen_at=excluded.seen_at,workspaces=excluded.workspaces,slots=excluded.slots
    where l.seen_at<clock_timestamp()-interval '10 seconds' or l.workspaces<>w or l.slots<>capacity;
  return private.compute_free(device_id,k,capacity);
end $$;

create function private.compute_record(job jsonb,r jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
begin
  if job is null then return null; end if;
  insert into private.compute_allocations(job_id,fence,identity,device)
    values((job->>'id')::uuid,(job->>'fence')::bigint,encode(sha256(convert_to(r::text,'UTF8')),'hex'),
           coalesce(r->>'device_identity',r->>'device'))
    on conflict(job_id) do update set fence=excluded.fence,identity=excluded.identity,device=excluded.device,
      opened_at=excluded.opened_at;
  return job;
end $$;

create function public.claim_text_capacity(p_worker uuid,p_lease_seconds integer,p_route jsonb,p_workspaces uuid[],p_slots integer)
returns jsonb language plpgsql security definer set search_path='' as $$
declare job jsonb;
begin
  if p_route is null or p_route->>'mode' is distinct from 'registered'
    or (p_slots=2 and p_route->>'engine' is distinct from 'llama.cpp') then
    raise exception 'Invalid text deployment' using errcode='22023'; end if;
  if not private.compute_admit(p_route,p_workspaces,p_slots) then return null; end if;
  job:=private.claim_durable_job_scoped_impl(p_worker,p_lease_seconds,array['local_chat']::text[],p_route,p_workspaces);
  return private.compute_record(job,p_route);
end $$;
create or replace function public.claim_registered_local_job(p_worker uuid,p_lease_seconds integer,p_route jsonb,p_workspaces uuid[])
returns jsonb language sql security definer set search_path='' as $$
  select public.claim_text_capacity(p_worker,p_lease_seconds,p_route,p_workspaces,1)
$$;

alter function public.claim_neural_job(uuid,integer,jsonb) set schema private;
revoke all on function private.claim_neural_job(uuid,integer,jsonb) from public,anon,authenticated,service_role;
create function public.claim_neural_job(p_worker uuid,p_lease_seconds integer,p_routes jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare r jsonb; candidates jsonb:='[]'; job jsonb;
begin
  if jsonb_typeof(p_routes) is distinct from 'array' or jsonb_array_length(p_routes) not between 1 and 16 then
    raise exception 'Invalid deployment inventory' using errcode='22023'; end if;
  for r in select value from jsonb_array_elements(p_routes) order by value->>'device' loop
    if private.compute_admit(r,array[(r->>'workspace')::uuid],1) then
      candidates:=candidates||jsonb_build_array(r);
    end if;
  end loop;
  if candidates='[]'::jsonb then return null; end if;
  job:=private.claim_neural_job(p_worker,p_lease_seconds,candidates);
  if job is null then return null; end if;
  select route into strict r from private.neural_media where id=(job->>'id')::uuid;
  return private.compute_record(job,r);
end $$;

create function public.compute_availability(p_workspace uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); membership text; rules jsonb;
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor) then
    raise exception 'Forbidden' using errcode='42501'; end if;
  select role::text into strict membership from public.workspace_members where workspace_id=p_workspace
    and user_id=actor and status='active';
  select restrictions into rules from private.job_denials where workspace_id=p_workspace order by revision desc limit 1;
  return jsonb_build_object('workspace_id',p_workspace,'actor_id',actor,
    'denied',coalesce((select jsonb_agg(v->>'kind') from jsonb_array_elements(rules) v
                      where v->>'role'=membership),'[]'::jsonb),
    'listeners',coalesce((select jsonb_agg(jsonb_build_object('route',route,'slots',slots,
      'observed',seen_at,'available',private.compute_free(device,identity,slots))) from (
        select * from private.compute_listeners l where p_workspace=any(l.workspaces)
        and (l.seen_at>clock_timestamp()-interval '45 seconds' or exists(
          select from private.compute_allocations a join private.durable_jobs j on j.id=a.job_id and j.fence=a.fence
          where a.identity=l.identity and j.state='running' and j.lease_until>clock_timestamp()))
        order by seen_at desc limit 64) live),'[]'::jsonb));
end $$;
revoke all on function private.compute_free(text,text,integer),private.compute_admit(jsonb,uuid[],integer),
 private.compute_record(jsonb,jsonb),public.claim_text_capacity(uuid,integer,jsonb,uuid[],integer),
 public.claim_neural_job(uuid,integer,jsonb),public.compute_availability(uuid)
 from public,anon,authenticated,service_role;
grant execute on function public.claim_text_capacity(uuid,integer,jsonb,uuid[],integer),
 public.claim_neural_job(uuid,integer,jsonb) to service_role;
grant execute on function public.compute_availability(uuid) to authenticated;
commit;
