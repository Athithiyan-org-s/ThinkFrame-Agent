begin;
-- Shared validation and enqueue for manual and persistent pure-tool triggers.
create function private.validate_tool_workflow_plan(p_plan jsonb)
returns void language plpgsql security invoker set search_path='' as $$
declare node jsonb; identifiers text[]:=array[]::text[]; node_id text; dependency text;
begin
  if p_plan is null or jsonb_typeof(p_plan)<>'array'
    or octet_length(p_plan::text)>32768 then
    raise exception 'Invalid workflow' using errcode='22023';
  end if;
  if jsonb_array_length(p_plan) not between 1 and 8 then
    raise exception 'Invalid workflow length' using errcode='22023';
  end if;
  -- A workflow is an ordered DAG: references may only point to prior nodes.
  for node in select value from jsonb_array_elements(p_plan) loop
    if jsonb_typeof(node)<>'object' then
      raise exception 'Invalid workflow node' using errcode='22023';
    end if;
    node_id:=node->>'id';
    dependency:=node->>'from_node';
    if jsonb_typeof(node->'id') is distinct from 'string'
      or node_id !~ '^[a-z][a-z0-9_-]{0,39}$' or node_id=any(identifiers)
      or jsonb_typeof(node->'tool') is distinct from 'string'
      or node->>'tool' not in ('text_stats','sha256','json_keys')
      or (node-'id'-'tool'-'input'-'from_node')<>'{}'::jsonb then
      raise exception 'Invalid workflow node' using errcode='22023';
    end if;
    if node ? 'input' then
      if node ? 'from_node' or jsonb_typeof(node->'input') is distinct from 'string'
        or octet_length(node->>'input')>8192 then
        raise exception 'Invalid workflow input' using errcode='22023';
      end if;
    elsif jsonb_typeof(node->'from_node') is distinct from 'string'
      or not dependency=any(identifiers) then
      raise exception 'Invalid workflow dependency' using errcode='22023';
    end if;
    identifiers:=array_append(identifiers,node_id);
  end loop;
end $$;
revoke all on function private.validate_tool_workflow_plan(jsonb) from public,anon,authenticated,service_role;

create function private.enqueue_tool_workflow_for_actor(p_id uuid,p_workspace uuid,actor uuid,p_plan jsonb)
returns jsonb language plpgsql security invoker set search_path='' as $$
declare
  j private.durable_jobs%rowtype; r private.tool_workflow_runs%rowtype;
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor) then
    raise exception 'Forbidden' using errcode='42501';
  end if;
  if p_id is null then raise exception 'Invalid workflow id' using errcode='22023'; end if;
  perform private.validate_tool_workflow_plan(p_plan);
  perform pg_advisory_xact_lock(hashtextextended(p_id::text,0));
  select * into r from private.tool_workflow_runs where id=p_id;
  if found then
    if (r.workspace_id,r.actor_id,r.plan) is distinct from (p_workspace,actor,p_plan) then
      raise exception 'Workflow conflict' using errcode='23505';
    end if;
    select * into strict j from private.durable_jobs where id=p_id;
    return private.job_projection(j);
  end if;
  perform pg_advisory_xact_lock(hashtextextended(p_workspace::text||actor::text,3));
  if (select count(*) from private.tool_workflow_runs
      where workspace_id=p_workspace and actor_id=actor and created_at>clock_timestamp()-interval '1 hour')>=20
    or (select count(*) from private.durable_jobs
        where workspace_id=p_workspace and actor_id=actor and kind='workflow_run'
          and state in ('queued','running'))>=4 then
    raise exception 'Workflow capacity reached' using errcode='22023';
  end if;
  perform private.enqueue_durable_job_impl(p_id,p_workspace,actor,'workflow_run',p_id,
    clock_timestamp()+interval '5 minutes',3);
  insert into private.tool_workflow_runs(id,workspace_id,actor_id,plan)
    values(p_id,p_workspace,actor,p_plan);
  select * into strict j from private.durable_jobs where id=p_id;
  return private.job_projection(j);
