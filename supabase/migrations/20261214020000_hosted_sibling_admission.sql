-- Operator-gated atomic admission of precisely two independent siblings of
-- one objective. No policy rows exist by default; ordinary submissions always
-- retain the original single-flight guard. No second worker queue is created.
begin;
alter table private.gemini_chat_runs
  add column sibling_policy_revision integer,
  add column sibling_capacity_revision integer,
  add constraint gemini_sibling_revision_pair check (
    (sibling_policy_revision is null and sibling_capacity_revision is null) or
    (sibling_policy_revision is not null and sibling_capacity_revision is not null
      and sibling_policy_revision>0 and sibling_capacity_revision>0)
  );
create table private.gemini_sibling_policies(
  workspace_id uuid not null,
  actor_id uuid not null,
  account_id uuid not null,
  credential_id uuid not null,
  model_id text not null,
  capacity_revision integer not null,
  revision integer not null check(revision between 1 and 2147483646),
  enabled boolean not null,
  valid_until timestamptz not null,
  primary key(workspace_id,actor_id)
);
create table private.gemini_sibling_policy_history(
  workspace_id uuid not null, actor_id uuid not null, revision integer not null,
  account_id uuid not null, credential_id uuid not null, model_id text not null,
  capacity_revision integer not null, enabled boolean not null, valid_until timestamptz not null,
  changed_at timestamptz not null default clock_timestamp(), operator_role name not null,
  primary key(workspace_id,actor_id,revision)
);
-- This is an admission receipt (not a runnable task). Root and child IDs are
-- retained separately from prompts. Deletion of the root deletes its receipt.
create table private.gemini_sibling_batches(
  root_id uuid primary key references private.gemini_chat_runs(id) on delete cascade,
  workspace_id uuid not null, actor_id uuid not null, account_id uuid not null,
  credential_id uuid not null, model_id text not null,
  capacity_revision integer not null, policy_revision integer not null,
  first_id uuid not null unique, second_id uuid not null unique,
  first_hash text not null check(first_hash ~ '^[a-f0-9]{64}$'),
  second_hash text not null check(second_hash ~ '^[a-f0-9]{64}$'),
  first_digest text not null check(first_digest ~ '^[a-f0-9]{64}$'),
  second_digest text not null check(second_digest ~ '^[a-f0-9]{64}$'),
  admission_tx bigint not null,
  admitted_at timestamptz not null default clock_timestamp(),
  check(root_id<>first_id and root_id<>second_id and first_id<>second_id)
);
alter table private.gemini_sibling_policies enable row level security;
alter table private.gemini_sibling_policies force row level security;
alter table private.gemini_sibling_policy_history enable row level security;
alter table private.gemini_sibling_policy_history force row level security;
alter table private.gemini_sibling_batches enable row level security;
alter table private.gemini_sibling_batches force row level security;
revoke all on private.gemini_sibling_policies,private.gemini_sibling_policy_history,private.gemini_sibling_batches
  from public,anon,authenticated,service_role,thinkframe_gemini_capacity_operator;

create function private.gemini_two_scope_limits(a uuid,m text,w uuid,u uuid)
returns boolean language sql stable security definer set search_path='' as $$
  select count(*)=5 and coalesce(bool_and(max_outstanding>=2),false)
  from private.gemini_effect_limits where (scope_kind,scope_key) in
    (('provider','gemini'),('model','gemini:'||m),('workspace',w::text),('user',u::text),('account',a::text))
$$;

create function private.configure_gemini_siblings(p_workspace uuid,p_actor uuid,p_expected integer,
  p_capacity_revision integer,p_enabled boolean,p_valid_until timestamptz,p_confirm boolean)
returns integer language plpgsql security definer set search_path='' as $$
declare g private.gemini_effect_policy%rowtype; p private.gemini_sibling_policies%rowtype;
  c private.ai_gemini_owner_connections%rowtype; old_revision integer;
