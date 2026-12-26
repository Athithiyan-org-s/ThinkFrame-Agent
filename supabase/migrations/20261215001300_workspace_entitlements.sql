-- Workspace-controlled execution restrictions, separate from money or grants.
-- Reuse the existing billing revision ledger and existing admission counters.
begin;

alter table private.billing_events drop constraint billing_events_action_check;
alter table private.billing_events add constraint billing_events_action_check check(action in (
  'subscribe','cancel','draft','issue','void','define_entitlements','withdraw_entitlements',
  'subscribe_entitlements','suspend_entitlements','cancel_entitlements','restore_entitlements',
  'renew_entitlements','expire_entitlements','configure_entitlement_renewal'));
alter table private.billing_plans
  add column entitlement_kind text check(entitlement_kind in ('definition','subscription')),
  add column entitlement_plan_id uuid,
  add column entitlement_definition_revision integer,
  add column entitlement_record jsonb,
  add foreign key(workspace_id,entitlement_definition_revision) references private.billing_plans(workspace_id,revision),
  add constraint billing_entitlement_record_check check(
    (entitlement_kind is null and entitlement_record is null and entitlement_plan_id is null and entitlement_definition_revision is null)
    or (entitlement_kind is not null and quote_id is null and tax_label is null and tax_bps is null and rate_minor is null
      and entitlement_plan_id is not null and entitlement_record->>'plan_id'=entitlement_plan_id::text
      and (entitlement_kind='subscription')=(entitlement_definition_revision is not null)
      and entitlement_record is not null and jsonb_typeof(entitlement_record)='object' and octet_length(entitlement_record::text)<=16384));
create index billing_entitlement_head on private.billing_plans(workspace_id,entitlement_kind,revision desc)
  where entitlement_kind is not null;
create index billing_entitlement_definition on private.billing_plans(workspace_id,(entitlement_record->>'plan_id'),revision desc)
  where entitlement_kind='definition';
alter table private.workspace_execution_days add column entitlement_resources jsonb not null default '{}'::jsonb
  check(jsonb_typeof(entitlement_resources)='object' and octet_length(entitlement_resources::text)<=2048);
alter table private.compute_intervals add column entitlement_time_ceiling_ms bigint
  check(entitlement_time_ceiling_ms between 0 and 86400000);


-- Seed only retained, authoritative reservations for the current UTC month.
-- Deleted historical private payloads or erased reservation rows are never
-- reconstructed. Subsequent charges survive domain-job retention/deletion in
-- the existing permanent daily ledger; none are refunded after uncertainty.
with amounts(workspace_id,utc_day,resource,amount) as (
  select b.workspace_id,(r.reserved_at at time zone 'UTC')::date,'local_input_tokens',r.input_tokens::bigint
    from private.local_prompt_reservations r join private.local_prompt_budgets b on b.root_id=r.root_id
  union all
  select b.workspace_id,(r.reserved_at at time zone 'UTC')::date,'local_output_tokens',r.output_tokens::bigint
    from private.local_prompt_reservations r join private.local_prompt_budgets b on b.root_id=r.root_id
  union all
  select q.workspace_id,(q.reserved_at at time zone 'UTC')::date,'gemini_tokens',c.token_ceiling
    from private.ai_scoped_quota_charges c join public.ai_free_quota_reservations q using(request_id)
    where c.scope_kind='workspace' and c.scope_key=q.workspace_id::text
  union all
  select j.workspace_id,(j.created_at at time zone 'UTC')::date,'media_jobs',1::bigint
    from private.neural_media n join private.durable_jobs j on j.id=n.id
  union all
  select i.workspace_id,(i.started at time zone 'UTC')::date,
    case when i.device_class='cuda' then 'gpu_time_reserved_ms' else 'cpu_time_reserved_ms' end,
    greatest(0,ceil(extract(epoch from j.deadline-i.started)*1000))::bigint
    from private.compute_intervals i join private.durable_jobs j on j.id=i.job_id
), totals as (
  select workspace_id,utc_day,resource,sum(amount)::bigint as amount from amounts
    where utc_day between date_trunc('month',clock_timestamp() at time zone 'UTC')::date
      and (clock_timestamp() at time zone 'UTC')::date
    group by workspace_id,utc_day,resource
), per_day as (
  select workspace_id,utc_day,jsonb_object_agg(resource,amount) as amounts from totals group by workspace_id,utc_day
)
insert into private.workspace_execution_days as existing(workspace_id,utc_day,admissions,entitlement_resources)
  select workspace_id,utc_day,0,amounts from per_day
  on conflict(workspace_id,utc_day) do update set entitlement_resources=excluded.entitlement_resources;

-- A transaction-local, exact-ID marker is set only after the existing
-- service-only graph workflow validator has accepted the internal plan. It
-- classifies the queue insert before its domain row exists; it is not a grant.
create function private.graph_controller_admission(p_id uuid) returns boolean
language sql stable security definer set search_path='' as $body$
  select auth.role()='service_role' and coalesce(current_setting('thinkframe.graph_controller_id',true),'')=p_id::text
$body$;
revoke all on function private.graph_controller_admission(uuid) from public,anon,authenticated,service_role;

create function private.entitlement_record_immutable() returns trigger
language plpgsql set search_path='' as $body$
begin
  if (old.entitlement_kind,old.entitlement_plan_id,old.entitlement_definition_revision,old.entitlement_record)
    is distinct from (new.entitlement_kind,new.entitlement_plan_id,new.entitlement_definition_revision,new.entitlement_record)
    or old.entitlement_kind is not null and (old.workspace_id,old.revision,old.quote_id,old.tax_label,old.tax_bps,old.rate_minor)
      is distinct from (new.workspace_id,new.revision,new.quote_id,new.tax_label,new.tax_bps,new.rate_minor) then
    raise exception 'Entitlement revisions are immutable' using errcode='23505'; end if;
  return new;
end
$body$;
create trigger billing_entitlement_immutable before update on private.billing_plans
  for each row execute function private.entitlement_record_immutable();

create function private.entitlement_feature_keys() returns text[] language sql immutable set search_path='' as $body$
  select array['chat','comparisons','agents','knowledge','workflows','tools','local_inference',
    'gemini_inference','speech','media','cpu_compute','gpu_compute']::text[]
$body$;
create function private.entitlement_limit_keys() returns text[] language sql immutable set search_path='' as $body$
  select array['daily_jobs','monthly_jobs','member_daily_jobs','concurrent_jobs',
    'local_input_tokens_monthly','local_output_tokens_monthly','gemini_tokens_monthly',
    'media_jobs_monthly','cpu_time_reserved_ms_monthly','gpu_time_reserved_ms_monthly']::text[]
$body$;

create function private.entitlement_definition_valid(p_definition jsonb) returns boolean
language plpgsql immutable set search_path='' as $body$
declare key text; features jsonb:=p_definition->'features'; limits jsonb:=p_definition->'limits'; ceiling bigint;
begin
  if jsonb_typeof(p_definition) is distinct from 'object'
    or p_definition-array['plan_id','name','seat_limit','member_limit','max_period_days','features','limits']<>'{}'::jsonb
    or not(p_definition ?& array['plan_id','name','seat_limit','member_limit','max_period_days','features','limits'])
    or coalesce(p_definition->>'plan_id','') !~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
    or jsonb_typeof(p_definition->'name') is distinct from 'string'
    or length(btrim(p_definition->>'name')) not between 1 and 80 or p_definition->>'name' ~ '[[:cntrl:]]'
    or jsonb_typeof(features) is distinct from 'object' or features-private.entitlement_feature_keys()<>'{}'::jsonb
    or not(features ?& private.entitlement_feature_keys())
    or exists(select 1 from jsonb_each(features) f where jsonb_typeof(f.value)<>'boolean')
    or jsonb_typeof(limits) is distinct from 'object' or limits-private.entitlement_limit_keys()<>'{}'::jsonb
    or not(limits ?& private.entitlement_limit_keys()) then return false; end if;
  foreach key in array array['seat_limit','member_limit','max_period_days'] loop
    if jsonb_typeof(p_definition->key) is distinct from 'number'
      or coalesce(p_definition->>key,'') !~ '^[0-9]{1,6}$' then return false; end if;
  end loop;
  if (p_definition->>'seat_limit')::integer not between 1 and 100000
    or (p_definition->>'member_limit')::integer not between (p_definition->>'seat_limit')::integer and 100000
    or (p_definition->>'max_period_days')::integer not between 1 and 366 then return false; end if;
  foreach key in array private.entitlement_limit_keys() loop
    if jsonb_typeof(limits->key) is distinct from 'number' or coalesce(limits->>key,'') !~ '^[0-9]{1,16}$' then return false; end if;
    ceiling:=(limits->>key)::bigint;
    if ceiling<0 or ceiling>case key
      when 'daily_jobs' then 100000 when 'monthly_jobs' then 3100000 when 'member_daily_jobs' then 100000
      when 'concurrent_jobs' then 128 when 'media_jobs_monthly' then 3100000
      when 'local_input_tokens_monthly' then 9007199254740991 when 'local_output_tokens_monthly' then 9007199254740991
      when 'gemini_tokens_monthly' then 9007199254740991 else 9007199254740991 end then return false; end if;
  end loop;
  return true;
exception when invalid_text_representation or numeric_value_out_of_range then return false;
end
$body$;

create function private.entitlement_subscription(p_workspace uuid) returns jsonb
language sql stable security definer set search_path='' as $body$
  select p.entitlement_record||jsonb_build_object('revision',p.revision)
  from private.billing_plans p where p.workspace_id=p_workspace and p.entitlement_kind='subscription'
  order by p.revision desc limit 1
$body$;

create function private.entitlement_effective_state(p_subscription jsonb,p_stamp timestamptz)
returns text language sql immutable set search_path='' as $body$
  select case when p_subscription is null then 'unmanaged'
    when p_subscription->>'state'<>'active' then p_subscription->>'state'
    when (p_subscription->>'expires_at')::timestamptz>p_stamp then 'active'
    when p_subscription->>'renewal_mode'='automatic' and (p_subscription->>'renewal_until')::timestamptz>p_stamp then 'renewal_due'
    else 'expired' end
$body$;

create function private.refresh_workspace_entitlements(p_workspace uuid) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare current jsonb; state text; revision integer; stamp timestamptz:=clock_timestamp(); event uuid:=gen_random_uuid();
  periods bigint; expires timestamptz; next_record jsonb; action text;
