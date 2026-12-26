-- Independent hosted effect capacity and consent. Additive, default-off,
-- and never changes the one-in-flight actor/workspace job admission.
begin;
alter table private.gemini_chat_runs
  add column dispatch_consent_kind text,
  add column dispatch_consent_digest text,
  add column dispatch_consented_at timestamptz,
  add constraint gemini_dispatch_consent_pair check (
    (dispatch_consent_kind is null)=(dispatch_consent_digest is null)
    and (dispatch_consent_kind is null)=(dispatch_consented_at is null)
    and (dispatch_consent_kind is null or dispatch_consent_kind in
      ('submit','turn','hybrid_root','context','reroute','objective_child'))
    and (dispatch_consent_digest is null or dispatch_consent_digest ~ '^[a-f0-9]{64}$')
  );

create function private.gemini_effect_binding(j private.durable_jobs,r private.gemini_chat_runs,k text)
returns text language sql immutable set search_path='' as $$
  select encode(sha256(convert_to(jsonb_build_array(
    'gemini-dispatch-consent-v1',k,j.id,j.actor_id,j.workspace_id,j.kind,j.resource_id,
    r.account_id,r.credential_id,r.model_id,encode(sha256(convert_to(r.prompt,'UTF8')),'hex'),
    r.max_output,r.conversation_id,r.source_turn,r.turn_kind,r.allow_local_recovery,
    r.objective_root_id,extract(epoch from r.objective_root_created_at),
    r.objective_node,r.objective_sources,r.source_guards)::text,'UTF8')),'hex')
$$;

-- Only the enclosing authenticated submit transaction can bind new consent.
-- Existing unbound jobs are never retroactively authorized. Repeated identical
-- consent may return an existing record, not another dispatch.
create function private.bind_gemini_effect_consent(p_id uuid,p_workspace uuid,
  p_prompt text,p_max_output integer,p_model text,p_kind text,p_consent boolean)
returns void language plpgsql security definer set search_path='' as $$
declare j private.durable_jobs%rowtype; r private.gemini_chat_runs%rowtype; binding text;
begin
  if auth.uid() is null or p_consent is distinct from true
     or not private.job_actor_allowed(p_workspace,auth.uid()) then
    raise exception 'Explicit Gemini consent required' using errcode='42501';
  end if;
  select * into j from private.durable_jobs where id=p_id for update;
  if not found or (j.workspace_id,j.actor_id,j.kind,j.resource_id) is distinct from
      (p_workspace,auth.uid(),'gemini_chat',p_id) then
    raise exception 'Request consent scope changed' using errcode='42501'; end if;
  select * into r from private.gemini_chat_runs where id=p_id and expires_at>clock_timestamp() for update;
  if not found or (r.prompt,r.max_output,r.model_id) is distinct from
      (p_prompt,p_max_output,p_model) then
    raise exception 'Request consent payload changed' using errcode='23505'; end if;
  binding:=private.gemini_effect_binding(j,r,p_kind);
  if r.dispatch_consent_digest is not null then
    if r.dispatch_consent_digest is distinct from binding or r.dispatch_consent_kind is distinct from p_kind then
      raise exception 'Request consent binding changed' using errcode='23505'; end if;
    return;
  end if;
  if j.created_at<transaction_timestamp() or j.state<>'queued' or j.effect_started_at is not null then
    raise exception 'New explicit request required' using errcode='23505'; end if;
  update private.gemini_chat_runs set dispatch_consent_kind=p_kind,
    dispatch_consent_digest=binding,dispatch_consented_at=clock_timestamp() where id=p_id;
end $$;