begin
  if not pg_has_role(session_user,'thinkframe_gemini_capacity_operator','member')
    or p_confirm is distinct from true then raise exception 'Independent capacity operator required' using errcode='42501'; end if;
  if p_workspace is null or p_actor is null or p_expected is null or p_enabled is null
    or p_valid_until is null or not isfinite(p_valid_until) or p_valid_until<=clock_timestamp()
    or p_valid_until>clock_timestamp()+interval '24 hours' then
    raise exception 'Invalid sibling policy' using errcode='22023'; end if;
  perform pg_advisory_xact_lock(hashtextextended(p_workspace::text||p_actor::text,119));
  select * into c from private.ai_gemini_owner_connections where workspace_id=p_workspace and user_id=p_actor;
  if not found or c.credential_id is null then raise exception 'Connection unavailable' using errcode='42501'; end if;
  select * into strict g from private.gemini_effect_policy where singleton for share;
  if g.revision is distinct from p_capacity_revision or (p_enabled and
      (not g.enforced or g.valid_until<p_valid_until or not private.job_actor_allowed(p_workspace,p_actor)
       or not private.gemini_two_scope_limits(c.account_id,c.model_id,p_workspace,p_actor))) then
    raise exception 'Independent effect policy unavailable' using errcode='42501'; end if;
  select * into p from private.gemini_sibling_policies where workspace_id=p_workspace and actor_id=p_actor for update;
  old_revision:=coalesce(p.revision,0);
  if old_revision<>p_expected or old_revision>=2147483646 then
    raise exception 'Sibling policy changed' using errcode='23505'; end if;
  insert into private.gemini_sibling_policies(workspace_id,actor_id,account_id,credential_id,model_id,
    capacity_revision,revision,enabled,valid_until)
    values(p_workspace,p_actor,c.account_id,c.credential_id,c.model_id,g.revision,old_revision+1,p_enabled,p_valid_until)
    on conflict(workspace_id,actor_id) do update set account_id=excluded.account_id,
      credential_id=excluded.credential_id,model_id=excluded.model_id,capacity_revision=excluded.capacity_revision,
      revision=excluded.revision,enabled=excluded.enabled,valid_until=excluded.valid_until returning * into p;
  insert into private.gemini_sibling_policy_history(workspace_id,actor_id,revision,account_id,credential_id,
    model_id,capacity_revision,enabled,valid_until,operator_role)
    values(p.workspace_id,p.actor_id,p.revision,p.account_id,p.credential_id,p.model_id,p.capacity_revision,
      p.enabled,p.valid_until,session_user);
  return p.revision;
end $$;
revoke all on function private.configure_gemini_siblings(uuid,uuid,integer,integer,boolean,timestamptz,boolean)
  from public,anon,authenticated,service_role,thinkframe_gemini_capacity_operator;
grant execute on function private.configure_gemini_siblings(uuid,uuid,integer,integer,boolean,timestamptz,boolean)
  to thinkframe_gemini_capacity_operator;

create function private.gemini_sibling_policy_current(w uuid,u uuid,a uuid,c uuid,m text,r integer,g integer)
returns boolean language sql volatile security definer set search_path='' as $$
  select exists(select 1 from private.gemini_sibling_policies p
      join private.gemini_effect_policy ep on ep.singleton and ep.revision=p.capacity_revision
      join private.ai_gemini_owner_connections own on own.workspace_id=p.workspace_id and own.user_id=p.actor_id
      where (p.workspace_id,p.actor_id,p.account_id,p.credential_id,p.model_id,p.revision,p.capacity_revision)=
        (w,u,a,c,m,r,g) and p.enabled and ep.enforced
        and p.valid_until>clock_timestamp() and ep.valid_until>clock_timestamp()
        and (own.account_id,own.credential_id,own.model_id)=(a,c,m))
    and private.job_actor_allowed(w,u) and private.gemini_two_scope_limits(a,m,w,u)
$$;

create function private.gemini_sibling_payload_hash(id uuid,prompt text,max_output integer)
returns text language sql immutable strict set search_path='' as $$
  select encode(sha256(convert_to(jsonb_build_array(id,prompt,max_output)::text,'UTF8')),'hex')
$$;