end $$;
revoke all on function private.enqueue_tool_workflow_for_actor(uuid,uuid,uuid,jsonb) from public,anon,authenticated,service_role;
create or replace function private.submit_tool_workflow_impl(p_id uuid,p_workspace uuid,p_plan jsonb)
returns jsonb language sql security definer set search_path='' as $$
  select private.enqueue_tool_workflow_for_actor(p_id,p_workspace,auth.uid(),p_plan)
$$;

create table private.workflow_schedules (
  id uuid primary key,
  workspace_id uuid not null references public.workspaces(id) on delete cascade,
  actor_id uuid not null references auth.users(id) on delete cascade,
  plan jsonb not null check(jsonb_typeof(plan)='array' and octet_length(plan::text)<=32768),
  title text not null check(length(btrim(title)) between 1 and 120),
  trigger_kind text not null check(trigger_kind in ('interval','webhook')),
  interval_minutes integer,
  max_runs integer not null check(max_runs between 1 and 100),
  runs_created integer not null default 0 check(runs_created>=0 and runs_created<=max_runs),
  state text not null default 'active' check(state in ('active','paused','finished','revoked','expired')),
  revision integer not null default 1 check(revision between 1 and 2147483647),
  next_at timestamptz,
  last_job_id uuid,
  last_outcome text check(last_outcome in ('queued','capacity_skipped','revoked','expired')),
  created_at timestamptz not null default clock_timestamp(),
  expires_at timestamptz not null,
  check((trigger_kind='interval' and interval_minutes between 15 and 1440) or
    (trigger_kind='webhook' and interval_minutes is null and next_at is null)),
  check(expires_at>created_at and expires_at<=created_at+interval '7 days'),
  check(state<>'active' or trigger_kind<>'interval' or next_at is not null)
);
create index workflow_schedule_due_idx on private.workflow_schedules(next_at,id)
  where state='active' and trigger_kind='interval';
create index workflow_schedule_actor_idx on private.workflow_schedules(workspace_id,actor_id,created_at desc,id);
create table private.workflow_trigger_receipts (
  schedule_id uuid not null references private.workflow_schedules(id) on delete cascade,
  event_id uuid not null,
  job_id uuid not null unique references private.durable_jobs(id) on delete cascade,
  created_at timestamptz not null default clock_timestamp(),
  primary key(schedule_id,event_id)
);
alter table private.workflow_schedules enable row level security;
alter table private.workflow_schedules force row level security;
alter table private.workflow_trigger_receipts enable row level security;
alter table private.workflow_trigger_receipts force row level security;
revoke all on private.workflow_schedules,private.workflow_trigger_receipts from public,anon,authenticated,service_role;

create function private.workflow_schedule_projection(s private.workflow_schedules)
returns jsonb language sql stable security invoker set search_path='' as $$
  select jsonb_build_object('id',(s).id,'workspace_id',(s).workspace_id,'actor_id',(s).actor_id,
    'title',(s).title,'plan',(s).plan,'trigger_kind',(s).trigger_kind,'interval_minutes',(s).interval_minutes,
    'max_runs',(s).max_runs,'runs_created',(s).runs_created,
    'state',case when (s).state in ('active','paused') and (s).expires_at<=now() then 'expired' else (s).state end,
    'revision',(s).revision,'next_at',(s).next_at,'last_job_id',(s).last_job_id,'last_outcome',(s).last_outcome,
    'created_at',(s).created_at,'expires_at',(s).expires_at)
$$;
revoke all on function private.workflow_schedule_projection(private.workflow_schedules) from public,anon,authenticated,service_role;

create function private.create_workflow_schedule_impl(p_id uuid,p_workspace uuid,p_title text,p_plan jsonb,
    p_trigger text,p_interval integer,p_max_runs integer,p_consent boolean)
returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); s private.workflow_schedules%rowtype; stamp timestamptz:=clock_timestamp();
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor) then
    raise exception 'Forbidden' using errcode='42501';
  end if;
  if p_consent is distinct from true or p_id is null or p_title is null
    or length(btrim(p_title)) not between 1 and 120 or octet_length(p_title)>480
    or p_trigger is null or p_trigger not in ('interval','webhook')
    or (p_trigger='interval' and (p_interval is null or p_interval not between 15 and 1440))
    or (p_trigger='webhook' and p_interval is not null)
    or p_max_runs is null or p_max_runs not between 1 and 100 then
    raise exception 'Invalid schedule' using errcode='22023';
  end if;
  perform private.validate_tool_workflow_plan(p_plan);
  perform pg_advisory_xact_lock(hashtextextended(p_id::text,13));
  select * into s from private.workflow_schedules where id=p_id;
  if found then
    if (s.workspace_id,s.actor_id,s.title,s.plan,s.trigger_kind,s.interval_minutes,s.max_runs) is distinct from
      (p_workspace,actor,p_title,p_plan,p_trigger,p_interval,p_max_runs) then raise exception 'Schedule conflict' using errcode='23505'; end if;
    return private.workflow_schedule_projection(s);
  end if;
  perform pg_advisory_xact_lock(hashtextextended(p_workspace::text||actor::text,14));
  if (select count(*) from private.workflow_schedules where workspace_id=p_workspace and actor_id=actor
    and state in ('active','paused') and expires_at>stamp)>=10
    or (select count(*) from private.workflow_schedules where workspace_id=p_workspace and actor_id=actor)>=100 then
    raise exception 'Schedule capacity reached' using errcode='22023';
  end if;
  insert into private.workflow_schedules(id,workspace_id,actor_id,title,plan,trigger_kind,interval_minutes,max_runs,next_at,created_at,expires_at)
    values(p_id,p_workspace,actor,p_title,p_plan,p_trigger,p_interval,p_max_runs,
      case when p_trigger='interval' then stamp+make_interval(mins=>p_interval) end,stamp,stamp+interval '7 days')
    returning * into s;
  insert into public.audit_events(actor_user_id,workspace_id,event_type,metadata)
    values(actor,p_workspace,'workflow.schedule.created',jsonb_build_object('schedule_id',s.id,'trigger',s.trigger_kind));
  return private.workflow_schedule_projection(s);
end $$;

create function private.list_workflow_schedules_impl(p_workspace uuid)
returns jsonb language sql stable security definer set search_path='' as $$
  select coalesce(jsonb_agg(data order by created_at desc,id),'[]'::jsonb) from (
    select s.id,s.created_at,private.workflow_schedule_projection(s) data
    from private.workflow_schedules s where s.workspace_id=p_workspace and s.actor_id=auth.uid()
      and private.job_actor_allowed(s.workspace_id,s.actor_id)
    order by s.created_at desc,s.id limit 20
  ) bounded
$$;

create function private.change_workflow_schedule_impl(p_id uuid,p_workspace uuid,p_revision integer,p_action text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); s private.workflow_schedules%rowtype; target text; stamp timestamptz:=clock_timestamp();
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor) then
    raise exception 'Forbidden' using errcode='42501';
  end if;
  if p_revision is null or p_revision<1 or p_action is null or p_action not in ('pause','resume','revoke') then
    raise exception 'Invalid schedule change' using errcode='22023';
  end if;
  select * into s from private.workflow_schedules where id=p_id and workspace_id=p_workspace and actor_id=actor for update;
  if not found then raise exception 'Forbidden' using errcode='42501'; end if;
  target:=case p_action when 'pause' then 'paused' when 'resume' then 'active' else 'revoked' end;
  if s.state=target and s.revision=p_revision+1::bigint then return private.workflow_schedule_projection(s); end if;
  if s.revision<>p_revision or s.revision>=2147483647 or s.expires_at<=stamp
    or s.state not in ('active','paused') or s.runs_created>=s.max_runs then
    raise exception 'Schedule changed' using errcode='23505';
  end if;
  update private.workflow_schedules set state=target,revision=revision+1,
    next_at=case when target='active' and trigger_kind='interval' then stamp+make_interval(mins=>interval_minutes) end
    where id=s.id returning * into s;
  insert into public.audit_events(actor_user_id,workspace_id,event_type,metadata)
    values(actor,p_workspace,'workflow.schedule.'||target,jsonb_build_object('schedule_id',s.id));
  return private.workflow_schedule_projection(s);
