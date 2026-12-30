begin;
create table private.capacity_history(
  workspace_id uuid references public.workspaces on delete cascade,
  revision integer not null check(revision>0),
  changed_by uuid references auth.users on delete set null,
  changed_at timestamptz not null default clock_timestamp(),
  monthly integer check(monthly between 0 and 3100000),
  member_daily integer check(member_daily between 0 and 100000),
  primary key(workspace_id,revision)
);
create table private.member_admissions(
  workspace_id uuid references public.workspaces on delete cascade,
  actor_id uuid references auth.users on delete cascade,
  utc_day date not null,
  admissions bigint not null check(admissions>=0),
  primary key(workspace_id,utc_day,actor_id)
);
alter table private.member_admissions enable row level security;
alter table private.member_admissions force row level security;
alter table private.capacity_history enable row level security;
alter table private.capacity_history force row level security;
revoke all on private.member_admissions,private.capacity_history from public,anon,authenticated,service_role;

-- Serialize policy writes and all counters on the existing workspace lock.
-- One rejected admission rolls back every day and member counter together.
create or replace function private.record_job_admission() returns trigger
language plpgsql security definer set search_path='' as $$
declare ceiling integer; used bigint; today date; limits private.capacity_history%rowtype;
begin
  perform pg_advisory_xact_lock(hashtextextended(new.workspace_id::text,26));
  today:=(clock_timestamp() at time zone 'UTC')::date;
  select daily_jobs into ceiling from private.workspace_execution_limits
    where workspace_id=new.workspace_id order by revision desc limit 1;
  insert into private.workspace_execution_days as d(workspace_id,utc_day,admissions)
    values(new.workspace_id,today,1)
    on conflict(workspace_id,utc_day) do update set admissions=d.admissions+1
    returning admissions into used;
  if used>ceiling then
    raise exception 'Workspace daily job limit reached' using errcode='22023';
  end if;
  select * into limits from private.capacity_history where workspace_id=new.workspace_id order by revision desc limit 1;
  insert into private.member_admissions as m(workspace_id,actor_id,utc_day,admissions)
    values(new.workspace_id,new.actor_id,today,1)
    on conflict(workspace_id,utc_day,actor_id) do update set admissions=m.admissions+1
    returning admissions into used;
  if used>limits.member_daily or (limits.monthly is not null and limits.monthly<(
      select sum(admissions) from private.workspace_execution_days where workspace_id=new.workspace_id
        and utc_day between date_trunc('month',today::timestamp)::date and today)) then
    raise exception 'Workspace capacity exhausted' using errcode='22023';
  end if;
  return new;
end $$;

lock table private.durable_jobs in share row exclusive mode;
insert into private.member_admissions(workspace_id,actor_id,utc_day,admissions)
select workspace_id,actor_id,(created_at at time zone 'UTC')::date,count(*) from private.durable_jobs
  where created_at>=date_trunc('day',now() at time zone 'UTC') at time zone 'UTC' group by 1,2,3;

create function private.capacity_report_impl(w uuid,expected integer,m integer,d integer)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  actor uuid:=auth.uid(); owner boolean; editable boolean; today date; policy private.capacity_history%rowtype;
begin
  select role='owner' into owner from public.workspace_members where workspace_id=w and user_id=actor
    and status='active' and role in ('owner','admin') for share;
  if not found or not private.job_actor_allowed(w,actor) then raise exception 'Forbidden' using errcode='42501'; end if;
  editable:=owner and coalesce(current_setting('app.thinkframe_limit_writes',true)='on',false);
  if expected is not null then
    if not editable then raise exception 'Owner required' using errcode='42501'; end if;
    perform pg_advisory_xact_lock(hashtextextended(w::text,26));
  end if;
  today:=(clock_timestamp() at time zone 'UTC')::date;
  select * into policy from private.capacity_history where workspace_id=w order by revision desc limit 1;
  if expected is not null then
    if expected<>coalesce(policy.revision,0) then raise exception 'Capacity changed' using errcode='23505'; end if;
    insert into private.capacity_history(workspace_id,revision,changed_by,monthly,member_daily)
      values(w,expected+1,actor,m,d) returning * into policy;
    insert into public.audit_events(actor_user_id,workspace_id,event_type,metadata)
      values(actor,w,'workspace.capacity.changed',jsonb_build_object('revision',policy.revision,'monthly',m,'member_daily',d));
  end if;
  return jsonb_build_object('workspace_id',w,'day',today,'can_edit',editable,
    'revision',coalesce(policy.revision,0),'monthly',policy.monthly,'member_daily',policy.member_daily,
    'month_admitted',coalesce((select sum(admissions) from private.workspace_execution_days
      where workspace_id=w and utc_day between date_trunc('month',today::timestamp)::date and today),0),
    'peak_member',coalesce((select max(admissions) from private.member_admissions where workspace_id=w and utc_day=today),0),
    'roles',(select coalesce(jsonb_agg(to_jsonb(t) order by t.role),'[]') from (
      select s->>'role' as role,count(*) as calls,sum((s->>'prompt_tokens')::integer) as inputs,
        sum((s->>'completion_tokens')::integer) as outputs
        from private.durable_jobs j cross join lateral jsonb_array_elements(j.result->'steps') s
        where j.workspace_id=w and j.created_at>=today::timestamp at time zone 'UTC'
          and j.kind='local_chat' and j.state='succeeded'
        group by 1) t),
    'history',(select coalesce(jsonb_agg(to_jsonb(t) order by t.revision desc),'[]') from (
      select revision,changed_at,changed_by,monthly,member_daily from private.capacity_history
        where workspace_id=w order by revision desc limit 10) t));
end $$;
create function public.capacity_report(w uuid,expected integer,m integer,d integer)
returns jsonb language sql security invoker set search_path='' as $$
  select private.capacity_report_impl(w,expected,m,d)
$$;
revoke all on function private.capacity_report_impl(uuid,integer,integer,integer),public.capacity_report(uuid,integer,integer,integer)
  from public,anon,authenticated,service_role;
grant execute on function private.capacity_report_impl(uuid,integer,integer,integer),public.capacity_report(uuid,integer,integer,integer)
  to authenticated;
commit;