begin
  perform pg_advisory_xact_lock(hashtextextended(p_workspace::text,26));
  perform pg_advisory_xact_lock(hashtextextended(p_workspace::text,32));
  current:=private.entitlement_subscription(p_workspace);
  state:=private.entitlement_effective_state(current,stamp);
  if current is null or current->>'state'<>'active' or state='active' then return current; end if;
  if state='renewal_due' then
    periods:=floor(extract(epoch from stamp-(current->>'expires_at')::timestamptz)/
      ((current->>'period_days')::bigint*86400))::bigint+1;
    expires:=least((current->>'expires_at')::timestamptz+make_interval(days=>(periods*(current->>'period_days')::bigint)::integer),
      (current->>'renewal_until')::timestamptz);
    action:='renew_entitlements';
    next_record:=(current-'revision')||jsonb_build_object('state','active','expires_at',expires,
      'previous_expires_at',current->>'expires_at','renewed_periods',periods,'changed_at',stamp,'change_origin','configured_renewal');
  else
    action:='expire_entitlements';
    next_record:=(current-'revision')||jsonb_build_object('state','expired','changed_at',stamp,'change_origin','clock_expiry');
  end if;
  select coalesce(max(b.revision),0)+1 into revision from private.billing_events b where b.workspace_id=p_workspace;
  insert into private.billing_events(workspace_id,revision,id,actor,action,request_hash)
    values(p_workspace,revision,event,null,action,sha256(convert_to(next_record::text,'UTF8')));
  insert into private.billing_plans(workspace_id,revision,entitlement_kind,entitlement_plan_id,entitlement_definition_revision,entitlement_record)
    values(p_workspace,revision,'subscription',(current->>'plan_id')::uuid,(current->>'definition_revision')::integer,next_record);
  insert into public.audit_events(actor_user_id,workspace_id,event_type,metadata)
    values(null,p_workspace,'entitlement.'||action,jsonb_build_object('revision',revision,'event_id',event,
      'renewal_consent_revision',current->'renewal_consent_revision'));
  return next_record||jsonb_build_object('revision',revision);
end
$body$;

create function private.workspace_feature_allowed(p_workspace uuid,p_feature text) returns boolean
language sql stable security definer set search_path='' as $body$
  select case when policy is null then true
    else private.entitlement_effective_state(policy,clock_timestamp()) in ('active','renewal_due')
      and policy->'definition'->'features'->p_feature='true'::jsonb end
  from (select private.entitlement_subscription(p_workspace) policy) current_policy
$body$;

create function private.workspace_entitlement_members(p_workspace uuid,p_exclude_user uuid default null,p_exclude_invite uuid default null)
returns jsonb language sql stable security definer set search_path='' as $body$
  select jsonb_build_object(
    'members',(select count(*) from public.workspace_members m where m.workspace_id=p_workspace
      and m.status in ('active','pending','suspended') and m.user_id is distinct from p_exclude_user),
    'seats',(select count(*) from public.workspace_members m where m.workspace_id=p_workspace
      and m.status='active' and m.role<>'viewer' and m.user_id is distinct from p_exclude_user),
    'pending_members',(select count(*) from public.invitations i where i.workspace_id=p_workspace
      and i.status='pending' and i.expires_at>clock_timestamp() and i.id is distinct from p_exclude_invite
      and (p_exclude_user is null or i.invited_email is distinct from (select lower(email) from auth.users where id=p_exclude_user))),
    'pending_seats',(select count(*) from public.invitations i where i.workspace_id=p_workspace
      and i.status='pending' and i.expires_at>clock_timestamp() and i.role<>'viewer' and i.id is distinct from p_exclude_invite
      and (p_exclude_user is null or i.invited_email is distinct from (select lower(email) from auth.users where id=p_exclude_user))))
$body$;

revoke all on function private.entitlement_record_immutable(),private.entitlement_feature_keys(),private.entitlement_limit_keys(),
  private.entitlement_definition_valid(jsonb),private.entitlement_subscription(uuid),
  private.entitlement_effective_state(jsonb,timestamptz),private.refresh_workspace_entitlements(uuid),
  private.workspace_feature_allowed(uuid,text),private.workspace_entitlement_members(uuid,uuid,uuid)
  from public,anon,authenticated,service_role;

-- Controller process slots remain bounded by the existing worker policy.
-- The user-operation ceiling excludes the internal coordinator, otherwise a
-- one-slot workspace could never dispatch its first graph descendant.
create function private.entitlement_operation_slots(p_workspace uuid,p_running_only boolean default false)
returns bigint language sql stable security definer set search_path='' as $body$
  select count(*) from private.durable_jobs j where j.workspace_id=p_workspace
    and (j.state='running' or not p_running_only and j.state='queued')
    and not exists(select 1 from private.tool_workflow_runs w where w.id=j.id
      and jsonb_array_length(w.plan)=1 and w.plan->0->>'tool'='graph_advance')
$body$;
revoke all on function private.entitlement_operation_slots(uuid,boolean) from public,anon,authenticated,service_role;

create function private.workspace_entitlement_usage(p_workspace uuid) returns jsonb
language plpgsql stable security definer set search_path='' as $body$
declare today date:=(clock_timestamp() at time zone 'UTC')::date; key text; resources jsonb:='{}'::jsonb; quantity bigint;
begin
  foreach key in array array['local_input_tokens','local_output_tokens','gemini_tokens','media_jobs',
    'cpu_time_reserved_ms','gpu_time_reserved_ms'] loop
    select coalesce(sum(coalesce((entitlement_resources->>key)::bigint,0)),0) into quantity
      from private.workspace_execution_days where workspace_id=p_workspace
        and utc_day between date_trunc('month',today::timestamp)::date and today;
    resources:=resources||jsonb_build_object(key,quantity::text);
  end loop;
  return jsonb_build_object('utc_day',today,'utc_month',to_char(today,'YYYY-MM'),
    'daily_jobs',coalesce((select admissions from private.workspace_execution_days where workspace_id=p_workspace and utc_day=today),0),
    'monthly_jobs',coalesce((select sum(admissions) from private.workspace_execution_days where workspace_id=p_workspace
      and utc_day between date_trunc('month',today::timestamp)::date and today),0),
    'peak_member_daily_jobs',coalesce((select max(admissions) from private.member_admissions where workspace_id=p_workspace and utc_day=today),0),
    'queued_jobs',(select count(*) from private.durable_jobs where workspace_id=p_workspace and state='queued'),
    'running_jobs',(select count(*) from private.durable_jobs where workspace_id=p_workspace and state='running'),
    'occupied_operation_slots',private.entitlement_operation_slots(p_workspace,false),
    'resources',resources,'resource_basis','conservative_reserved_capacity','refunds_applied',false,
    'hardware_utilization_inferred',false,'provider_usage_inferred',false,
    'resource_history','retained reservations seeded; subsequent reservations permanently charged',
    'deleted_reservations_reconstructed',false,'compute_scope','registered local and neural attempts',
    'job_basis','user operations; new internal coordinators are not charged');
end
$body$;

create function public.workspace_entitlements(p_workspace uuid,p_change jsonb default null)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare actor uuid:=auth.uid(); owner boolean; editable boolean; revision integer; command uuid; action text;
  old_event private.billing_events%rowtype; request_digest bytea; current jsonb; definition jsonb; previous_definition jsonb;
  new_record jsonb; kind text; plan_id uuid; definition_revision integer; counts jsonb; effective text; usage jsonb;
  stamp timestamptz:=clock_timestamp(); period_days integer; renewal_until timestamptz; renewal_mode text; expires timestamptz;
  plans jsonb; current_features jsonb; history jsonb; public_history jsonb; key text;