end $$;

-- The row lock serializes manual and automated events. This internal helper
-- accepts only a locked, current schedule, never arbitrary caller input.
create function private.enqueue_workflow_schedule_event(s private.workflow_schedules,p_event uuid)
returns jsonb language plpgsql security invoker set search_path='' as $$
declare run_id uuid:=gen_random_uuid(); result jsonb;
begin
  if s.state<>'active' or s.expires_at<=clock_timestamp() or s.runs_created>=s.max_runs
    or not private.job_actor_allowed(s.workspace_id,s.actor_id) then raise exception 'Schedule unavailable' using errcode='42501'; end if;
  result:=private.enqueue_tool_workflow_for_actor(run_id,s.workspace_id,s.actor_id,s.plan);
  insert into private.workflow_trigger_receipts(schedule_id,event_id,job_id) values(s.id,p_event,run_id);
  update private.workflow_schedules set runs_created=runs_created+1,
    state=case when runs_created+1>=max_runs then 'finished' else 'active' end,
    next_at=case when runs_created+1<max_runs and trigger_kind='interval' then clock_timestamp()+make_interval(mins=>interval_minutes) end,
    last_job_id=run_id,last_outcome='queued'
    where id=s.id;
  return result;
end $$;
revoke all on function private.enqueue_workflow_schedule_event(private.workflow_schedules,uuid) from public,anon,authenticated,service_role;

create function private.trigger_workflow_schedule_impl(p_id uuid,p_workspace uuid,p_event uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); s private.workflow_schedules%rowtype; j private.durable_jobs%rowtype;
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor) or p_event is null then
    raise exception 'Forbidden' using errcode='42501';
  end if;
  select * into s from private.workflow_schedules where id=p_id and workspace_id=p_workspace
    and actor_id=actor and trigger_kind='webhook' for update;
  if not found then raise exception 'Forbidden' using errcode='42501'; end if;
  select q.* into j from private.workflow_trigger_receipts e join private.durable_jobs q on q.id=e.job_id
    where e.schedule_id=s.id and e.event_id=p_event and q.workspace_id=p_workspace and q.actor_id=actor and q.kind='workflow_run';
  if found then return private.job_projection(j); end if;
  return private.enqueue_workflow_schedule_event(s,p_event);
end $$;

-- Each call advances at most one row. A committed job and next tick are one
-- transaction. Missed intervals do not burst-replay. No external tool effects.
create function private.dispatch_due_workflow_schedule_impl()
returns text language plpgsql security definer set search_path='' as $$
declare s private.workflow_schedules%rowtype; stamp timestamptz:=clock_timestamp();
begin
  select * into s from private.workflow_schedules where state='active' and trigger_kind='interval' and next_at<=stamp
    order by next_at,id limit 1 for update skip locked;
  if not found then return 'IDLE'; end if;
  if s.expires_at<=stamp or s.runs_created>=s.max_runs then
    update private.workflow_schedules set state='expired',next_at=null,last_outcome='expired' where id=s.id;
    return 'EXPIRED';
  end if;
  if not private.job_actor_allowed(s.workspace_id,s.actor_id) then
    update private.workflow_schedules set state='revoked',next_at=null,last_outcome='revoked' where id=s.id;
    return 'REVOKED';
  end if;
  begin
    perform private.enqueue_workflow_schedule_event(s,gen_random_uuid());
  exception when sqlstate '22023' then
    -- The same actor-wide durable job cap applies to scheduled work.
    update private.workflow_schedules set next_at=clock_timestamp()+make_interval(mins=>interval_minutes),
      last_outcome='capacity_skipped' where id=s.id;
    return 'CAPACITY_SKIPPED';
  end;
  return 'QUEUED';