-- Only the second member of the same atomic admission transaction may bypass
-- the active-job predicate. A retained receipt cannot authorize another job.
create function private.gemini_sibling_enqueue_allowed(id uuid,w uuid,u uuid,prompt text,maximum integer)
returns boolean language sql volatile security definer set search_path='' as $$
  select exists(select 1 from private.gemini_sibling_batches b
    where b.second_id=id and b.workspace_id=w and b.actor_id=u and b.admission_tx=txid_current()
      and b.second_hash=private.gemini_sibling_payload_hash(id,prompt,maximum)
      and private.gemini_sibling_policy_current(w,u,b.account_id,b.credential_id,b.model_id,b.policy_revision,b.capacity_revision)
      and (select count(*) from private.durable_jobs j where j.workspace_id=w and j.actor_id=u
        and j.kind='gemini_chat' and j.state in ('queued','running'))=1
      and exists(select 1 from private.durable_jobs j join private.gemini_chat_runs r on r.id=j.id
        where j.id=b.first_id and j.workspace_id=w and j.actor_id=u and j.kind='gemini_chat' and j.state='queued'
          and (r.account_id,r.credential_id,r.model_id,r.objective_root_id)=(b.account_id,b.credential_id,b.model_id,b.root_id)
          and b.first_hash=private.gemini_sibling_payload_hash(r.id,r.prompt,r.max_output)
          and r.dispatch_consent_digest is not null
          and r.sibling_policy_revision=b.policy_revision and r.sibling_capacity_revision=b.capacity_revision))
$$;
create or replace function private.submit_gemini_chat_impl(p_id uuid,p_workspace uuid,p_prompt text,p_max_output integer)
returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); j private.durable_jobs%rowtype; r private.gemini_chat_runs%rowtype;
  c private.ai_gemini_owner_connections%rowtype; a public.ai_free_accounts%rowtype;
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor) then raise exception 'Forbidden' using errcode='42501'; end if;
  if p_id is null or p_prompt is null or octet_length(p_prompt) not between 1 and 4000 or length(btrim(p_prompt))=0
    or p_max_output is null or p_max_output not between 1 and 512 then raise exception 'Invalid Gemini request' using errcode='22023'; end if;
  perform pg_advisory_xact_lock(hashtextextended(p_id::text,0));
  select * into j from private.durable_jobs where id=p_id;
  if found then
    select * into r from private.gemini_chat_runs where id=p_id and expires_at>clock_timestamp();
    if not found or (j.workspace_id,j.actor_id,j.kind,r.prompt,r.max_output) is distinct from
      (p_workspace,actor,'gemini_chat',p_prompt,p_max_output) then raise exception 'Run conflict' using errcode='23505'; end if;
    return private.gemini_chat_projection(j,r);
  end if;
  perform pg_advisory_xact_lock(hashtextextended(p_workspace::text||actor::text,10));
  if (select count(*) from private.durable_jobs where workspace_id=p_workspace and actor_id=actor
      and kind='gemini_chat' and created_at>clock_timestamp()-interval '1 hour')>=10
    or (exists(select 1 from private.durable_jobs where workspace_id=p_workspace and actor_id=actor
      and kind='gemini_chat' and state in ('queued','running')) and
      not private.gemini_sibling_enqueue_allowed(p_id,p_workspace,actor,p_prompt,p_max_output))
    or (select count(*) from private.gemini_chat_runs r join private.durable_jobs q on q.id=r.id
      where q.workspace_id=p_workspace and q.actor_id=actor)>=100 then raise exception 'Gemini queue capacity reached' using errcode='22023'; end if;
  select * into c from private.ai_gemini_owner_connections where user_id=actor and workspace_id=p_workspace;
  if not found or c.credential_id is null then raise exception 'Gemini not connected' using errcode='42501'; end if;
  select * into a from public.ai_free_accounts where id=c.account_id and provider_id='gemini' for share;
  if not found or not a.enabled or a.credential_id is distinct from c.credential_id
    or private.ai_gemini_billing_expiry(a.id,c.credential_id,clock_timestamp()) is null then
    raise exception 'Free Gemini account not verified' using errcode='42501';
  end if;
  perform private.enqueue_durable_job_impl(p_id,p_workspace,actor,'gemini_chat',p_id,clock_timestamp()+interval '5 minutes',1);
  insert into private.gemini_chat_runs(id,account_id,credential_id,model_id,prompt,max_output)
    values(p_id,c.account_id,c.credential_id,c.model_id,p_prompt,p_max_output) returning * into r;
  select * into strict j from private.durable_jobs where id=p_id;
  return private.gemini_chat_projection(j,r);