begin
  select role='owner' into owner from public.workspace_members where workspace_id=p_workspace and user_id=actor
    and role in ('owner','admin') and status='active' for share;
  if actor is null or not found or not private.job_actor_allowed(p_workspace,actor) then
    raise exception 'Workspace administrator required' using errcode='42501'; end if;
  editable:=owner and coalesce(current_setting('app.thinkframe_entitlement_writes',true)='on',false);
  perform pg_advisory_xact_lock(hashtextextended(p_workspace::text,26));
  perform pg_advisory_xact_lock(hashtextextended(p_workspace::text,32));
  -- A previously authorized automatic renewal is materialized before the
  -- optimistic administrative revision is read. No new commercial terms arise.
  current:=private.refresh_workspace_entitlements(p_workspace);
  select coalesce(max(b.revision),0) into revision from private.billing_events b where b.workspace_id=p_workspace;
  counts:=private.workspace_entitlement_members(p_workspace);
  if p_change is not null then
    if not editable or jsonb_typeof(p_change) is distinct from 'object' or octet_length(p_change::text)>16384
      or p_change->'consent' is distinct from 'true'::jsonb
      or coalesce(p_change->>'id','') !~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
      or jsonb_typeof(p_change->'revision') is distinct from 'number'
      or coalesce(p_change->>'revision','') !~ '^[0-9]{1,10}$'
      or (p_change->>'revision')::numeric>2147483646 then
      raise exception 'Exact owner policy confirmation required' using errcode='42501'; end if;
    command:=(p_change->>'id')::uuid; action:=p_change->>'action';
    if action not in ('define_plan','withdraw_plan','subscribe','suspend','cancel','restore','renew','expire','configure_renewal')
      or action is null then raise exception 'Unknown entitlement action' using errcode='22023'; end if;
    request_digest:=sha256(convert_to(p_change::text,'UTF8'));
    select * into old_event from private.billing_events where id=command;
    if found then
      if (old_event.workspace_id,old_event.actor,old_event.request_hash) is distinct from (p_workspace,actor,request_digest)
        or not exists(select 1 from private.billing_plans p where p.workspace_id=p_workspace
          and p.revision=old_event.revision and p.entitlement_kind is not null) then
        raise exception 'Entitlement command identity conflict' using errcode='23505'; end if;
      return public.workspace_entitlements(p_workspace,null)||jsonb_build_object('command_id',command,'reused',true);
    end if;
    if (p_change->>'revision')::integer<>revision then raise exception 'Billing or entitlement history changed' using errcode='40001'; end if;
    if action='define_plan' then
      if p_change-array['id','revision','consent','action','definition']<>'{}'::jsonb
        or not private.entitlement_definition_valid(p_change->'definition') then
        raise exception 'Invalid plan definition' using errcode='22023'; end if;
      definition:=p_change->'definition'; plan_id:=(definition->>'plan_id')::uuid; kind:='definition';
      if not exists(select 1 from private.billing_plans p where p.workspace_id=p_workspace
          and p.entitlement_kind='definition' and p.entitlement_plan_id=plan_id)
        and (select count(distinct p.entitlement_plan_id) from private.billing_plans p
          where p.workspace_id=p_workspace and p.entitlement_kind='definition')>=64 then
        raise exception 'Workspace definition capacity reached' using errcode='22023'; end if;
      select p.entitlement_record into previous_definition from private.billing_plans p where p.workspace_id=p_workspace
        and p.entitlement_kind='definition' and p.entitlement_plan_id=plan_id order by p.revision desc limit 1;
      new_record:=jsonb_build_object('schema','thinkframe.workspace-plan.v1','plan_id',plan_id,'state','active',
        'definition',definition,'definition_digest',private.graph_model_payload_digest(definition),
        'previous_definition_digest',previous_definition->>'definition_digest','created_by',actor,'created_at',stamp);
      action:='define_entitlements';
    elsif action='withdraw_plan' then
      if p_change-array['id','revision','consent','action','plan_id','plan_revision']<>'{}'::jsonb then
        raise exception 'Invalid withdrawal' using errcode='22023'; end if;
      plan_id:=(p_change->>'plan_id')::uuid;
      select p.entitlement_record||jsonb_build_object('revision',p.revision) into previous_definition
        from private.billing_plans p where p.workspace_id=p_workspace and p.entitlement_kind='definition'
          and p.entitlement_plan_id=plan_id order by p.revision desc limit 1;
      if previous_definition is null or previous_definition->>'state'<>'active'
        or (p_change->>'plan_revision')::integer is distinct from (previous_definition->>'revision')::integer then
        raise exception 'Plan definition changed' using errcode='40001'; end if;
      new_record:=(previous_definition-'revision')||jsonb_build_object('state','withdrawn','withdrawn_at',stamp,'withdrawn_by',actor);
      kind:='definition'; action:='withdraw_entitlements';
    else
      kind:='subscription';
      if action='subscribe' then
        if p_change-array['id','revision','consent','action','plan_id','plan_revision','period_days','renewal_mode','renewal_until']<>'{}'::jsonb then
          raise exception 'Invalid subscription' using errcode='22023'; end if;
        plan_id:=(p_change->>'plan_id')::uuid; definition_revision:=(p_change->>'plan_revision')::integer;
        select p.entitlement_record into previous_definition from private.billing_plans p where p.workspace_id=p_workspace
          and p.entitlement_kind='definition' and p.entitlement_plan_id=plan_id order by p.revision desc limit 1;
        select p.entitlement_record->'definition' into definition from private.billing_plans p where p.workspace_id=p_workspace
          and p.revision=definition_revision and p.entitlement_kind='definition' and p.entitlement_plan_id=plan_id
          and p.entitlement_record->>'state'='active';
        if definition is null or previous_definition->>'state'<>'active' then
          raise exception 'Active reviewed definition required' using errcode='40001'; end if;
        new_record:=jsonb_build_object('schema','thinkframe.workspace-subscription.v1','plan_id',plan_id,
          'definition_revision',definition_revision,'definition',definition,
          'definition_digest',private.graph_model_payload_digest(definition),'state','active',
          'started_at',stamp,'changed_at',stamp,'changed_by',actor,'change_origin','owner_command');
      else
        if current is null then raise exception 'No configured subscription' using errcode='40001'; end if;
        plan_id:=(current->>'plan_id')::uuid; definition_revision:=(current->>'definition_revision')::integer;
        definition:=current->'definition'; new_record:=current-'revision';
        if action in ('suspend','cancel','expire') then
          if p_change-array['id','revision','consent','action']<>'{}'::jsonb then
            raise exception 'Invalid lifecycle command' using errcode='22023'; end if;
          if action='suspend' and current->>'state'<>'active'
            or action='cancel' and current->>'state'='cancelled'
            or action='expire' and current->>'state'='expired' then
            raise exception 'Subscription lifecycle changed' using errcode='40001'; end if;
          new_record:=new_record||jsonb_build_object('state',case action when 'suspend' then 'suspended'
            when 'cancel' then 'cancelled' else 'expired' end,'renewal_mode','manual','renewal_until',null,
            'changed_by',actor,'changed_at',stamp,'change_origin','owner_command');
          if action='expire' then new_record:=new_record||jsonb_build_object('expires_at',least(stamp,(current->>'expires_at')::timestamptz)); end if;
        elsif action in ('restore','renew','configure_renewal') then
          if p_change-array['id','revision','consent','action','period_days','renewal_mode','renewal_until']<>'{}'::jsonb
            or action='restore' and current->>'state' not in ('suspended','cancelled','expired')
            or action in ('renew','configure_renewal') and current->>'state'<>'active' then
            raise exception 'Invalid lifecycle transition' using errcode='40001'; end if;
          select p.entitlement_record into previous_definition from private.billing_plans p where p.workspace_id=p_workspace
            and p.entitlement_kind='definition' and p.entitlement_plan_id=plan_id order by p.revision desc limit 1;
          if previous_definition->>'state' is distinct from 'active' then
            raise exception 'Withdrawn plan requires a separately selected active definition' using errcode='40001'; end if;
        end if;
      end if;
      if action in ('subscribe','restore','renew','configure_renewal') then
        if jsonb_typeof(p_change->'period_days') is distinct from 'number'
          or coalesce(p_change->>'period_days','') !~ '^[0-9]{1,3}$'
          or coalesce(p_change->>'renewal_mode','') not in ('manual','automatic')
          or not (p_change ? 'renewal_until') then
          raise exception 'Explicit bounded renewal configuration required' using errcode='22023'; end if;
        period_days:=(p_change->>'period_days')::integer; renewal_mode:=p_change->>'renewal_mode';
        if period_days not between 1 and (definition->>'max_period_days')::integer then
          raise exception 'Subscription interval exceeds definition' using errcode='22023'; end if;
        expires:=case when action='configure_renewal' then (current->>'expires_at')::timestamptz
          when action='renew' then greatest(stamp,(current->>'expires_at')::timestamptz)+make_interval(days=>period_days)
          else stamp+make_interval(days=>period_days) end;
        renewal_until:=nullif(p_change->>'renewal_until','')::timestamptz;
        if expires>stamp+interval '366 days' or renewal_mode='manual' and renewal_until is not null
          or renewal_mode='automatic' and (renewal_until is null or renewal_until<=expires
            or renewal_until>stamp+interval '366 days' or not isfinite(renewal_until)) then
          raise exception 'Renewal authorization must have an exact bounded expiry' using errcode='22023'; end if;
        if (counts->>'members')::integer+(counts->>'pending_members')::integer>(definition->>'member_limit')::integer
          or (counts->>'seats')::integer+(counts->>'pending_seats')::integer>(definition->>'seat_limit')::integer then
          raise exception 'Resolve memberships and pending invitations before reducing limits' using errcode='40001'; end if;
        new_record:=new_record||jsonb_build_object('state','active','period_days',period_days,'expires_at',expires,
          'renewal_mode',renewal_mode,'renewal_until',renewal_until,'renewal_consent_revision',revision+1,
          'changed_by',actor,'changed_at',stamp,'change_origin','owner_command');
      end if;
      action:=case action when 'subscribe' then 'subscribe_entitlements' when 'suspend' then 'suspend_entitlements'
        when 'cancel' then 'cancel_entitlements' when 'restore' then 'restore_entitlements'
        when 'renew' then 'renew_entitlements' when 'expire' then 'expire_entitlements'
        else 'configure_entitlement_renewal' end;
    end if;
    revision:=revision+1;
    insert into private.billing_events(workspace_id,revision,id,actor,action,request_hash)
      values(p_workspace,revision,command,actor,action,request_digest);
    insert into private.billing_plans(workspace_id,revision,entitlement_kind,entitlement_plan_id,entitlement_definition_revision,entitlement_record)
      values(p_workspace,revision,kind,plan_id,definition_revision,new_record);
    insert into public.audit_events(actor_user_id,workspace_id,event_type,metadata)
      values(actor,p_workspace,'entitlement.'||action,jsonb_build_object('revision',revision,'command_id',command,'plan_id',plan_id));
    return public.workspace_entitlements(p_workspace,null)||jsonb_build_object('command_id',command,'reused',false);
  end if;
  select coalesce(jsonb_agg(to_jsonb(p) order by p.revision desc),'[]'::jsonb) into plans from (
    select distinct on (entitlement_plan_id) revision,entitlement_plan_id as plan_id,entitlement_record as record
      from private.billing_plans where workspace_id=p_workspace and entitlement_kind='definition'
      order by entitlement_plan_id,revision desc
  ) p;
  select coalesce(jsonb_agg(to_jsonb(p) order by p.revision desc),'[]'::jsonb) into history from (
    select p.revision,p.entitlement_kind as kind,p.entitlement_record as record,b.id as command_id,b.actor,b.action,b.created_at
      from private.billing_plans p join private.billing_events b using(workspace_id,revision)
      where p.workspace_id=p_workspace and p.entitlement_kind is not null order by p.revision desc limit 100
  ) p;
  effective:=private.entitlement_effective_state(current,stamp); usage:=private.workspace_entitlement_usage(p_workspace);
  current_features:=case when current is null then null else current->'definition'->'features' end;
  return jsonb_build_object('workspace_id',p_workspace,'actor_id',actor,'revision',revision,'can_edit',editable,
    'payments_enabled',false,'kind','internal_execution_policy','state',effective,'subscription',current,
    'features',current_features,'members',counts,'usage',usage,'plans',plans,'history',history,
    'supported_features',private.entitlement_feature_keys(),'supported_limits',private.entitlement_limit_keys(),
    'execution_granted',false,'scope','additional_workspace_restrictions',
    'definition_limit',64,'history_limit',100,'history_complete',
      (select count(*)<=100 from private.billing_plans p where p.workspace_id=p_workspace and p.entitlement_kind is not null));
end
$body$;
revoke all on function private.workspace_entitlement_usage(uuid),public.workspace_entitlements(uuid,jsonb)
  from public,anon,authenticated,service_role;
grant execute on function public.workspace_entitlements(uuid,jsonb) to authenticated;

create function private.entitlement_job_allowed(p_workspace uuid,p_kind text,p_id uuid,p_claim boolean default false)
returns boolean language plpgsql stable security definer set search_path='' as $body$
declare policy jsonb:=private.entitlement_subscription(p_workspace); features jsonb; feature text; plan jsonb;
  run private.local_ai_runs%rowtype; route jsonb;