end $$;

revoke all on function private.create_workflow_schedule_impl(uuid,uuid,text,jsonb,text,integer,integer,boolean) from public,anon,authenticated,service_role;
grant execute on function private.create_workflow_schedule_impl(uuid,uuid,text,jsonb,text,integer,integer,boolean) to authenticated;
create function public.create_workflow_schedule(p_id uuid,p_workspace uuid,p_title text,p_plan jsonb,p_trigger text,p_interval integer,p_max_runs integer,p_consent boolean) returns jsonb
language sql security invoker set search_path='' as $$ select private.create_workflow_schedule_impl(p_id,p_workspace,p_title,p_plan,p_trigger,p_interval,p_max_runs,p_consent) $$;
revoke all on function public.create_workflow_schedule(uuid,uuid,text,jsonb,text,integer,integer,boolean) from public,anon,authenticated,service_role;
grant execute on function public.create_workflow_schedule(uuid,uuid,text,jsonb,text,integer,integer,boolean) to authenticated;
revoke all on function private.list_workflow_schedules_impl(uuid) from public,anon,authenticated,service_role;
grant execute on function private.list_workflow_schedules_impl(uuid) to authenticated;
create function public.list_workflow_schedules(p_workspace uuid) returns jsonb
language sql security invoker set search_path='' as $$ select private.list_workflow_schedules_impl(p_workspace) $$;
revoke all on function public.list_workflow_schedules(uuid) from public,anon,authenticated,service_role;
grant execute on function public.list_workflow_schedules(uuid) to authenticated;
revoke all on function private.change_workflow_schedule_impl(uuid,uuid,integer,text) from public,anon,authenticated,service_role;
grant execute on function private.change_workflow_schedule_impl(uuid,uuid,integer,text) to authenticated;
create function public.change_workflow_schedule(p_id uuid,p_workspace uuid,p_revision integer,p_action text) returns jsonb
language sql security invoker set search_path='' as $$ select private.change_workflow_schedule_impl(p_id,p_workspace,p_revision,p_action) $$;
revoke all on function public.change_workflow_schedule(uuid,uuid,integer,text) from public,anon,authenticated,service_role;
grant execute on function public.change_workflow_schedule(uuid,uuid,integer,text) to authenticated;
revoke all on function private.trigger_workflow_schedule_impl(uuid,uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function private.trigger_workflow_schedule_impl(uuid,uuid,uuid) to authenticated;
create function public.trigger_workflow_schedule(p_id uuid,p_workspace uuid,p_event uuid) returns jsonb
language sql security invoker set search_path='' as $$ select private.trigger_workflow_schedule_impl(p_id,p_workspace,p_event) $$;
revoke all on function public.trigger_workflow_schedule(uuid,uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function public.trigger_workflow_schedule(uuid,uuid,uuid) to authenticated;
revoke all on function private.dispatch_due_workflow_schedule_impl() from public,anon,authenticated,service_role;
grant execute on function private.dispatch_due_workflow_schedule_impl() to service_role;
create function public.dispatch_due_workflow_schedule() returns text
language sql security invoker set search_path='' as $$ select private.dispatch_due_workflow_schedule_impl() $$;
revoke all on function public.dispatch_due_workflow_schedule() from public,anon,authenticated,service_role;
grant execute on function public.dispatch_due_workflow_schedule() to service_role;
commit;
