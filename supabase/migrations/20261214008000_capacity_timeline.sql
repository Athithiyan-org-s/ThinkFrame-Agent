begin;
-- Read the same UTC admission ledger that enforces workspace ceilings.
-- This reports durable jobs only. No principal IDs, prompts or provider charges.
create function private.capacity_timeline_impl(w uuid,expected integer,m integer,d integer)
returns jsonb language plpgsql security definer set search_path='' as $$
declare report jsonb; today date; first_day date; series jsonb; ceiling integer;
begin
  if auth.uid() is null or private.job_actor_allowed(w,auth.uid()) is not true
      or not exists(select from public.workspace_members where workspace_id=w and user_id=auth.uid()
          and status='active' and role in ('owner','admin') for share) then
    raise exception 'Forbidden' using errcode='42501';
  end if;
  perform pg_advisory_xact_lock(hashtextextended(w::text,26));
  report:=private.capacity_report_impl(w,expected,m,d);
  today:=(report->>'day')::date;
  first_day:=date_trunc('month',today::timestamp)::date;
  select daily_jobs into ceiling from private.workspace_execution_limits
    where workspace_id=w order by revision desc limit 1;
  select jsonb_agg(coalesce(usage.admissions,0) order by offset_day) into series
    from generate_series(0,today-first_day) offset_day
      left join private.workspace_execution_days usage
        on usage.workspace_id=w and usage.utc_day=first_day+offset_day;
  return report||jsonb_build_object('daily_counts',series,'daily_ceiling',ceiling);
end $$;
create function public.capacity_timeline(w uuid,expected integer,m integer,d integer)
returns jsonb language sql security invoker set search_path='' as $$
  select private.capacity_timeline_impl(w,expected,m,d)
$$;
revoke all on function private.capacity_timeline_impl(uuid,integer,integer,integer),
  public.capacity_timeline(uuid,integer,integer,integer) from public,anon,authenticated,service_role;
grant execute on function private.capacity_timeline_impl(uuid,integer,integer,integer),
  public.capacity_timeline(uuid,integer,integer,integer) to authenticated;
commit;
