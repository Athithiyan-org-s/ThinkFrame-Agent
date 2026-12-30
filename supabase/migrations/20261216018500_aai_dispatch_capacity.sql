-- Claims admit one worker to a host. Each socket dispatch additionally
-- consumes a slot until its outcome is durably recorded.
begin;
create function private.require_aai_dispatch_capacity() returns trigger
language plpgsql security definer set search_path='' as $$
declare slots integer;
begin
  -- begin_aai_sandbox_dispatch holds the job lock across this insert.
  select least(a.initial_width,w.cpu_slots,coalesce(w.ram_free_mb,0)/128)::integer into slots
    from private.aai_live_workers w join private.aai_bound_attempts a
      on a.job_id=w.job_id and a.job_fence=w.job_fence and a.worker_id=w.worker_id
    where w.worker_id=new.worker_id and w.job_id=new.job_id and w.job_fence=new.job_fence
      and a.plan_id=new.plan_id and w.sandbox_ready
      and w.observed_at>clock_timestamp()-interval '10 seconds' for share of w;
  if slots is null or slots<1 or slots<=(select count(*) from private.aai_sandbox_dispatches d
    where d.job_id=new.job_id and d.outcome_id is null) then
    raise exception 'No current dispatch slot' using errcode='23505';
  end if;
  return new;
end $$;
revoke all on function private.require_aai_dispatch_capacity() from public,anon,authenticated,service_role;
create trigger require_aai_dispatch_capacity before insert on private.aai_sandbox_dispatches
  for each row execute function private.require_aai_dispatch_capacity();
commit;
