-- After capacity_timeline and compute_capacity. Retain one interval per
-- registered claim until the corresponding job is purged. No prompt data.
begin;
create table private.compute_intervals (
  job_id uuid not null references private.durable_jobs on delete cascade,
  fence bigint not null,
  workspace_id uuid not null,
  workload text not null check(workload in ('local_chat','neural_media')),
  device_class text not null check(device_class in ('cpu','cuda')),
  started timestamptz not null,
  reserved_until timestamptz not null,
  closed timestamptz,
  outcome text,
  primary key(job_id,fence)
);
alter table private.compute_intervals enable row level security;
alter table private.compute_intervals force row level security;
revoke all on private.compute_intervals from public,anon,authenticated,service_role;
create index compute_by_workspace on private.compute_intervals(workspace_id,started);

create function private.compute_interval_open() returns trigger
language plpgsql security definer set search_path='' as $$
begin
  insert into private.compute_intervals(job_id,fence,workspace_id,workload,device_class,started,reserved_until)
    select j.id,j.fence,j.workspace_id,j.kind,case when new.device='cpu' then 'cpu' else 'cuda' end,
       new.opened_at,least(j.lease_until,j.deadline)
    from private.durable_jobs j where j.id=new.job_id and j.fence=new.fence
      and j.state='running' and j.lease_until>new.opened_at;
  if not found then raise exception 'Unbound compute lease' using errcode='42501'; end if;
  return new;
end $$;
create trigger compute_open after insert or update of fence on private.compute_allocations
  for each row execute function private.compute_interval_open();

create function private.compute_interval_tick() returns trigger
language plpgsql security definer set search_path='' as $$
begin
  if new.state='running' and new.fence=old.fence then
    update private.compute_intervals set reserved_until=least(new.deadline,new.lease_until)
      where job_id=old.id and fence=old.fence and closed is null;
  else
    update private.compute_intervals set closed=least(clock_timestamp(),reserved_until),
      outcome=case when new.fence<>old.fence or new.state='queued' or old.lease_until<=clock_timestamp()
        then 'interrupted' else new.state end
      where job_id=old.id and fence=old.fence and closed is null;
  end if;
  return new;
end $$;
create trigger compute_tick after update of state,fence,lease_until,deadline on private.durable_jobs
  for each row when (old.state='running' and old.kind in ('local_chat','neural_media'))
  execute function private.compute_interval_tick();
revoke all on function private.compute_interval_open(),private.compute_interval_tick()
  from public,anon,authenticated,service_role;

-- Preserve original permission checks, policy locks and history.
alter function private.capacity_timeline_impl(uuid,integer,integer,integer) rename to capacity_admissions_impl;
revoke all on function private.capacity_admissions_impl(uuid,integer,integer,integer)
  from public,anon,authenticated,service_role;
create function private.capacity_timeline_impl(w uuid,expected integer,m integer,d integer)
returns jsonb language plpgsql security definer set search_path='' as $$
declare report jsonb; since timestamptz; stamp timestamptz; slots jsonb;
begin
  report:=private.capacity_admissions_impl(w,expected,m,d);
  since:=date_trunc('month',(report->>'day')::timestamp) at time zone 'UTC';
  stamp:=clock_timestamp();
  select coalesce(jsonb_agg(to_jsonb(r) order by r.workload,r.device_class),'[]'::jsonb)
    into slots from (
      select workload, device_class, count(*) as attempts,
        count(*) filter(where closed is null and reserved_until>stamp) as active,
        count(*) filter(where outcome='succeeded') as succeeded,
        count(*) filter(where outcome='interrupted' or (closed is null and reserved_until<=stamp)) as interrupted,
        floor(sum(greatest(0,extract(epoch from least(stamp,coalesce(closed,reserved_until))-started)))*1000)::bigint as lease_ms
      from private.compute_intervals where workspace_id=w and started>=since and started<=stamp
        and started<since+interval '1 month' group by workload,device_class
    ) r;
  return report||jsonb_build_object('compute',slots);
end $$;
create or replace function public.capacity_timeline(w uuid,expected integer,m integer,d integer)
returns jsonb language sql security invoker set search_path='' as $$
  select private.capacity_timeline_impl(w,expected,m,d)
$$;
revoke all on function private.capacity_timeline_impl(uuid,integer,integer,integer)
  from public,anon,authenticated,service_role;
grant execute on function private.capacity_timeline_impl(uuid,integer,integer,integer) to authenticated;
commit;
