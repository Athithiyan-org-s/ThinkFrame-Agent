-- Unit 090: retain neural execution holds independently of worker leases.
-- The existing publication evidence is not strengthened by this migration.
begin;
create table private.neural_compute_holds (
  dispatch_id uuid primary key,
  job_id uuid not null,
  fence bigint not null check(fence>0),
  worker_id uuid not null,
  device text not null,
  kind text not null check(kind in ('invocation','checkpoint')),
  opened_at timestamptz not null,
  released_at timestamptz,
  check(released_at is null or released_at>=opened_at)
);
alter table private.neural_compute_holds enable row level security;
alter table private.neural_compute_holds force row level security;
revoke all on private.neural_compute_holds from public,anon,authenticated,service_role;
create index neural_compute_hold_device on private.neural_compute_holds(device)
  where released_at is null;
create index neural_compute_hold_job on private.neural_compute_holds(job_id,fence)
  where released_at is null;

-- Preserve surviving ambiguous attempts; do not infer release from the
-- durable job's current lease, terminal state, or reconciliation outcome.
-- No prompt, source bytes, artifact or user identity is copied.
insert into private.neural_compute_holds(dispatch_id,job_id,fence,worker_id,device,kind,opened_at)
select a.dispatch_id,a.job_id,a.fence,a.worker_id,
  coalesce(c.device,a.route->>'device'),'invocation',a.dispatched_at
from private.neural_invocation_attempts a
left join private.compute_allocations c on c.job_id=a.job_id and c.fence=a.fence
where a.process_reaped_at is null;
insert into private.neural_compute_holds(dispatch_id,job_id,fence,worker_id,device,kind,opened_at)
select a.id,a.job_id,a.fence,a.worker_id,
  coalesce(c.device,n.route->>'device'),'checkpoint',a.started_at
from private.neural_media_chunk_attempts a
join private.neural_media n on n.id=a.job_id
left join private.compute_allocations c on c.job_id=a.job_id and c.fence=a.fence
where a.process_released_at is null;

create function private.neural_compute_hold_open() returns trigger
language plpgsql security definer set search_path='' as $body$
declare d text; dispatch uuid; stamp timestamptz; category text;
begin
  select c.device into d from private.compute_allocations c
    join private.durable_jobs j on j.id=c.job_id and j.fence=c.fence
    where c.job_id=new.job_id and c.fence=new.fence and j.worker_id=new.worker_id
      and j.state='running' and j.lease_until>clock_timestamp()
      and j.deadline>clock_timestamp() and j.cancel_requested_at is null;
  if not found or not pg_try_advisory_xact_lock(hashtextextended(d,3901)) then
    raise exception 'Neural allocation admission unavailable' using errcode='42501';
  end if;
  if exists(select 1 from private.neural_compute_holds h
      where h.released_at is null and (h.device=d or h.job_id=new.job_id)) then
    raise exception 'Neural release requires reconciliation' using errcode='42501';
  end if;
  if tg_table_name='neural_invocation_attempts' then
    dispatch:=new.dispatch_id; stamp:=new.dispatched_at; category:='invocation';
  else
    dispatch:=new.id; stamp:=new.started_at; category:='checkpoint';
  end if;
  insert into private.neural_compute_holds(dispatch_id,job_id,fence,worker_id,device,kind,opened_at)
    values(dispatch,new.job_id,new.fence,new.worker_id,d,category,stamp);
  return new;
end
$body$;

create function private.neural_compute_hold_release() returns trigger
language plpgsql security definer set search_path='' as $body$
declare dispatch uuid; stamp timestamptz; category text;
begin
  if tg_table_name='neural_invocation_attempts' then
    if new.state<>'settled' or old.state='settled' or new.process_reaped_at is null then return new; end if;
    dispatch:=new.dispatch_id; stamp:=new.process_reaped_at; category:='invocation';
  else
    if new.state<>'published' or old.state='published' or new.process_released_at is null then return new; end if;
    dispatch:=new.id; stamp:=new.process_released_at; category:='checkpoint';
  end if;
  update private.neural_compute_holds set released_at=stamp
    where dispatch_id=dispatch and job_id=new.job_id and fence=new.fence
      and worker_id=new.worker_id and kind=category and released_at is null;
  if not found then raise exception 'Neural allocation release identity changed' using errcode='23505'; end if;
  return new;
end
$body$;
revoke all on function private.neural_compute_hold_open(),private.neural_compute_hold_release()
  from public,anon,authenticated,service_role;
create trigger neural_invocation_compute_open after insert on private.neural_invocation_attempts
  for each row execute function private.neural_compute_hold_open();
create trigger neural_checkpoint_compute_open after insert on private.neural_media_chunk_attempts
  for each row execute function private.neural_compute_hold_open();
create trigger neural_invocation_compute_release after update of state on private.neural_invocation_attempts
  for each row execute function private.neural_compute_hold_release();
create trigger neural_checkpoint_compute_release after update of state on private.neural_media_chunk_attempts
  for each row execute function private.neural_compute_hold_release();

alter function private.compute_free(text,text,integer) rename to compute_free_before_neural_holds;
revoke all on function private.compute_free_before_neural_holds(text,text,integer)
  from public,anon,authenticated,service_role;
create function private.compute_free(device_id text,route_key text,capacity integer)
returns boolean language sql security definer set search_path='' as $body$
  select not exists(select 1 from private.neural_compute_holds h
    where h.device=device_id and h.released_at is null)
    and private.compute_free_before_neural_holds(device_id,route_key,capacity)
$body$;
revoke all on function private.compute_free(text,text,integer)
  from public,anon,authenticated,service_role;
commit;