begin
  if p_kind='workflow_run' and (private.graph_controller_admission(p_id) or exists(
    select 1 from private.tool_workflow_runs w where w.id=p_id and w.workspace_id=p_workspace
      and jsonb_array_length(w.plan)=1 and w.plan->0->>'tool'='graph_advance')) then return true; end if;
  if policy is null then return true; end if;
  if private.entitlement_effective_state(policy,clock_timestamp()) not in ('active','renewal_due') then return false; end if;
  features:=policy->'definition'->'features';
  feature:=case p_kind when 'chat_response' then 'chat' when 'comparison' then 'comparisons'
    when 'agent_run' then 'agents' when 'team_run' then 'agents' when 'knowledge_ingest' then 'knowledge'
    when 'local_chat' then 'local_inference' when 'gemini_chat' then 'gemini_inference'
    when 'local_speech' then 'speech' when 'neural_media' then 'media' else null end;
  if p_kind='workflow_run' then
    select w.plan into plan from private.tool_workflow_runs w where w.id=p_id;
    if plan is null then
      if features->'workflows'<>'true'::jsonb and features->'agents'<>'true'::jsonb then return false; end if;
    elsif jsonb_array_length(plan)=1 and plan->0->>'tool'='graph_advance' then
      return features->'agents'='true'::jsonb;
    else
      if features->'workflows'<>'true'::jsonb then return false; end if;
      if exists(select 1 from jsonb_array_elements(plan) n where n->>'tool'='knowledge_search') and features->'knowledge'<>'true'::jsonb then return false; end if;
      if exists(select 1 from jsonb_array_elements(plan) n where n->>'tool'='render_media') and features->'media'<>'true'::jsonb then return false; end if;
      if exists(select 1 from jsonb_array_elements(plan) n where n->>'tool' not in ('knowledge_search','render_media','graph_advance'))
        and features->'tools'<>'true'::jsonb then return false; end if;
    end if;
  elsif feature is null or features->feature is distinct from 'true'::jsonb then return false;
  end if;
  if p_kind='local_chat' then
    select * into run from private.local_ai_runs where id=p_id;
    if run.id is not null then
      if run.mode='team' and (run.agent_policy is null
          or coalesce((run.agent_policy->>'support_tokens')::integer,0)>0
          or jsonb_array_length(coalesce(run.agent_policy->'roles','[]'::jsonb))>0)
        and features->'agents'<>'true'::jsonb then return false; end if;
      if run.tool_grant is not null or exists(select 1 from jsonb_array_elements(coalesce(run.explicit_plan->'tasks','[]'::jsonb)) n
        where n->>'role'='tool') then
        if features->'tools'<>'true'::jsonb then return false; end if;
      end if;
      if jsonb_typeof(run.knowledge_refs)='array' and jsonb_array_length(run.knowledge_refs)>0
        and features->'knowledge'<>'true'::jsonb then return false; end if;
      route:=run.model_route;
    end if;
  elsif p_kind='neural_media' then
    select n.route into route from private.neural_media n where n.id=p_id;
  end if;
  if exists(select 1 from private.route_legs l join private.route_roots r using(root_id)
    where l.id=p_id and r.graph_requested) and features->'agents'<>'true'::jsonb then return false; end if;
  if route is not null and (route->>'device'='cpu' or route->>'device_identity'='cpu')
    and features->'cpu_compute'<>'true'::jsonb then return false; end if;
  if route is not null and (route->>'device'='cuda' or route->>'device' like 'GPU-%'
      or route->>'device_identity' like 'GPU-%') and features->'gpu_compute'<>'true'::jsonb then return false; end if;
  if p_claim and private.entitlement_operation_slots(p_workspace,true)
    -case when exists(select 1 from private.durable_jobs where id=p_id and state='running') then 1 else 0 end
    >=(policy->'definition'->'limits'->>'concurrent_jobs')::integer then return false; end if;
  return true;
end
$body$;

-- Capacity eligibility is part of queue selection, so an exhausted device
-- allowance does not repeatedly roll back the oldest claim and starve others.
create function private.entitlement_compute_allowed(p_workspace uuid,p_device text,p_deadline timestamptz)
returns boolean language plpgsql stable security definer set search_path='' as $body$
declare policy jsonb:=private.entitlement_subscription(p_workspace); feature text; resource text;
  used bigint; ceiling bigint; needed bigint; today date:=(clock_timestamp() at time zone 'UTC')::date;
begin
  if policy is null then return true; end if;
  feature:=case when p_device='cpu' then 'cpu_compute'
    when p_device='cuda' or p_device like 'GPU-%' then 'gpu_compute' else null end;
  if feature is null or not private.workspace_feature_allowed(p_workspace,feature)
    or p_deadline is null or not isfinite(p_deadline) or p_deadline<=clock_timestamp() then return false; end if;
  resource:=case when feature='cpu_compute' then 'cpu_time_reserved_ms' else 'gpu_time_reserved_ms' end;
  select coalesce(sum(coalesce((entitlement_resources->>resource)::bigint,0)),0) into used
    from private.workspace_execution_days where workspace_id=p_workspace
      and utc_day between date_trunc('month',today::timestamp)::date and today;
  ceiling:=(policy->'definition'->'limits'->>(resource||'_monthly'))::bigint;
  needed:=greatest(0,ceil(extract(epoch from p_deadline-clock_timestamp())*1000))::bigint;
  return needed<=ceiling-used;
end
$body$;
revoke all on function private.entitlement_compute_allowed(uuid,text,timestamptz) from public,anon,authenticated,service_role;

create function private.entitlement_admission_guard() returns trigger
language plpgsql security definer set search_path='' as $body$
declare policy jsonb; limits jsonb; today date:=(clock_timestamp() at time zone 'UTC')::date;
begin
  if new.kind='workflow_run' and private.graph_controller_admission(new.id) then return new; end if;
  policy:=private.refresh_workspace_entitlements(new.workspace_id);
  if not private.entitlement_job_allowed(new.workspace_id,new.kind,new.id,false) then
    raise exception 'Workspace feature entitlement unavailable' using errcode='42501'; end if;
  if policy is not null then
    limits:=policy->'definition'->'limits';
    if coalesce((select admissions from private.workspace_execution_days where workspace_id=new.workspace_id and utc_day=today),0)
        >(limits->>'daily_jobs')::bigint
      or coalesce((select sum(admissions) from private.workspace_execution_days where workspace_id=new.workspace_id
        and utc_day between date_trunc('month',today::timestamp)::date and today),0)>(limits->>'monthly_jobs')::bigint
      or coalesce((select admissions from private.member_admissions where workspace_id=new.workspace_id and actor_id=new.actor_id and utc_day=today),0)
        >(limits->>'member_daily_jobs')::bigint
      or new.kind<>'workflow_run' and private.entitlement_operation_slots(new.workspace_id,false)
        >(limits->>'concurrent_jobs')::bigint then
      raise exception 'Workspace execution entitlement capacity reached' using errcode='22023'; end if;
  end if;
  return new;
end
$body$;
-- Runs after the existing workspace_job_admission counter, in the same
-- transaction. Rejected admission rolls back both old and new accounting.
create trigger zz_entitlement_job_admission after insert on private.durable_jobs
  for each row execute function private.entitlement_admission_guard();

create function private.entitlement_claim_guard() returns trigger
language plpgsql security definer set search_path='' as $body$
begin
  if new.state='running' and (old.state<>'running' or old.fence<>new.fence) then
    perform private.refresh_workspace_entitlements(new.workspace_id);
    if new.kind='local_chat' and private.entitlement_subscription(new.workspace_id) is not null
      and not exists(select 1 from private.local_ai_runs r where r.id=new.id and r.model_route->>'mode'='registered') then
      raise exception 'Workspace compute policy requires registered local device admission' using errcode='42501'; end if;
    if not private.entitlement_job_allowed(new.workspace_id,new.kind,new.id,true) then
      raise exception 'Workspace dispatch entitlement unavailable' using errcode='42501'; end if;
  end if;
  return new;
end
$body$;
create trigger entitlement_claim before update of state,fence on private.durable_jobs
  for each row execute function private.entitlement_claim_guard();

create function private.entitlement_domain_guard() returns trigger
language plpgsql security definer set search_path='' as $body$
declare job private.durable_jobs%rowtype; identity uuid; policy jsonb;
begin
  if tg_table_name='route_roots' then identity:=new.root_id; else identity:=new.id; end if;
  select * into job from private.durable_jobs where id=identity;
  if job.id is null then raise exception 'Bound workspace operation required' using errcode='42501'; end if;
  if tg_op='UPDATE' then
    -- Retirement, redaction and revocation remain available after suspension.
    if job.state not in ('queued','running') then return new; end if;
    if tg_table_name='local_ai_runs' then
      if new.mode=old.mode and new.model_route is not distinct from old.model_route
        and new.agent_policy is not distinct from old.agent_policy
        and new.explicit_plan is not distinct from old.explicit_plan
        and (new.tool_grant is null or new.tool_grant is not distinct from old.tool_grant)
        and coalesce(new.knowledge_refs,'[]'::jsonb)<@coalesce(old.knowledge_refs,'[]'::jsonb) then
        return new;
      end if;
    end if;
  end if;
  policy:=private.refresh_workspace_entitlements(job.workspace_id);
  if job.kind='workflow_run' and policy is not null
    and not exists(select 1 from private.tool_workflow_runs w where w.id=job.id
      and jsonb_array_length(w.plan)=1 and w.plan->0->>'tool'='graph_advance')
    and private.entitlement_operation_slots(job.workspace_id,false)>(policy->'definition'->'limits'->>'concurrent_jobs')::integer then
    raise exception 'Workspace operation capacity reached' using errcode='22023'; end if;
  if tg_table_name='route_roots' then
    if new.graph_requested and not private.workspace_feature_allowed(job.workspace_id,'agents') then
      raise exception 'Autonomous objective entitlement unavailable' using errcode='42501'; end if;
  end if;
  if not private.entitlement_job_allowed(job.workspace_id,job.kind,job.id,false) then
    raise exception 'Workspace capability entitlement unavailable' using errcode='42501'; end if;
  return new;
end
$body$;
create trigger entitlement_workflow_definition after insert on private.tool_workflow_runs
  for each row execute function private.entitlement_domain_guard();
create trigger entitlement_local_definition after insert or update of mode,model_route,agent_policy,knowledge_refs,tool_grant,explicit_plan on private.local_ai_runs
  for each row execute function private.entitlement_domain_guard();
create trigger entitlement_media_definition after insert on private.neural_media
  for each row execute function private.entitlement_domain_guard();
create trigger entitlement_graph_definition after insert or update of graph_requested on private.route_roots
  for each row execute function private.entitlement_domain_guard();

create function private.entitlement_charge(p_workspace uuid,p_resource text,p_amount bigint) returns void
language plpgsql security definer set search_path='' as $body$
declare policy jsonb; today date:=(clock_timestamp() at time zone 'UTC')::date; used bigint; ceiling bigint;
begin
  if p_amount is null or p_amount<0 or p_amount>9007199254740991 or p_resource not in (
    'local_input_tokens','local_output_tokens','gemini_tokens','media_jobs','cpu_time_reserved_ms','gpu_time_reserved_ms') then
    raise exception 'Invalid entitlement resource unit' using errcode='22023'; end if;
  policy:=private.refresh_workspace_entitlements(p_workspace);
  if policy is not null and private.entitlement_effective_state(policy,clock_timestamp())<>'active' then
    raise exception 'Workspace execution subscription inactive' using errcode='42501'; end if;
  select coalesce(sum(coalesce((entitlement_resources->>p_resource)::bigint,0)),0) into used
    from private.workspace_execution_days where workspace_id=p_workspace
      and utc_day between date_trunc('month',today::timestamp)::date and today;
  ceiling:=(policy->'definition'->'limits'->>(p_resource||'_monthly'))::bigint;
  if ceiling is not null and p_amount>ceiling-used then
    raise exception 'Workspace reserved resource ceiling reached' using errcode='22023'; end if;
  insert into private.workspace_execution_days as d(workspace_id,utc_day,admissions,entitlement_resources)
    values(p_workspace,today,0,jsonb_build_object(p_resource,p_amount))
    on conflict(workspace_id,utc_day) do update set entitlement_resources=jsonb_set(d.entitlement_resources,
      array[p_resource],to_jsonb(coalesce((d.entitlement_resources->>p_resource)::bigint,0)+p_amount),true);
