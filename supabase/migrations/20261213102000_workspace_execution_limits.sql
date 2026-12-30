begin;
-- An additional admission ceiling. Provider quotas and receipts stay independent.
create table private.workspace_execution_limits (
  workspace_id uuid not null references public.workspaces(id) on delete cascade,
  revision integer not null check (revision>0),
  changed_by uuid references auth.users(id) on delete set null,
  changed_at timestamptz not null default clock_timestamp(),
  daily_jobs integer check (daily_jobs between 0 and 100000),
  primary key (workspace_id,revision)
);
create table private.workspace_execution_days (
  workspace_id uuid not null references public.workspaces(id) on delete cascade,
  utc_day date not null,
  admissions bigint not null check (admissions>=0),
  primary key (workspace_id,utc_day)
);
alter table private.workspace_execution_limits enable row level security;
alter table private.workspace_execution_limits force row level security;
alter table private.workspace_execution_days enable row level security;
alter table private.workspace_execution_days force row level security;
revoke all on private.workspace_execution_days, private.workspace_execution_limits
  from public,anon,authenticated,service_role;

create function private.record_job_admission() returns trigger
language plpgsql security definer set search_path='' as $$
declare ceiling integer; used bigint;
begin
  perform pg_advisory_xact_lock(hashtextextended(new.workspace_id::text,26));
  select daily_jobs into ceiling from private.workspace_execution_limits
    where workspace_id=new.workspace_id order by revision desc limit 1;
  insert into private.workspace_execution_days as d(workspace_id,utc_day,admissions)
    values(new.workspace_id,(clock_timestamp() at time zone 'UTC')::date,1)
    on conflict(workspace_id,utc_day) do update set admissions=d.admissions+1
    returning admissions into used;
  if used>ceiling then
    raise exception 'Workspace daily job limit reached' using errcode='22023';
  end if;
  return new;
end $$;
revoke all on function private.record_job_admission() from public,anon,authenticated,service_role;
create trigger workspace_job_admission after insert on private.durable_jobs
  for each row execute function private.record_job_admission();

insert into private.workspace_execution_days(workspace_id,utc_day,admissions)
select workspace_id,(created_at at time zone 'UTC')::date,count(*) from private.durable_jobs
where created_at>=date_trunc('day',now() at time zone 'UTC') at time zone 'UTC'
group by 1,2;

create index durable_workspace_time on private.durable_jobs(workspace_id,created_at desc);
create function private.workspace_execution_policy_impl(p_workspace uuid,p_revision integer,p_limit integer)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  actor uuid:=auth.uid(); version integer; ceiling integer; member_role text;
  today date:=(clock_timestamp() at time zone 'UTC')::date;
begin
  select role::text into member_role from public.workspace_members where workspace_id=p_workspace
    and user_id=actor and status='active' and role in ('owner','admin') for share;
  if not found or not private.job_actor_allowed(p_workspace,actor) then
    raise exception 'Forbidden' using errcode='42501';
  end if;
  if p_revision is not null then
    if member_role<>'owner' or current_setting('app.thinkframe_limit_writes',true) is distinct from 'on' then raise exception 'Owner only' using errcode='42501'; end if;
    perform pg_advisory_xact_lock(hashtextextended(p_workspace::text,26));
  end if;
  select revision,daily_jobs into version,ceiling from private.workspace_execution_limits
    where workspace_id=p_workspace order by revision desc limit 1;
  version:=coalesce(version,0);
  if p_revision is not null then
    if version<>p_revision then raise exception 'Policy changed' using errcode='23505'; end if;
    version:=version+1;
    ceiling:=p_limit;
    insert into private.workspace_execution_limits(workspace_id,revision,changed_by,daily_jobs)
      values(p_workspace,version,actor,ceiling);
  end if;
  return jsonb_build_object(
    'workspace_id',p_workspace,'revision',version,'can_edit',member_role='owner' and coalesce(current_setting('app.thinkframe_limit_writes',true)='on',false),'daily_jobs',ceiling,
    'day',today,'admissions',coalesce((select admissions from private.workspace_execution_days
       where workspace_id=p_workspace and utc_day=today),0),
    'activity',coalesce((select jsonb_agg(to_jsonb(a) order by kind) from (
      select kind,count(*) as retained,count(*) filter(where state='succeeded') as succeeded,
        count(*) filter(where state='failed') as failed,
        count(*) filter(where state in ('running','queued')) as active,
        round(avg(extract(epoch from (finished_at-created_at))*1000)
          filter(where finished_at>=created_at))::bigint as mean_completion_ms
      from private.durable_jobs where workspace_id=p_workspace and created_at>=today::timestamp at time zone 'UTC'
      group by kind) a),'[]'::jsonb),
    'changes',coalesce((select jsonb_agg(to_jsonb(c) order by revision desc) from (
      select revision,daily_jobs,changed_at,changed_by from private.workspace_execution_limits
      where workspace_id=p_workspace order by revision desc limit 10) c),'[]'::jsonb));
end $$;
create function public.workspace_execution_policy(p_workspace uuid,p_revision integer,p_limit integer)
returns jsonb language sql security invoker set search_path='' as $$
  select private.workspace_execution_policy_impl(p_workspace,p_revision,p_limit)
$$;
revoke all on function private.workspace_execution_policy_impl(uuid,integer,integer),
  public.workspace_execution_policy(uuid,integer,integer) from public,anon,authenticated,service_role;
grant execute on function private.workspace_execution_policy_impl(uuid,integer,integer),
  public.workspace_execution_policy(uuid,integer,integer) to authenticated;
commit;