end $$;


create function public.gemini_sibling_policy(p_workspace uuid,p_root uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid(); r private.gemini_chat_runs%rowtype; p private.gemini_sibling_policies%rowtype;
begin
  if u is null or not private.job_actor_allowed(p_workspace,u) then raise exception 'Forbidden' using errcode='42501'; end if;
  select r0.* into r from private.gemini_chat_runs r0 join private.durable_jobs j on j.id=r0.id
    where r0.id=p_root and j.actor_id=u and j.workspace_id=p_workspace and j.kind='gemini_chat'
      and j.state='succeeded' and r0.expires_at>clock_timestamp() and r0.objective_stopped_at is null;
  select * into p from private.gemini_sibling_policies where workspace_id=p_workspace and actor_id=u;
  if r.id is null or p.revision is null or not private.gemini_sibling_policy_current(p_workspace,u,r.account_id,
      r.credential_id,r.model_id,p.revision,p.capacity_revision) then
    return jsonb_build_object('root_id',p_root,'workspace_id',p_workspace,'actor_id',u,'revision',null);
  end if;
  return jsonb_build_object('root_id',p_root,'workspace_id',p_workspace,'actor_id',u,'revision',p.revision);
end $$;

create function public.submit_confirmed_gemini_siblings(p_workspace uuid,p_root uuid,p_revision integer,p_children jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid(); r private.gemini_chat_runs%rowtype; p private.gemini_sibling_policies%rowtype;
  g private.gemini_effect_policy%rowtype; item jsonb; payload jsonb; ids uuid[]:='{}';
  hashes text[]:='{}'; digests text[]:='{}'; n integer; sources uuid[]; results jsonb:='[]';
  b private.gemini_sibling_batches%rowtype;
begin
  if u is null or not private.job_actor_allowed(p_workspace,u) or p_revision is null or p_revision<1
    or jsonb_typeof(p_children) is distinct from 'array' or jsonb_array_length(p_children)<>2 then
    raise exception 'Two separately consented siblings required' using errcode='42501'; end if;
  for item in select value from jsonb_array_elements(p_children) loop
    if jsonb_typeof(item) is distinct from 'object' or
      (select count(*) from jsonb_object_keys(item))<>6 or item->'consent' is distinct from 'true'::jsonb
      or coalesce(item->>'id','') !~ '^[0-9a-f-]{36}$'
      or jsonb_typeof(item->'prompt') is distinct from 'string' or octet_length(item->>'prompt') not between 1 and 4000
      or coalesce(item->>'max_output','') !~ '^[0-9]{1,3}$' or (item->>'max_output')::integer not between 1 and 256
      or coalesce(item->>'digest','') !~ '^[a-f0-9]{64}$'
      or jsonb_typeof(item->'sources') is distinct from 'array' or jsonb_array_length(item->'sources')>2 then
      raise exception 'Invalid sibling consent' using errcode='22023'; end if;
    payload:=private.hosted_objective_payload(item->>'prompt');
    if payload is null or payload->>'root' is distinct from p_root::text or payload->>'node' in ('answer','plan')
      or jsonb_typeof(payload->'assignment') is distinct from 'string' then
      raise exception 'Only specialist siblings can be admitted' using errcode='22023'; end if;
    ids:=array_append(ids,(item->>'id')::uuid);
    hashes:=array_append(hashes,private.gemini_sibling_payload_hash((item->>'id')::uuid,item->>'prompt',(item->>'max_output')::integer));
    digests:=array_append(digests,item->>'digest');
  end loop;
  if ids[1]=ids[2] or p_root=any(ids) then raise exception 'Invalid sibling identity' using errcode='22023'; end if;
  for item in select value from jsonb_array_elements(p_children) loop
    if exists(select 1 from jsonb_array_elements_text(item->'sources') x(value) where x.value::uuid=any(ids)) then
      raise exception 'Dependent requests are not siblings' using errcode='22023'; end if;
  end loop;
  select r0.* into r from private.gemini_chat_runs r0 join private.durable_jobs j on j.id=r0.id
    where r0.id=p_root and j.actor_id=u and j.workspace_id=p_workspace and j.kind='gemini_chat'
      and j.state='succeeded' and r0.expires_at>clock_timestamp() and r0.objective_stopped_at is null
      for update of r0 for share of j;
  if not found or private.hosted_objective_payload(r.prompt)->>'intake' not in
      ('bounded-v8','context-v4','structured-v2','context-structured-v2') then
    raise exception 'Versioned retained objective required' using errcode='42501'; end if;
  select * into p from private.gemini_sibling_policies where workspace_id=p_workspace and actor_id=u;
  if not found or p.revision<>p_revision or not private.gemini_sibling_policy_current(p_workspace,u,r.account_id,
    r.credential_id,r.model_id,p.revision,p.capacity_revision) then raise exception 'Sibling policy changed' using errcode='42501'; end if;

  -- Serialize against ordinary submissions using the same advisory locks.
  -- Acquire both ID locks in a deterministic order before the actor lock.
  perform pg_advisory_xact_lock(hashtextextended(id::text,0)) from unnest(ids) id order by id;
  perform pg_advisory_xact_lock(hashtextextended(p_workspace::text||u::text,10));
  select * into b from private.gemini_sibling_batches where root_id=p_root;
  if found then
    if (b.first_id,b.second_id,b.first_hash,b.second_hash,b.first_digest,b.second_digest,b.policy_revision)
      is distinct from (ids[1],ids[2],hashes[1],hashes[2],digests[1],digests[2],p_revision)
      then raise exception 'Sibling consent already consumed' using errcode='23505'; end if;
    -- A repeated identical request can only read the existing pair.
    return jsonb_build_array(private.read_gemini_chat_impl(ids[1],p_workspace),private.read_gemini_chat_impl(ids[2],p_workspace));
  end if;
  if exists(select 1 from private.durable_jobs j where j.id=any(ids) or
       (j.workspace_id=p_workspace and j.actor_id=u and j.kind='gemini_chat' and j.state in ('queued','running'))) then
    raise exception 'Sibling admission requires an idle queue' using errcode='23505'; end if;
  insert into private.gemini_sibling_batches(root_id,workspace_id,actor_id,account_id,credential_id,model_id,
    capacity_revision,policy_revision,first_id,second_id,first_hash,second_hash,first_digest,second_digest,admission_tx)
    values(p_root,p_workspace,u,r.account_id,r.credential_id,r.model_id,p.capacity_revision,p.revision,
      ids[1],ids[2],hashes[1],hashes[2],digests[1],digests[2],txid_current());
  for n in 1..2 loop
    item:=p_children->(n-1);
    select coalesce(array_agg(value::uuid order by ord),'{}'::uuid[]) into sources
      from jsonb_array_elements_text(item->'sources') with ordinality x(value,ord);
    results:=results||jsonb_build_array(public.submit_confirmed_gemini_child(p_root,ids[n],p_workspace,
      item->>'prompt',(item->>'max_output')::integer,sources,digests[n],true));
    update private.gemini_chat_runs set sibling_policy_revision=p.revision,sibling_capacity_revision=p.capacity_revision
      where id=ids[n] and objective_root_id=p_root;
    if not found then raise exception 'Sibling lineage unavailable' using errcode='23505'; end if;
  end loop;
  -- The original child ledger enforces deterministic IDs, released source
  -- receipts and atomic support reservations. Recheck policy after enqueue
  -- locks (account before policy), so an operator revision cannot race commit.
  select * into strict g from private.gemini_effect_policy where singleton for share;
  perform 1 from private.gemini_sibling_policies where workspace_id=p_workspace and actor_id=u for share;
  if g.revision<>p.capacity_revision or not private.gemini_sibling_policy_current(p_workspace,u,r.account_id,
    r.credential_id,r.model_id,p.revision,p.capacity_revision) then
    raise exception 'Sibling policy changed during admission' using errcode='42501'; end if;
  return results;
end $$;

create function private.gemini_sibling_dispatch_current(p_id uuid)
returns boolean language sql volatile security definer set search_path='' as $$
  select case when not exists(select 1 from private.gemini_chat_runs r
    where r.id=p_id and r.sibling_policy_revision is not null)
    then not exists(select 1 from private.gemini_sibling_batches b where p_id in (b.first_id,b.second_id))
    else exists(select 1 from private.gemini_sibling_batches b
      join private.gemini_chat_runs r on r.id=p_id and r.objective_root_id=b.root_id
      join private.objective_dispatches d on d.child=r.id and d.root=b.root_id
      where p_id in (b.first_id,b.second_id)
        and (r.account_id,r.credential_id,r.model_id)=(b.account_id,b.credential_id,b.model_id)
        and (r.sibling_policy_revision,r.sibling_capacity_revision)=(b.policy_revision,b.capacity_revision)
        and (case when p_id=b.first_id then b.first_hash else b.second_hash end)=
          private.gemini_sibling_payload_hash(r.id,r.prompt,r.max_output)
        and (case when p_id=b.first_id then b.first_digest else b.second_digest end)=d.consent_digest
        and private.gemini_sibling_policy_current(b.workspace_id,b.actor_id,b.account_id,b.credential_id,
          b.model_id,b.policy_revision,b.capacity_revision))
  end
$$;

-- Revocation, expiry, changed connection or any change of the independent
-- capacity revision denies a sibling's pre-effect claim even if the operator
-- subsequently turns the general capacity gate off.
create function private.guard_gemini_sibling_claim() returns trigger
language plpgsql security definer set search_path='' as $$
begin
  if new.execution_state='claimed' then
    if not private.gemini_sibling_dispatch_current(new.request_id) then
      raise exception 'Sibling capacity or consent changed' using errcode='42501'; end if;
  end if;
  return new;
end $$;
create trigger gemini_sibling_claim_gate before insert or update of execution_state on public.ai_free_quota_reservations
  for each row execute function private.guard_gemini_sibling_claim();
alter function private.mark_durable_job_effect_impl(uuid,uuid,bigint) rename to mark_job_with_effect_capacity;
revoke all on function private.mark_job_with_effect_capacity(uuid,uuid,bigint) from public,anon,authenticated,service_role;
create function private.mark_durable_job_effect_impl(p_id uuid,p_worker uuid,p_fence bigint)
returns text language plpgsql security definer set search_path='' as $$
declare status text;
begin
  begin
    status:=private.mark_job_with_effect_capacity(p_id,p_worker,p_fence);
    if status='MARKED' and not private.gemini_sibling_dispatch_current(p_id) then
      raise exception 'Sibling effect denied' using errcode='TF602'; end if;
    return status;
  exception when sqlstate 'TF602' then return 'CONTEXT_REVOKED';
  end;
end $$;
create or replace function public.mark_durable_job_effect(p_id uuid,p_worker uuid,p_fence bigint)
returns text language sql security invoker set search_path='' as $$
  select private.mark_durable_job_effect_impl(p_id,p_worker,p_fence)
$$;
revoke all on function private.gemini_two_scope_limits(uuid,text,uuid,uuid),
  private.gemini_sibling_policy_current(uuid,uuid,uuid,uuid,text,integer,integer),
  private.gemini_sibling_payload_hash(uuid,text,integer),
  private.gemini_sibling_enqueue_allowed(uuid,uuid,uuid,text,integer),
  private.gemini_sibling_dispatch_current(uuid),private.guard_gemini_sibling_claim(),
  private.mark_durable_job_effect_impl(uuid,uuid,bigint),
  public.gemini_sibling_policy(uuid,uuid),public.submit_confirmed_gemini_siblings(uuid,uuid,integer,jsonb)
  from public,anon,authenticated,service_role;
grant execute on function private.mark_durable_job_effect_impl(uuid,uuid,bigint) to service_role;
grant execute on function public.gemini_sibling_policy(uuid,uuid),public.submit_confirmed_gemini_siblings(uuid,uuid,integer,jsonb) to authenticated;
commit;