end
$body$;

create function private.entitlement_prompt_reservation() returns trigger
language plpgsql security definer set search_path='' as $body$
declare job private.durable_jobs%rowtype;
begin
  select * into strict job from private.durable_jobs where id=new.run_id;
  if not private.entitlement_job_allowed(job.workspace_id,job.kind,job.id,false) then
    raise exception 'Local inference entitlement unavailable' using errcode='42501'; end if;
  perform private.entitlement_charge(job.workspace_id,'local_input_tokens',new.input_tokens);
  perform private.entitlement_charge(job.workspace_id,'local_output_tokens',new.output_tokens);
  return new;
end
$body$;
create trigger entitlement_local_token_charge after insert on private.local_prompt_reservations
  for each row execute function private.entitlement_prompt_reservation();

create function private.entitlement_gemini_reservation() returns trigger
language plpgsql security definer set search_path='' as $body$
declare workspace uuid;
begin
  if new.scope_kind<>'workspace' then return new; end if;
  select q.workspace_id into strict workspace from public.ai_free_quota_reservations q where q.request_id=new.request_id;
  if new.scope_key is distinct from workspace::text or not private.workspace_feature_allowed(workspace,'gemini_inference') then
    raise exception 'Gemini workspace entitlement unavailable' using errcode='42501'; end if;
  perform private.entitlement_charge(workspace,'gemini_tokens',new.token_ceiling);
  return new;
end
$body$;
create trigger entitlement_gemini_token_charge after insert on private.ai_scoped_quota_charges
  for each row execute function private.entitlement_gemini_reservation();

create function private.entitlement_media_reservation() returns trigger
language plpgsql security definer set search_path='' as $body$
declare workspace uuid;
begin
  select j.workspace_id into strict workspace from private.durable_jobs j where j.id=new.id;
  perform private.entitlement_charge(workspace,'media_jobs',1);
  return new;
end
$body$;
create trigger entitlement_media_request_charge after insert on private.neural_media
  for each row execute function private.entitlement_media_reservation();

create function private.entitlement_compute_reservation() returns trigger
language plpgsql security definer set search_path='' as $body$
declare job private.durable_jobs%rowtype; feature text;
begin
  if tg_op='UPDATE' then
    if old.entitlement_time_ceiling_ms is distinct from new.entitlement_time_ceiling_ms then
      raise exception 'Compute entitlement reservation is immutable' using errcode='23505'; end if;
    return new;
  end if;
  select * into strict job from private.durable_jobs where id=new.job_id and fence=new.fence;
  feature:=case when new.device_class='cuda' then 'gpu_compute' else 'cpu_compute' end;
  if not private.workspace_feature_allowed(job.workspace_id,feature) then
    raise exception 'Workspace device entitlement unavailable' using errcode='42501'; end if;
  -- Reserve the bounded remaining attempt deadline once, not each heartbeat.
  -- This is capacity time, never a claim of actual hardware utilization.
  new.entitlement_time_ceiling_ms:=greatest(0,ceil(extract(epoch from job.deadline-new.started)*1000))::bigint;
  perform private.entitlement_charge(job.workspace_id,case when new.device_class='cuda'
    then 'gpu_time_reserved_ms' else 'cpu_time_reserved_ms' end,new.entitlement_time_ceiling_ms);
  return new;
end
$body$;
create trigger entitlement_compute_time_charge before insert or update on private.compute_intervals
  for each row execute function private.entitlement_compute_reservation();

-- Already-dispatched work may settle after suspension. Only the transition
-- into a new effect is restricted; receipts and uncertain holds are untouched.
create function private.entitlement_dispatch_guard() returns trigger
language plpgsql security definer set search_path='' as $body$
declare workspace uuid; job private.durable_jobs%rowtype;
begin
  if tg_table_name='local_prompt_reservations' then
    if new.dispatch_state<>'dispatched' or old.dispatch_state='dispatched' then return new; end if;
    select * into strict job from private.durable_jobs where id=new.run_id;
    workspace:=job.workspace_id;
  else
    if new.execution_state<>'claimed' or old.execution_state='claimed' then return new; end if;
    workspace:=new.workspace_id;
  end if;
  perform private.refresh_workspace_entitlements(workspace);
  if tg_table_name='local_prompt_reservations' then
    if not private.entitlement_job_allowed(workspace,job.kind,job.id,false) then
      raise exception 'Local dispatch entitlement unavailable' using errcode='42501'; end if;
  elsif not private.workspace_feature_allowed(workspace,'gemini_inference') then
    raise exception 'Gemini dispatch entitlement unavailable' using errcode='42501';
  end if;
  return new;
end
$body$;
create trigger entitlement_local_prompt_dispatch before update of dispatch_state on private.local_prompt_reservations
  for each row execute function private.entitlement_dispatch_guard();
create trigger entitlement_gemini_dispatch before update of execution_state on public.ai_free_quota_reservations
  for each row execute function private.entitlement_dispatch_guard();

revoke all on function private.entitlement_job_allowed(uuid,text,uuid,boolean),private.entitlement_admission_guard(),
  private.entitlement_claim_guard(),private.entitlement_domain_guard(),private.entitlement_charge(uuid,text,bigint),
  private.entitlement_prompt_reservation(),private.entitlement_gemini_reservation(),private.entitlement_media_reservation(),
  private.entitlement_compute_reservation(),private.entitlement_dispatch_guard() from public,anon,authenticated,service_role;

-- Seat/member admission shares the existing workspace policy lock. Reducing
-- access never requires an active subscription; accepting an invite does.
create function private.entitlement_membership_guard() returns trigger
language plpgsql security definer set search_path='' as $body$
declare policy jsonb; counts jsonb; members integer; seats integer; before_members integer:=0;
  before_seats integer:=0; increases boolean;
begin
  if tg_table_name='workspace_members' then
    members:=case when new.status in ('active','pending','suspended') then 1 else 0 end;
    seats:=case when new.status='active' and new.role<>'viewer' then 1 else 0 end;
    if tg_op='UPDATE' then
      before_members:=case when old.status in ('active','pending','suspended') then 1 else 0 end;
      before_seats:=case when old.status='active' and old.role<>'viewer' then 1 else 0 end;
      increases:=members>before_members or seats>before_seats or new.status='active' and old.status<>'active';
    else increases:=members>0; end if;
    if not increases then return new; end if;
    policy:=private.refresh_workspace_entitlements(new.workspace_id);
    if policy is null then return new; end if;
    if private.entitlement_effective_state(policy,clock_timestamp())<>'active' then
      raise exception 'Workspace subscription must be restored before adding access' using errcode='42501'; end if;
    -- The accepted invitation for this exact user is replaced by membership,
    -- rather than being charged twice in the accepting transaction.
    counts:=private.workspace_entitlement_members(new.workspace_id,new.user_id,null);
  else
    if new.status<>'pending' or new.expires_at<=clock_timestamp() then return new; end if;
    if tg_op='UPDATE' then
      if old.status='pending' and old.expires_at>=new.expires_at
        and old.invited_email=new.invited_email and (old.role=new.role or new.role='viewer') then return new; end if;
    end if;
    policy:=private.refresh_workspace_entitlements(new.workspace_id);
    if policy is null then return new; end if;
    if private.entitlement_effective_state(policy,clock_timestamp())<>'active' then
      raise exception 'Workspace subscription must be restored before inviting members' using errcode='42501'; end if;
    counts:=private.workspace_entitlement_members(new.workspace_id,null,new.id);
    members:=1; seats:=case when new.role='viewer' then 0 else 1 end;
  end if;
  if (counts->>'members')::integer+(counts->>'pending_members')::integer+members
      >(policy->'definition'->>'member_limit')::integer
    or (counts->>'seats')::integer+(counts->>'pending_seats')::integer+seats
      >(policy->'definition'->>'seat_limit')::integer then
    raise exception 'Workspace member or seat entitlement reached' using errcode='22023'; end if;
  return new;
end
$body$;
create trigger entitlement_member_admission before insert or update of status,role on public.workspace_members
  for each row execute function private.entitlement_membership_guard();
create trigger entitlement_invitation_admission before insert or update of status,role,expires_at,invited_email on public.invitations
  for each row execute function private.entitlement_membership_guard();
revoke all on function private.entitlement_membership_guard() from public,anon,authenticated,service_role;

-- This boundary is used only before a fresh dispatch or private-context
-- transfer. It neither rewrites membership policy nor gates receipt recovery.
create function private.entitlement_dispatch_allowed(p_id uuid,p_worker uuid,p_fence bigint)
returns boolean language plpgsql security definer set search_path='' as $body$
declare job private.durable_jobs%rowtype;
begin
  select * into job from private.durable_jobs where id=p_id;
  if job.id is null or job.state<>'running' or job.worker_id is distinct from p_worker
    or job.fence is distinct from p_fence or job.lease_until<=clock_timestamp()
    or job.deadline<=clock_timestamp() or job.cancel_requested_at is not null then return false; end if;
  perform private.refresh_workspace_entitlements(job.workspace_id);
  if job.kind='local_chat' and private.entitlement_subscription(job.workspace_id) is not null
    and not exists(select 1 from private.local_ai_runs r where r.id=job.id and r.model_route->>'mode'='registered') then return false; end if;
  return private.entitlement_job_allowed(job.workspace_id,job.kind,job.id,false);
end
$body$;
revoke all on function private.entitlement_dispatch_allowed(uuid,uuid,bigint) from public,anon,authenticated,service_role;

alter function private.mark_durable_job_effect_impl(uuid,uuid,bigint) rename to mark_effect_before_entitlements;
revoke all on function private.mark_effect_before_entitlements(uuid,uuid,bigint) from public,anon,authenticated,service_role;
create function private.mark_durable_job_effect_impl(p_id uuid,p_worker uuid,p_fence bigint)
returns text language plpgsql security definer set search_path='' as $body$
begin
  if not private.entitlement_dispatch_allowed(p_id,p_worker,p_fence) then return 'CONTEXT_REVOKED'; end if;
  return private.mark_effect_before_entitlements(p_id,p_worker,p_fence);
end
$body$;
revoke all on function private.mark_durable_job_effect_impl(uuid,uuid,bigint) from public,anon,authenticated,service_role;
grant execute on function private.mark_durable_job_effect_impl(uuid,uuid,bigint) to service_role;
create or replace function public.mark_durable_job_effect(p_id uuid,p_worker uuid,p_fence bigint)
returns text language sql security invoker set search_path='' as $body$
  select private.mark_durable_job_effect_impl(p_id,p_worker,p_fence)
$body$;