create function public.submit_authorized_gemini(p_id uuid,p_workspace uuid,p_prompt text,p_max_output integer,p_model text,p_consent boolean)
returns jsonb language plpgsql security definer set search_path='' as $$
declare result jsonb;
begin
  if auth.uid() is null or p_consent is distinct from true
    or not private.job_actor_allowed(p_workspace,auth.uid()) then
    raise exception 'Explicit Gemini consent required' using errcode='42501'; end if;
  
  result:=private.submit_gemini_chat_impl(p_id,p_workspace,p_prompt,p_max_output);
  perform private.bind_gemini_effect_consent(p_id,p_workspace,p_prompt,p_max_output,p_model,'submit',p_consent);
  return result;
end $$;
revoke all on function public.submit_authorized_gemini(uuid,uuid,text,integer,text,boolean) from public,anon,authenticated,service_role;
grant execute on function public.submit_authorized_gemini(uuid,uuid,text,integer,text,boolean) to authenticated;

create function public.submit_authorized_gemini_turn(p_workspace uuid,p_source uuid,p_action text,p_id uuid,p_prompt text,p_max_output integer,p_model text,p_consent boolean)
returns jsonb language plpgsql security definer set search_path='' as $$
declare result jsonb;
begin
  if auth.uid() is null or p_consent is distinct from true
    or not private.job_actor_allowed(p_workspace,auth.uid()) then
    raise exception 'Explicit Gemini consent required' using errcode='42501'; end if;
  if p_action not in ('continue','regenerate','edit') or p_action is null then raise exception 'Invalid turn' using errcode='22023'; end if;
  result:=private.gemini_turn_impl(p_workspace,p_source,p_action,p_id,p_prompt,p_max_output,0);
  perform private.bind_gemini_effect_consent(p_id,p_workspace,p_prompt,p_max_output,p_model,'turn',p_consent);
  return result;
end $$;
revoke all on function public.submit_authorized_gemini_turn(uuid,uuid,text,uuid,text,integer,text,boolean) from public,anon,authenticated,service_role;
grant execute on function public.submit_authorized_gemini_turn(uuid,uuid,text,uuid,text,integer,text,boolean) to authenticated;

create or replace function public.hybrid_root(p_workspace uuid,p_id uuid,p_prompt text,p_max_output integer,p_consent boolean)
returns jsonb language plpgsql security definer set search_path='' as $$
declare result jsonb;
begin
  if auth.uid() is null or p_consent is distinct from true
    or not private.job_actor_allowed(p_workspace,auth.uid()) then
    raise exception 'Explicit Gemini consent required' using errcode='42501'; end if;
  
  result:=private.hybrid_root_impl(p_workspace,p_id,p_prompt,p_max_output,p_consent);
  perform private.bind_gemini_effect_consent(p_id,p_workspace,p_prompt,p_max_output,result->>'model_id','hybrid_root',p_consent);
  return result;
end $$;

create or replace function public.submit_context_gemini(p_id uuid,p_workspace uuid,p_prompt text,p_max_output integer,p_model text,p_consent boolean)
returns jsonb language plpgsql security definer set search_path='' as $$
declare result jsonb;
begin
  if auth.uid() is null or p_consent is distinct from true
    or not private.job_actor_allowed(p_workspace,auth.uid()) then
    raise exception 'Explicit Gemini consent required' using errcode='42501'; end if;
  
  result:=private.submit_context_gemini_impl(p_id,p_workspace,p_prompt,p_max_output,p_model,p_consent);
  perform private.bind_gemini_effect_consent(p_id,p_workspace,p_prompt,p_max_output,p_model,'context',p_consent);
  return result;
end $$;