-- Gemini calls this immediately before countTokens as well as inference.
-- Counting remains a separate consent boundary and never marks an effect.
alter function public.route_still_current(uuid,uuid,bigint,text) rename to route_current_before_entitlements;
alter function public.route_current_before_entitlements(uuid,uuid,bigint,text) set schema private;
revoke all on function private.route_current_before_entitlements(uuid,uuid,bigint,text) from public,anon,authenticated,service_role;
create function public.route_still_current(p_id uuid,p_worker uuid,p_fence bigint,p_evidence text)
returns boolean language plpgsql security definer set search_path='' as $body$
begin
  if not private.entitlement_dispatch_allowed(p_id,p_worker,p_fence) then return false; end if;
  return private.route_current_before_entitlements(p_id,p_worker,p_fence,p_evidence);
end
$body$;
revoke all on function public.route_still_current(uuid,uuid,bigint,text) from public,anon,authenticated,service_role;
grant execute on function public.route_still_current(uuid,uuid,bigint,text) to service_role;

-- Workflow workers re-read before each operation. Keep the private checkpoint
-- reader unchanged so an already executed operation can still settle.
alter function public.read_tool_workflow_context(uuid,uuid,bigint) rename to workflow_context_before_entitlements;
alter function public.workflow_context_before_entitlements(uuid,uuid,bigint) set schema private;
revoke all on function private.workflow_context_before_entitlements(uuid,uuid,bigint) from public,anon,authenticated,service_role;
create function public.read_tool_workflow_context(p_id uuid,p_worker uuid,p_fence bigint)
returns jsonb language plpgsql security definer set search_path='' as $body$
begin
  if not private.entitlement_dispatch_allowed(p_id,p_worker,p_fence) then
    raise exception 'Workspace workflow dispatch entitlement unavailable' using errcode='42501'; end if;
  return private.workflow_context_before_entitlements(p_id,p_worker,p_fence);
end
$body$;
revoke all on function public.read_tool_workflow_context(uuid,uuid,bigint) from public,anon,authenticated,service_role;
grant execute on function public.read_tool_workflow_context(uuid,uuid,bigint) to service_role;

-- Neural work reserves its entire bounded attempt at fenced compute claim.
-- Its existing context reader is also publication authority, so it remains
-- unchanged: a dispatched, still-authorized artifact can settle after a
-- subscription suspension. New neural claims are independently denied below.


-- Skip ineligible workspace jobs inside the existing fair queue selection.
-- Retain both registered device admission wrappers and all fencing rules.
create or replace function private.claim_durable_job_scoped_impl(
  p_worker uuid,p_lease_seconds integer,p_kinds text[],p_route jsonb,p_workspaces uuid[]
) returns jsonb language plpgsql security definer set search_path='' as $$
declare j private.durable_jobs%rowtype; engine text; identity text; maximum integer;
begin
  if p_worker is null or p_lease_seconds is null or p_lease_seconds not between 1 and 60
    or p_kinds is null or cardinality(p_kinds) not between 1 and 8
    or array_position(p_kinds,null) is not null
    or not p_kinds <@ array['chat_response','comparison','agent_run','knowledge_ingest','team_run','workflow_run','local_chat','gemini_chat','local_speech']::text[] then
    raise exception 'Invalid claim' using errcode='22023';
  end if;
  if p_route is not null then
    if p_kinds is distinct from array['local_chat']::text[]
      or p_workspaces is null or cardinality(p_workspaces) not between 1 and 100
      or array_position(p_workspaces,null) is not null
      or jsonb_typeof(p_route) is distinct from 'object'
      or octet_length(p_route::text)>1024
      or p_route->>'mode' is distinct from 'registered'
      or (p_route-array['mode','alias','engine','artifact_digest','inventory_digest','revision','device','device_identity','max_output'])<>'{}'::jsonb
      or not (p_route ?& array['mode','alias','engine','artifact_digest','inventory_digest','revision','device','device_identity','max_output'])
      or coalesce(p_route->>'artifact_digest','') !~ '^[0-9a-f]{64}$'
      or coalesce(p_route->>'inventory_digest','') !~ '^[0-9a-f]{64}$'
      or coalesce(p_route->>'revision','') !~ '^[a-zA-Z0-9._-]{1,80}$'
      or coalesce(p_route->>'engine','') not in ('llama.cpp','transformers')
      or jsonb_typeof(p_route->'max_output') is distinct from 'number'
      or coalesce(p_route->>'max_output','') !~ '^[0-9]{1,3}$' then
      raise exception 'Invalid registered deployment' using errcode='22023';
    end if;
    maximum:=(p_route->>'max_output')::integer;
    engine:=case when p_route->>'engine'='llama.cpp' then 'llama' else 'transformers' end;
    identity:=p_route->>'device_identity';
    if maximum not between 1 and 512
      or not coalesce((p_route->>'device'='cpu' and identity='cpu') or
        (p_route->>'device'='cuda' and identity ~ '^GPU-[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$'
         and identity<>'GPU-00000000-0000-0000-0000-000000000000'),false)
      or p_route->>'alias' is distinct from 'thinkframe-local-'||(p_route->>'artifact_digest')||'-'||engine||'-'||identity then
      raise exception 'Invalid registered resource' using errcode='22023';
    end if;
  elsif p_workspaces is not null then
    raise exception 'Invalid legacy claim' using errcode='22023';
  end if;
  perform private.reap_durable_jobs_impl(20);
  select q.* into j from private.durable_jobs q
    where q.state='queued' and q.kind=any(p_kinds) and q.available_at<=clock_timestamp()
      and q.deadline>clock_timestamp() and q.cancel_requested_at is null and q.attempt<q.max_attempts
      and private.job_actor_allowed(q.workspace_id,q.actor_id)
      and private.entitlement_job_allowed(q.workspace_id,q.kind,q.id,true)
      and (q.kind<>'local_chat' or private.entitlement_subscription(q.workspace_id) is null
        or p_route is not null and private.entitlement_compute_allowed(q.workspace_id,p_route->>'device',q.deadline))
      and (q.kind<>'local_chat' or exists(
        select from private.local_ai_runs r where r.id=q.id and r.expires_at>clock_timestamp() and
          ((p_route is null and (r.model_route is null or r.model_route->>'mode'='legacy'))
           or (p_route is not null and q.workspace_id=any(p_workspaces) and r.max_output<=maximum and
             (r.model_route=p_route or (r.model_route is null and q.attempt=0
              and r.objective_checkpoint_version=0 and not exists(
                select from private.local_specialist_tasks t where t.root=q.id)))))))
    order by q.available_at,q.created_at,q.id limit 1 for update of q skip locked;
  if not found then return null; end if;
  perform private.refresh_workspace_entitlements(j.workspace_id);
  if not private.job_actor_allowed(j.workspace_id,j.actor_id)
    or not private.entitlement_job_allowed(j.workspace_id,j.kind,j.id,true) then return null; end if;
  if p_route is not null then
    -- Bind before publishing the running lease. A crash after commit cannot
    -- leave an unbound registered attempt or let a different device steal it.
    update private.local_ai_runs set model_route=p_route
      where id=j.id and (model_route=p_route or model_route is null);
    if not found then return null; end if;
  end if;
  update private.durable_jobs set state='running',worker_id=p_worker,
    attempt=attempt+1,fence=fence+1,lease_until=least(deadline,clock_timestamp()+make_interval(secs=>p_lease_seconds)),
    heartbeat_at=clock_timestamp(),updated_at=clock_timestamp()
    where id=j.id returning * into j;
  perform private.record_job_event(j,'CLAIMED');
  return private.job_projection(j);
end $$;
create or replace function private.claim_neural_job(p_worker uuid,p_lease_seconds integer,p_routes jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare j private.durable_jobs%rowtype;
begin
  if p_worker is null or p_lease_seconds is null or p_lease_seconds not between 3 and 60
    or jsonb_typeof(p_routes) is distinct from 'array' or jsonb_array_length(p_routes) not between 1 and 16 then
    raise exception 'Invalid worker' using errcode='22023'; end if;
  perform private.reap_durable_jobs_impl(20);
  delete from private.neural_media where id in (select n.id from private.neural_media n
    join private.durable_jobs q on n.id=q.id where n.expires_at<=clock_timestamp() and q.state not in ('queued','running')
    order by n.expires_at limit 20 for update of q skip locked);
  select q.* into j from private.durable_jobs q join private.neural_media n on n.id=q.id
    where q.kind='neural_media' and q.state='queued' and q.available_at<=clock_timestamp()
      and q.deadline>clock_timestamp() and q.cancel_requested_at is null and q.attempt<q.max_attempts
      and n.expires_at>clock_timestamp() and n.route in (select value from jsonb_array_elements(p_routes))
      and private.job_actor_allowed(q.workspace_id,q.actor_id)
      and private.entitlement_job_allowed(q.workspace_id,q.kind,q.id,true)
      and private.entitlement_compute_allowed(q.workspace_id,n.route->>'device',q.deadline)
    order by q.available_at,q.created_at,q.id limit 1 for update of q skip locked;
  if not found then return null; end if;
  perform private.refresh_workspace_entitlements(j.workspace_id);
  if not private.entitlement_job_allowed(j.workspace_id,j.kind,j.id,true) then return null; end if;
  update private.durable_jobs set state='running',worker_id=p_worker,attempt=attempt+1,fence=fence+1,
    lease_until=least(deadline,clock_timestamp()+make_interval(secs=>p_lease_seconds)),
    heartbeat_at=clock_timestamp(),updated_at=clock_timestamp() where id=j.id returning * into j;
  perform private.record_job_event(j,'CLAIMED');
  return private.job_projection(j);
end $$;
revoke all on function private.claim_durable_job_scoped_impl(uuid,integer,text[],jsonb,uuid[]),
  private.claim_neural_job(uuid,integer,jsonb) from public,anon,authenticated,service_role;

-- Financial terms retain their own latest revision in the shared billing
-- ledger. Entitlement events cannot cancel an invoice subscription implicitly.
create or replace function public.workspace_billing(p_workspace uuid,p_change jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); owner boolean; editable boolean; rev integer; op text; cmd uuid;
  prior private.billing_events%rowtype; plan private.billing_plans%rowtype; quote private.workspace_quotes%rowtype;
  doc private.reporting_documents%rowtype; members integer; entitled boolean; subscription boolean;
  usage_minor numeric; tax_minor numeric; subtotal numeric; request_hash bytea;
begin
  select role='owner' into owner from public.workspace_members where workspace_id=p_workspace
    and user_id=actor and role in ('owner','admin') and status='active' for share;
  if not found or not private.job_actor_allowed(p_workspace,actor) then
    raise exception 'Forbidden' using errcode='42501'; end if;
  editable:=owner and coalesce(current_setting('app.thinkframe_statement_writes',true)='on',false)
    and coalesce(current_setting('app.thinkframe_billing_writes',true)='on',false);
  perform pg_advisory_xact_lock(hashtextextended(p_workspace::text,32));
  select coalesce(max(revision),0) into rev from private.billing_events where workspace_id=p_workspace;
  select count(*) into members from public.workspace_members where workspace_id=p_workspace and status='active';
  select enabled into subscription from private.workspace_statement_subscriptions where workspace_id=p_workspace
    order by revision desc limit 1 for share;
  select * into plan from private.billing_plans where workspace_id=p_workspace
    and entitlement_kind is null order by revision desc limit 1;
  select * into quote from private.workspace_quotes where id=plan.quote_id and workspace_id=p_workspace for share;
  entitled:=coalesce(subscription,false) and quote.id is not null and quote.voided_at is null and quote.seats>=members;
  if p_change is not null then
    if not editable or jsonb_typeof(p_change) is distinct from 'object'
      or p_change->'consent' is distinct from 'true'::jsonb or octet_length(p_change::text)>2048 then
      raise exception 'Owner authorization required' using errcode='42501'; end if;
    op:=p_change->>'action'; cmd:=(p_change->>'id')::uuid;
    request_hash:=sha256(convert_to(p_change::text,'UTF8'));
    select * into prior from private.billing_events where id=cmd;
    if found then
      if (prior.workspace_id,prior.actor,prior.request_hash) is distinct from (p_workspace,actor,request_hash)
        or prior.action not in ('subscribe','cancel','draft','issue','void') then
        raise exception 'Command conflict' using errcode='23505'; end if;
      return public.workspace_billing(p_workspace,null);
    end if;
    if (p_change->>'revision')::integer is distinct from rev then
      raise exception 'Refresh billing history' using errcode='23505'; end if;
    rev:=rev+1;
    insert into private.billing_events(workspace_id,revision,id,actor,action,request_hash)
      values(p_workspace,rev,cmd,actor,op,request_hash);
    if op='subscribe' then
      select * into quote from private.workspace_quotes where id=(p_change->>'quote_id')::uuid
        and workspace_id=p_workspace and voided_at is null and seats>=members for share;
      if not found or subscription is distinct from true or length(btrim(p_change->>'tax_label'))<1 then
        raise exception 'Reporting, active seats and current terms required' using errcode='23505'; end if;
      insert into private.billing_plans(workspace_id,revision,quote_id,tax_label,tax_bps,rate_minor)
        values(p_workspace,rev,quote.id,btrim(p_change->>'tax_label'),
        (p_change->>'tax_bps')::integer,(p_change->>'rate_minor')::integer);
    elsif op='cancel' and plan.quote_id is not null then
      insert into private.billing_plans(workspace_id,revision) values(p_workspace,rev);
    elsif op='draft' and entitled then
      select * into doc from private.reporting_documents where workspace_id=p_workspace
        and id=(p_change->>'document_id')::uuid and summary->>'cost_status'='zero_verified' for share;
      if not found or coalesce(doc.summary->>'total_tokens','') !~ '^[0-9]{1,20}$' then
        raise exception 'Closed statement required' using errcode='22023'; end if;
      usage_minor:=div((doc.summary->>'total_tokens')::numeric*plan.rate_minor+500000,1000000);
      subtotal:=quote.estimate_minor+usage_minor;
      tax_minor:=div(subtotal*plan.tax_bps+5000,10000);
      insert into private.workspace_invoices(id,workspace_id,plan_revision,document_id,snapshot)
        values(cmd,p_workspace,plan.revision,doc.id,jsonb_build_object(
          'kind','internal_invoice','month',doc.month,'statement',doc.summary,'plan',quote.plan_name,
          'currency',quote.currency,'seats',quote.seats,'unit_minor',quote.monthly_unit_minor,
          'seat_minor',quote.estimate_minor::text,'rate_minor',plan.rate_minor,'usage_minor',usage_minor::text,
          'tax_label',plan.tax_label,'tax_bps',plan.tax_bps,'tax_minor',tax_minor::text,
          'total_minor',(subtotal+tax_minor)::text,'amount_due_minor',0));
    elsif op in ('issue','void') then
      update private.workspace_invoices set state=case when op='issue' then 'issued' else 'void' end,
        issued_at=case when op='issue' then clock_timestamp() else issued_at end,
        voided_at=case when op='void' then clock_timestamp() end
        where workspace_id=p_workspace and id=(p_change->>'invoice_id')::uuid and state<>'void'
        and (op='void' or (entitled and state='draft' and plan_revision=plan.revision));
      if not found then raise exception 'Invoice unavailable' using errcode='23505'; end if;
    else raise exception 'Billing action unavailable' using errcode='23505'; end if;
    insert into public.audit_events(actor_user_id,workspace_id,event_type,metadata)
      values(actor,p_workspace,'billing.internal.'||op,jsonb_build_object('revision',rev,'command',cmd,
        'invoice_id',case when op='draft' then cmd else (p_change->>'invoice_id')::uuid end));
    return public.workspace_billing(p_workspace,null);
  end if;
  return jsonb_build_object('workspace_id',p_workspace,'actor_id',actor,'revision',rev,
    'can_edit',editable,'reporting',coalesce(subscription,false),'members',members,
    'entitled',entitled,'payments_enabled',false,
    'current_plan',case when quote.id is not null then jsonb_build_object('revision',plan.revision,'quote_id',quote.id,
      'name',quote.plan_name,'seats',quote.seats,'unit_minor',quote.monthly_unit_minor,'currency',quote.currency,
      'tax_bps',plan.tax_bps,'tax_label',plan.tax_label,'rate_minor',plan.rate_minor,'withdrawn',quote.voided_at is not null) end,
    'plans',coalesce((select jsonb_agg(jsonb_build_object('id',q.id,'name',q.plan_name,'seats',q.seats,
      'currency',q.currency,'unit_minor',q.monthly_unit_minor) order by q.issued_at desc)
      from private.workspace_quotes q where q.workspace_id=p_workspace and q.voided_at is null),'[]'::jsonb),
    'periods',coalesce((select jsonb_agg(jsonb_build_object('id',d.id,'month',d.month,'tokens',d.summary->>'total_tokens')
      order by d.month desc) from private.reporting_documents d where d.workspace_id=p_workspace
        and not exists(select from private.workspace_invoices i where i.workspace_id=p_workspace
          and i.document_id=d.id and i.state<>'void')),'[]'::jsonb),
    'invoices',coalesce((select jsonb_agg(to_jsonb(t) order by t.created_at desc) from
      (select * from private.workspace_invoices where workspace_id=p_workspace order by created_at desc limit 120) t),'[]'::jsonb),
    'history',coalesce((select jsonb_agg(to_jsonb(t) order by t.revision desc) from
      (select id,revision,b.actor,action,created_at from private.billing_events b where workspace_id=p_workspace
       order by revision desc limit 50) t),'[]'::jsonb));
end $$;
revoke all on function public.workspace_billing(uuid,jsonb) from public,anon,authenticated,service_role;
grant execute on function public.workspace_billing(uuid,jsonb) to authenticated;

-- Internal observations use existing coordinator process slots, not user
-- operation seats, workflow feature gates or user-job allowance.
create or replace function private.record_job_admission() returns trigger
language plpgsql security definer set search_path='' as $$
declare ceiling integer; used bigint; today date; limits private.capacity_history%rowtype;
begin
  if new.kind='workflow_run' and private.graph_controller_admission(new.id) then return new; end if;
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
create or replace function private.role_admission_guard() returns trigger
language plpgsql security definer set search_path='' as $$
declare restrictions jsonb; membership text;
begin
  if new.kind='workflow_run' and private.graph_controller_admission(new.id) then return new; end if;
  perform pg_advisory_xact_lock(hashtextextended(new.workspace_id::text,26));
  select p.restrictions into restrictions from private.job_denials p
    where p.workspace_id=new.workspace_id order by p.revision desc limit 1;
  if restrictions is null or restrictions='[]'::jsonb then return new; end if;
  select role::text into membership from public.workspace_members where workspace_id=new.workspace_id
    and user_id=new.actor_id and status='active' for share;
  if membership is null or restrictions @> jsonb_build_array(jsonb_build_object('role',membership,'kind',new.kind)) then
    raise exception 'Role cannot start this job' using errcode='42501';
  end if;
  return new;
end $$;
create or replace function private.submit_tool_workflow_impl(p_id uuid,p_workspace uuid,p_plan jsonb)
returns jsonb language plpgsql security definer set search_path='' as $fn$
declare
  actor uuid:=auth.uid(); j private.durable_jobs%rowtype; r private.tool_workflow_runs%rowtype;
  prior_controller text:=current_setting('thinkframe.graph_controller_id',true);
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor) then
    raise exception 'Forbidden' using errcode='42501'; end if;
  perform private.validate_tool_workflow_plan(p_plan);
  perform pg_advisory_xact_lock(hashtextextended(p_id::text,0));
  select * into r from private.tool_workflow_runs where id=p_id;
  if found then
    if (r.workspace_id,r.actor_id,r.plan) is distinct from (p_workspace,actor,p_plan) then
      raise exception 'Workflow conflict' using errcode='23505'; end if;
    select * into strict j from private.durable_jobs where id=p_id;
    return private.job_projection(j);
  end if;
  perform pg_advisory_xact_lock(hashtextextended(p_workspace::text||actor::text,3));
  if (p_plan->0->>'tool' is distinct from 'graph_advance' and (select count(*) from private.tool_workflow_runs w
      where w.workspace_id=p_workspace and w.actor_id=actor
        and w.created_at>clock_timestamp()-interval '1 hour'
        and not exists(select 1 from jsonb_array_elements(w.plan) step where step->>'tool'='graph_advance'))>=20)
    or (select count(*) from private.durable_jobs
        where workspace_id=p_workspace and actor_id=actor and kind='workflow_run'
          and state in ('queued','running'))>=4 then
    raise exception 'Workflow capacity reached' using errcode='22023'; end if;
  if p_plan->0->>'tool'='graph_advance' then
    perform set_config('thinkframe.graph_controller_id',p_id::text,true); end if;
  perform private.enqueue_durable_job_impl(p_id,p_workspace,actor,'workflow_run',p_id,
    clock_timestamp()+interval '5 minutes',3);
  insert into private.tool_workflow_runs(id,workspace_id,actor_id,plan)
    values(p_id,p_workspace,actor,p_plan);
  perform set_config('thinkframe.graph_controller_id',coalesce(prior_controller,''),true);
  select * into strict j from private.durable_jobs where id=p_id;
  return private.job_projection(j);
exception when others then
  perform set_config('thinkframe.graph_controller_id',coalesce(prior_controller,''),true); raise;
end
$fn$;
revoke all on function private.record_job_admission(),private.role_admission_guard(),
  private.submit_tool_workflow_impl(uuid,uuid,jsonb) from public,anon,authenticated,service_role;
grant execute on function private.submit_tool_workflow_impl(uuid,uuid,jsonb) to authenticated;