create or replace function public.submit_observed_route(p_workspace uuid,p_source uuid,p_id uuid,p_model text,p_consent boolean,p_prompt text,p_maximum integer,p_binding text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare result jsonb;
begin
  if auth.uid() is null or p_consent is distinct from true
    or not private.job_actor_allowed(p_workspace,auth.uid()) then
    raise exception 'Explicit Gemini consent required' using errcode='42501'; end if;
  
  result:=private.submit_observed_route_impl(p_workspace,p_source,p_id,p_model,p_consent,p_prompt,p_maximum,p_binding);
  perform private.bind_gemini_effect_consent(p_id,p_workspace,p_prompt,p_maximum,p_model,'reroute',p_consent);
  return result;
end $$;

create or replace function public.submit_confirmed_gemini_child(p_root uuid,p_id uuid,p_workspace uuid,p_prompt text,p_max_output integer,p_sources uuid[],p_digest text,p_consent boolean)
returns jsonb language plpgsql security definer set search_path='' as $$
declare result jsonb;
begin
  if auth.uid() is null or p_consent is distinct from true
    or not private.job_actor_allowed(p_workspace,auth.uid()) then
    raise exception 'Explicit Gemini consent required' using errcode='42501'; end if;
  
  result:=private.submit_confirmed_gemini_child_impl(p_root,p_id,p_workspace,p_prompt,p_max_output,p_sources,p_digest,p_consent);
  perform private.bind_gemini_effect_consent(p_id,p_workspace,p_prompt,p_max_output,result->>'model_id','objective_child',p_consent);
  return result;
end $$;

revoke all on function private.gemini_effect_binding(private.durable_jobs,private.gemini_chat_runs,text),
  private.bind_gemini_effect_consent(uuid,uuid,text,integer,text,text,boolean)
  from public,anon,authenticated,service_role;

-- This operator-only revisioned policy is independent of the requester,
-- provider quotas and the existing per-workspace queue. It is initially off.
do $$
begin
  if not exists(select 1 from pg_roles where rolname='thinkframe_gemini_capacity_operator') then
    create role thinkframe_gemini_capacity_operator nologin noinherit nosuperuser nocreatedb nocreaterole noreplication nobypassrls;
  elsif exists(select 1 from pg_roles where rolname='thinkframe_gemini_capacity_operator'
      and (rolcanlogin or rolsuper or rolcreatedb or rolcreaterole or rolreplication or rolbypassrls)) then
    raise exception 'Unsafe capacity operator role';
  end if;
end $$;
grant usage on schema private to thinkframe_gemini_capacity_operator;
create table private.gemini_effect_policy(
  singleton boolean primary key default true check(singleton),
  revision integer not null check(revision between 0 and 2147483646),
  enforced boolean not null,
  valid_until timestamptz,
  serial bigint not null default 0 check(serial>=0),
  check(not enforced or valid_until is not null)
);
insert into private.gemini_effect_policy(singleton,revision,enforced) values(true,0,false);
create table private.gemini_effect_limits(
  scope_kind text not null check(scope_kind in ('provider','model','workspace','user','account')),
  scope_key text not null check(length(scope_key) between 1 and 220),
  max_outstanding integer not null check(max_outstanding between 0 and 16),
  primary key(scope_kind,scope_key)
);
create table private.gemini_effect_policy_history(
  revision integer primary key,
  changed_at timestamptz not null default clock_timestamp(),
  operator_role name not null,
  enforced boolean not null,
  valid_until timestamptz,
  limits jsonb not null
);
alter table private.gemini_effect_policy enable row level security;
alter table private.gemini_effect_policy force row level security;
alter table private.gemini_effect_limits enable row level security;
alter table private.gemini_effect_limits force row level security;
alter table private.gemini_effect_policy_history enable row level security;
alter table private.gemini_effect_policy_history force row level security;
revoke all on private.gemini_effect_policy,private.gemini_effect_limits,private.gemini_effect_policy_history
  from public,anon,authenticated,service_role,thinkframe_gemini_capacity_operator;

create function private.configure_gemini_effect_capacity(p_expected integer,p_enforced boolean,
  p_valid_until timestamptz,p_limits jsonb,p_confirm boolean)
returns integer language plpgsql security definer set search_path='' as $$
declare policy private.gemini_effect_policy%rowtype; item jsonb; k text; v text;
begin
  if not pg_has_role(session_user,'thinkframe_gemini_capacity_operator','member') or p_confirm is distinct from true then
    raise exception 'Independent capacity operator required' using errcode='42501'; end if;
  if p_expected is null or p_enforced is null or jsonb_typeof(p_limits) is distinct from 'array'
    or jsonb_array_length(p_limits)>1000 or (p_enforced and (p_valid_until is null
      or not isfinite(p_valid_until) or p_valid_until<=clock_timestamp()
      or p_valid_until>clock_timestamp()+interval '24 hours')) then
    raise exception 'Invalid capacity policy' using errcode='22023'; end if;
  select * into strict policy from private.gemini_effect_policy where singleton for update;
  if policy.revision<>p_expected or policy.revision>=2147483646 then
    raise exception 'Capacity policy changed' using errcode='23505'; end if;
  delete from private.gemini_effect_limits;
  for item in select value from jsonb_array_elements(p_limits) loop
    if jsonb_typeof(item) is distinct from 'object' or
       (select count(*) from jsonb_object_keys(item))<>3 or
       jsonb_typeof(item->'scope_kind') is distinct from 'string' or
       jsonb_typeof(item->'scope_key') is distinct from 'string' or
       jsonb_typeof(item->'max_outstanding') is distinct from 'number' or
       coalesce(item->>'max_outstanding','') !~ '^([0-9]|1[0-6])$' then
       raise exception 'Invalid capacity limit' using errcode='22023'; end if;
    k:=item->>'scope_kind'; v:=item->>'scope_key';
    if not ((k='provider' and v='gemini') or (k='model' and length(v)<=207
        and v ~ '^gemini:models/[a-zA-Z0-9._-]+$') or
      (k in ('workspace','user','account') and v ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$')) then
      raise exception 'Invalid capacity scope' using errcode='22023'; end if;
    insert into private.gemini_effect_limits values(k,v,(item->>'max_outstanding')::integer);
  end loop;
  if p_enforced and (select count(distinct scope_kind) from private.gemini_effect_limits)<>5 then
    raise exception 'All five capacity scope types required' using errcode='22023'; end if;
  update private.gemini_effect_policy set revision=revision+1,enforced=p_enforced,
    valid_until=case when p_enforced then p_valid_until else null end where singleton returning * into policy;
  insert into private.gemini_effect_policy_history(revision,operator_role,enforced,valid_until,limits)
    values(policy.revision,session_user,policy.enforced,policy.valid_until,p_limits);
  return policy.revision;
end $$;
revoke all on function private.configure_gemini_effect_capacity(integer,boolean,timestamptz,jsonb,boolean)
  from public,anon,authenticated,service_role,thinkframe_gemini_capacity_operator;
grant execute on function private.configure_gemini_effect_capacity(integer,boolean,timestamptz,jsonb,boolean)
  to thinkframe_gemini_capacity_operator;

-- Claims for different accounts are serialized on the policy row before
-- counting. Claimed and ambiguous reservations both occupy capacity; a
-- timeout, deleted job or uncertain result cannot silently release a slot.
create index gemini_effect_outstanding_idx on public.ai_free_quota_reservations(account_id,model_id,workspace_id,user_id)
  where execution_state in ('claimed','ambiguous');

create function private.gemini_effect_capacity_allowed(q public.ai_free_quota_reservations)
returns boolean language plpgsql security definer set search_path='' as $$
declare policy private.gemini_effect_policy%rowtype; r private.gemini_chat_runs%rowtype;
  j private.durable_jobs%rowtype; lim record; used bigint; n integer; ceiling bigint;
begin
  -- Writing the serialization counter also fences stale repeatable-read
  -- snapshots. Config changes and new claims share this transaction lock.
  update private.gemini_effect_policy set serial=serial+1 where singleton returning * into strict policy;
  if not policy.enforced then return true; end if;
  if policy.valid_until<=clock_timestamp() then return false; end if;
  select * into j from private.durable_jobs where id=q.request_id;
  if not found or (j.kind,j.resource_id,j.actor_id,j.workspace_id,j.state) is distinct from
     ('gemini_chat',q.request_id,q.user_id,q.workspace_id,'running') or
     j.cancel_requested_at is not null or j.deadline<=clock_timestamp() or
     j.lease_until<=clock_timestamp() or not private.job_actor_allowed(j.workspace_id,j.actor_id) then return false; end if;
  select * into r from private.gemini_chat_runs where id=j.id;
  if not found or (r.account_id,r.credential_id,r.model_id) is distinct from
    (q.account_id,q.credential_id,q.model_id) or r.expires_at<=clock_timestamp() or
    r.dispatch_consented_at is null or r.dispatch_consented_at>clock_timestamp() or
    r.dispatch_consented_at+interval '5 minutes'<=clock_timestamp() or
    r.dispatch_consent_digest is distinct from private.gemini_effect_binding(j,r,r.dispatch_consent_kind)
    or not private.ai_gemini_owner_matches(q.account_id,q.credential_id,q.user_id,q.workspace_id,q.model_id)
    then return false; end if;
  -- The existing independent free-only quota charge must still cover all four
  -- original scope windows. This gate is restrictive, never another quota grant.
  select count(*),min(c.token_ceiling) into n,ceiling
    from private.ai_scoped_quota_charges c
    join private.ai_scoped_quota_windows w on (w.scope_kind,w.scope_key,w.window_start,w.window_end)=
      (c.scope_kind,c.scope_key,c.window_start,c.window_end)
    where c.request_id=q.request_id and (c.scope_kind,c.scope_key) in
      (('provider','gemini'),('model','gemini:'||q.model_id),('workspace',q.workspace_id::text),('user',q.user_id::text))
      and w.window_start<=clock_timestamp() and w.window_end>clock_timestamp()
      and w.requests_used>=1 and w.tokens_reserved>=c.token_ceiling;
  if n<>4 or ceiling is null or ceiling<r.max_output then return false; end if;
  n:=0;
  for lim in select * from private.gemini_effect_limits l where (l.scope_kind,l.scope_key) in
    (('provider','gemini'),('model','gemini:'||q.model_id),('workspace',q.workspace_id::text),
     ('user',q.user_id::text),('account',q.account_id::text)) loop
    n:=n+1;
    select count(*) into used from public.ai_free_quota_reservations a
      join public.ai_free_accounts acc on acc.id=a.account_id and acc.provider_id='gemini'
      where a.request_id<>q.request_id and a.execution_state in ('claimed','ambiguous') and
       (lim.scope_kind='provider' or (lim.scope_kind='model' and a.model_id=q.model_id)
        or (lim.scope_kind='workspace' and a.workspace_id=q.workspace_id)
        or (lim.scope_kind='user' and a.user_id=q.user_id)
        or (lim.scope_kind='account' and a.account_id=q.account_id));
    if used>=lim.max_outstanding then return false; end if;
  end loop;
  return n=5;
end $$;

create function private.guard_gemini_effect_claim() returns trigger
language plpgsql security definer set search_path='' as $$
begin
  if new.execution_state<>'claimed' then return new; end if;
  if tg_op='UPDATE' then
    if old.execution_state='claimed' then return new; end if;
  end if;
  if exists(select 1 from public.ai_free_accounts where id=new.account_id and provider_id='gemini')
    and not private.gemini_effect_capacity_allowed(new) then
    raise exception 'Hosted dispatch capacity or consent unavailable' using errcode='42501';
  end if;
  return new;
end $$;
create trigger gemini_effect_claim_gate before insert or update of execution_state on public.ai_free_quota_reservations
  for each row execute function private.guard_gemini_effect_claim();

-- Recheck at the last fenced effect barrier, after existing lineage, source,
-- worker and lease checks. Roll back the marker if the gate denies it.
alter function private.mark_durable_job_effect_impl(uuid,uuid,bigint) rename to mark_job_with_lineage;
revoke all on function private.mark_job_with_lineage(uuid,uuid,bigint) from public,anon,authenticated,service_role;
create function private.mark_durable_job_effect_impl(p_id uuid,p_worker uuid,p_fence bigint)
returns text language plpgsql security definer set search_path='' as $$
declare status text; q public.ai_free_quota_reservations%rowtype; enabled boolean;
begin
  begin
    status:=private.mark_job_with_lineage(p_id,p_worker,p_fence);
    if status='MARKED' and exists(select 1 from private.durable_jobs where id=p_id and kind='gemini_chat') then
      -- Serialize the policy snapshot even when no quota reservation was found.
      update private.gemini_effect_policy set serial=serial+1 where singleton returning enforced into strict enabled;
      if enabled then
        select * into q from public.ai_free_quota_reservations where request_id=p_id
          and execution_state='claimed' and claimed_until>clock_timestamp();
        if not found or not private.gemini_effect_capacity_allowed(q) then
          raise exception 'Gemini effect denied' using errcode='TF601'; end if;
      end if;
    end if;
    return status;
  exception when sqlstate 'TF601' then
    return 'CONTEXT_REVOKED';
  end;
end $$;
create or replace function public.mark_durable_job_effect(p_id uuid,p_worker uuid,p_fence bigint)
returns text language sql security invoker set search_path='' as $$
  select private.mark_durable_job_effect_impl(p_id,p_worker,p_fence)
$$;
revoke all on function private.gemini_effect_capacity_allowed(public.ai_free_quota_reservations),
  private.guard_gemini_effect_claim(),private.mark_durable_job_effect_impl(uuid,uuid,bigint)
  from public,anon,authenticated,service_role;
grant execute on function private.mark_durable_job_effect_impl(uuid,uuid,bigint) to service_role;

-- Read-only actor-scoped evidence: no other tenant's usage, credential IDs,
-- limit rows, operator identity or provider project information are returned.
create function public.hosted_effect_capacity(p_workspace uuid) returns jsonb
language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); policy private.gemini_effect_policy%rowtype;
  c private.ai_gemini_owner_connections%rowtype; n integer; blocked boolean;
  active bigint; uncertain bigint;
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor) then
    raise exception 'Forbidden' using errcode='42501'; end if;
  select * into strict policy from private.gemini_effect_policy where singleton;
  select * into c from private.ai_gemini_owner_connections where user_id=actor and workspace_id=p_workspace;
  select count(*),coalesce(bool_or(max_outstanding=0),false) into n,blocked from private.gemini_effect_limits l
    where (l.scope_kind,l.scope_key) in (('provider','gemini'),('model','gemini:'||c.model_id),
      ('workspace',p_workspace::text),('user',actor::text),('account',c.account_id::text));
  select count(*) filter(where q.execution_state='claimed'),count(*) filter(where q.execution_state='ambiguous')
    into active,uncertain from public.ai_free_quota_reservations q
    join public.ai_free_accounts a on a.id=q.account_id and a.provider_id='gemini'
    where q.workspace_id=p_workspace and q.user_id=actor and q.execution_state in ('claimed','ambiguous');
  return jsonb_build_object('workspace_id',p_workspace,'actor_id',actor,'revision',policy.revision,
    'enforced',policy.enforced,'policy_valid_until',policy.valid_until,'one_in_flight',true,
    'scope_status',case when not policy.enforced then 'inactive'
      when policy.valid_until<=clock_timestamp() then 'expired'
      when n<>5 or c.credential_id is null then 'missing'
      when blocked then 'blocked' else 'configured' end,
    'own_claimed',active,'own_uncertain',uncertain);
end $$;
revoke all on function public.hosted_effect_capacity(uuid) from public,anon,authenticated,service_role;
grant execute on function public.hosted_effect_capacity(uuid) to authenticated;
commit;