create function private.entitlement_resource_available(p_workspace uuid,p_resource text,p_amount bigint)
returns boolean language plpgsql stable security definer set search_path='' as $body$
declare policy jsonb:=private.entitlement_subscription(p_workspace); used bigint; today date:=(clock_timestamp() at time zone 'UTC')::date;
begin
  if policy is null then return true; end if;
  if p_amount is null or p_amount<0 or p_resource not in ('local_input_tokens','local_output_tokens',
      'gemini_tokens','media_jobs','cpu_time_reserved_ms','gpu_time_reserved_ms') then return false; end if;
  select coalesce(sum(coalesce((entitlement_resources->>p_resource)::bigint,0)),0) into used
    from private.workspace_execution_days where workspace_id=p_workspace
      and utc_day between date_trunc('month',today::timestamp)::date and today;
  return p_amount<=(policy->'definition'->'limits'->>(p_resource||'_monthly'))::bigint-used;
end
$body$;
revoke all on function private.entitlement_resource_available(uuid,text,bigint) from public,anon,authenticated,service_role;

create function private.graph_entitlement_blocker(p_root uuid,p_node jsonb)
returns text language plpgsql stable security definer set search_path='' as $body$
declare job private.durable_jobs%rowtype; policy jsonb; features jsonb; limits jsonb; grant_row jsonb;
  selection jsonb; route jsonb; feature text; today date:=(clock_timestamp() at time zone 'UTC')::date; requested bigint;
  membership text; restrictions jsonb; execution_kind text; daily_ceiling integer; capacity private.capacity_history%rowtype;
begin
  select * into job from private.durable_jobs where id=p_root;
  if job.id is null then return 'OBJECTIVE_UNAVAILABLE'; end if;
  select role::text into membership from public.workspace_members where workspace_id=job.workspace_id
    and user_id=job.actor_id and status='active';
  select p.restrictions into restrictions from private.job_denials p
    where p.workspace_id=job.workspace_id order by revision desc limit 1;
  execution_kind:=case p_node->>'action' when 'tool' then 'workflow_run' when 'knowledge' then 'workflow_run'
    when 'local' then 'local_chat' when 'gemini' then 'gemini_chat' when 'media' then 'neural_media' else null end;
  if membership is null or restrictions @> jsonb_build_array(jsonb_build_object('role',membership,'kind',execution_kind)) then
    return 'WORKSPACE_ROLE_RESTRICTED'; end if;
  select daily_jobs into daily_ceiling from private.workspace_execution_limits
    where workspace_id=job.workspace_id order by revision desc limit 1;
  select * into capacity from private.capacity_history where workspace_id=job.workspace_id order by revision desc limit 1;
  if coalesce((select admissions from private.workspace_execution_days where workspace_id=job.workspace_id and utc_day=today),0)>=daily_ceiling
    or coalesce((select sum(admissions) from private.workspace_execution_days where workspace_id=job.workspace_id
      and utc_day between date_trunc('month',today::timestamp)::date and today),0)>=capacity.monthly
    or coalesce((select admissions from private.member_admissions
      where workspace_id=job.workspace_id and actor_id=job.actor_id and utc_day=today),0)>=capacity.member_daily then
    return 'WORKSPACE_JOB_CAPACITY'; end if;
  policy:=private.entitlement_subscription(job.workspace_id);
  if policy is null then return null; end if;
  if private.entitlement_effective_state(policy,clock_timestamp()) not in ('active','renewal_due') then
    return 'WORKSPACE_SUBSCRIPTION_INACTIVE'; end if;
  features:=policy->'definition'->'features'; limits:=policy->'definition'->'limits';
  feature:=case p_node->>'action' when 'tool' then 'tools' when 'knowledge' then 'knowledge'
    when 'local' then 'local_inference' when 'gemini' then 'gemini_inference' when 'media' then 'media' else null end;
  if features->'agents' is distinct from 'true'::jsonb or feature is null
    or features->feature is distinct from 'true'::jsonb then return 'WORKSPACE_FEATURE_RESTRICTED'; end if;
  if p_node->>'action' in ('tool','knowledge') and features->'workflows' is distinct from 'true'::jsonb then
    return 'WORKSPACE_FEATURE_RESTRICTED'; end if;
  if coalesce((select admissions from private.workspace_execution_days
      where workspace_id=job.workspace_id and utc_day=today),0)>=(limits->>'daily_jobs')::bigint
    or coalesce((select sum(admissions) from private.workspace_execution_days where workspace_id=job.workspace_id
      and utc_day between date_trunc('month',today::timestamp)::date and today),0)>=(limits->>'monthly_jobs')::bigint
    or coalesce((select admissions from private.member_admissions
      where workspace_id=job.workspace_id and actor_id=job.actor_id and utc_day=today),0)>=(limits->>'member_daily_jobs')::bigint
    or private.entitlement_operation_slots(job.workspace_id,false)>=(limits->>'concurrent_jobs')::integer then
    return 'WORKSPACE_JOB_CAPACITY'; end if;
  if p_node->>'action' in ('local','gemini') then
    grant_row:=private.graph_model_grant(p_root,p_node->>'id'); selection:=grant_row->'selection';
    if grant_row is not null and p_node->>'action'='local' then
      if not private.entitlement_resource_available(job.workspace_id,'local_input_tokens',
          (selection->'prompt_measurement'->>'input_tokens')::bigint)
        or not private.entitlement_resource_available(job.workspace_id,'local_output_tokens',
          (selection->>'max_output')::bigint) then return 'WORKSPACE_TOKEN_CAPACITY'; end if;
      route:=selection->'route';
    elsif grant_row is not null and not private.entitlement_resource_available(job.workspace_id,'gemini_tokens',
      (selection->>'token_ceiling')::bigint) then return 'WORKSPACE_TOKEN_CAPACITY'; end if;
  elsif p_node->>'action'='media' then
    if not private.entitlement_resource_available(job.workspace_id,'media_jobs',1) then return 'WORKSPACE_MEDIA_CAPACITY'; end if;
    grant_row:=private.graph_media_grant(p_root,p_node->>'id'); route:=grant_row->'selection'->'route';
  end if;
  if route is not null then
    feature:=case when route->>'device'='cpu' then 'cpu_compute' else 'gpu_compute' end;
    if features->feature is distinct from 'true'::jsonb then return 'WORKSPACE_FEATURE_RESTRICTED'; end if;
    requested:=coalesce((grant_row->>'seconds')::bigint,300)*1000;
    if not private.entitlement_resource_available(job.workspace_id,
      case when feature='cpu_compute' then 'cpu_time_reserved_ms' else 'gpu_time_reserved_ms' end,requested) then
      return 'WORKSPACE_DEVICE_CAPACITY'; end if;
  end if;
  return null;
end
$body$;
revoke all on function private.graph_entitlement_blocker(uuid,jsonb) from public,anon,authenticated,service_role;

-- Project actual policy blockers into the same graph. The 011 observer already
-- hashes these facts and bounds unchanged observations; its existing eligibility
-- predicate sees ready=false rather than repeatedly enqueueing a doomed job.
alter function public.review_route_graph(uuid,uuid,boolean,text) rename to review_graph_before_entitlements;
alter function public.review_graph_before_entitlements(uuid,uuid,boolean,text) set schema private;
revoke all on function private.review_graph_before_entitlements(uuid,uuid,boolean,text) from public,anon,authenticated,service_role;
create function public.review_route_graph(p_workspace uuid,p_root uuid,p_bind boolean default false,p_digest text default null)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare report jsonb; node jsonb; nodes jsonb:='[]'::jsonb; reason text; blocked boolean:=false;
  active boolean:=false; unresolved boolean:=false; final_released boolean:=false; policy jsonb;
begin
  report:=private.review_graph_before_entitlements(p_workspace,p_root,p_bind,p_digest);
  if report->>'state' is distinct from 'bound' then return report; end if;
  policy:=private.entitlement_subscription(p_workspace);
  for node in select value from jsonb_array_elements(report->'nodes') loop
    reason:=null;
    if node->>'job_id' is null and node->>'state' not in ('released','cancelled','skipped','unavailable')
      and node->>'blocked_reason' is distinct from 'OBJECTIVE_CANCELLED'
      and node->>'blocked_reason' is distinct from 'OBJECTIVE_EXPIRED' then
      reason:=private.graph_entitlement_blocker(p_root,node);
    end if;
    if reason is not null then
      blocked:=true;
      node:=node||jsonb_build_object('ready',false,'state','blocked','blocked_reason',reason,
        'entitlement_blocked_reason',reason,
        'resource_wait_reason',case when reason like '%CAPACITY' then reason else null end);
    end if;
    nodes:=nodes||jsonb_build_array(node);
    active:=active or coalesce(node->>'execution_state' in ('queued','running'),false);
    unresolved:=unresolved or node->>'execution_state'='reconciliation_required'
      or jsonb_array_length(coalesce(node->'uncertain_dependencies','[]'::jsonb))>0;
    final_released:=final_released or node->>'id'='finish' and node->>'state'='released';
  end loop;
  return report||jsonb_build_object('nodes',nodes,
    'workspace_entitlement_state',private.entitlement_effective_state(policy,clock_timestamp()),
    'objective_state',case when blocked and not active and not coalesce(unresolved,false) and not coalesce(final_released,false)
      and report->>'objective_state' not in ('cancelled','expired','completed','partially_completed','reconciliation_required')
      then 'blocked' else report->>'objective_state' end);
end
$body$;
revoke all on function public.review_route_graph(uuid,uuid,boolean,text) from public,anon,authenticated,service_role;
grant execute on function public.review_route_graph(uuid,uuid,boolean,text) to authenticated;

-- Synchronous compatibility transports cannot bypass a configured durable
-- resource policy. This read is a restriction check, never an execution grant.
create function public.check_workspace_execution_entitlement(
  p_workspace uuid,p_feature text,p_durable_required boolean default false
) returns jsonb language plpgsql security definer set search_path='' as $body$
declare actor uuid:=auth.uid(); policy jsonb; state text; permitted boolean; reason text;
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor)
    or p_feature is null or not p_feature=any(private.entitlement_feature_keys())
    or p_durable_required is null then raise exception 'Workspace execution scope required' using errcode='42501'; end if;
  policy:=private.refresh_workspace_entitlements(p_workspace);
  state:=private.entitlement_effective_state(policy,clock_timestamp());
  permitted:=private.workspace_feature_allowed(p_workspace,p_feature);
  if not permitted then
    reason:=case when state<>'active' then 'WORKSPACE_SUBSCRIPTION_INACTIVE' else 'WORKSPACE_FEATURE_RESTRICTED' end;
  elsif p_durable_required and policy is not null then
    permitted:=false; reason:='REGISTERED_DURABLE_COMPUTE_REQUIRED';
  end if;
  return jsonb_build_object('workspace_id',p_workspace,'actor_id',actor,'feature',p_feature,
    'durable_required',p_durable_required,'allowed',permitted,'reason',reason,'state',state,
    'policy_revision',policy->'revision','execution_granted',false);
end
$body$;
revoke all on function public.check_workspace_execution_entitlement(uuid,text,boolean) from public,anon,authenticated,service_role;
grant execute on function public.check_workspace_execution_entitlement(uuid,text,boolean) to authenticated;

commit;
