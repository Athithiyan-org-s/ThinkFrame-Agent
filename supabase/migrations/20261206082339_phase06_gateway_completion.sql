-- Candidate: additive Phase 06 control plane. No inference authorization.
-- Materialize with Supabase CLI on disposable CI before merging.
create schema if not exists vault;
create extension if not exists supabase_vault with schema vault;

-- Direct-provider account references support catalog discovery only. The
-- existing execution ledger is OpenRouter-specific; direct accounts remain
-- disabled until independently verified provider-specific execution gates exist.
alter table public.ai_free_accounts
  drop constraint ai_free_accounts_provider_id_check,
  add constraint ai_free_accounts_provider_id_check
    check (provider_id in ('openrouter','gemini','groq','deepseek')),
  add constraint ai_free_accounts_direct_execution_disabled
    check (provider_id='openrouter' or not enabled);

-- Keys stay encrypted inside Vault. These rows contain opaque references only.
create table private.ai_provider_vault_bindings (
  id uuid primary key default gen_random_uuid(),
  account_id uuid not null references public.ai_free_accounts(id),
  vault_secret_id uuid not null unique,
  created_at timestamptz not null default clock_timestamp(),
  revoked_at timestamptz,
  check (revoked_at is null or revoked_at >= created_at)
);
create unique index ai_provider_vault_active_idx
  on private.ai_provider_vault_bindings(account_id) where revoked_at is null;
alter table private.ai_provider_vault_bindings enable row level security;
alter table private.ai_provider_vault_bindings force row level security;
revoke all on private.ai_provider_vault_bindings from public,anon,authenticated,service_role;

-- Operator SQL only. Vault IDs come from the approved encrypted secret store,
-- not request bodies. Rotation invalidates old account-level evidence.
create function private.bind_ai_vault_credential(p_account_id uuid, p_vault_secret_id uuid)
returns uuid
language plpgsql security invoker set search_path = '' as $$
declare
  v_id uuid;
begin
  perform 1 from public.ai_free_accounts where id=p_account_id for update;
  if not found or p_vault_secret_id is null
    or not exists(select 1 from vault.secrets where id=p_vault_secret_id) then
    raise exception 'credential binding unavailable' using errcode='22023';
  end if;
  update private.ai_provider_vault_bindings set revoked_at=clock_timestamp()
    where account_id=p_account_id and revoked_at is null;
  insert into private.ai_provider_vault_bindings(account_id,vault_secret_id)
    values(p_account_id,p_vault_secret_id) returning id into v_id;
  update public.ai_free_accounts set enabled=false, free_only_confirmed=false,
    no_payment_required=false, paid_overage_disabled=false, auto_topup_disabled=false,
    verified_at=null, expires_at=null, credential_id=null,
    credential_verified_at=null, credential_expires_at=null where id=p_account_id;
  insert into public.audit_events(event_type,metadata) values
    ('ai.credential_bound',jsonb_build_object('accountId',p_account_id,'credentialId',v_id));
  return v_id;
end;
$$;
revoke all on function private.bind_ai_vault_credential(uuid,uuid) from public,anon,authenticated,service_role;

-- Trusted operator records the result of independent verification. This does
-- not set free-only evidence, enable an account or authorize inference.
create function private.verify_ai_vault_credential(p_account_id uuid,p_credential_id uuid,
  p_verified_at timestamptz,p_expires_at timestamptz)
returns boolean
language plpgsql security invoker set search_path = '' as $$
declare
  v_now timestamptz;
begin
  perform 1 from public.ai_free_accounts where id=p_account_id for update;
  if not found then return false; end if;
  v_now := clock_timestamp();
  if p_verified_at is null or p_expires_at is null
    or not isfinite(p_verified_at) or not isfinite(p_expires_at)
    or p_verified_at < v_now-interval '24 hours' or p_verified_at > v_now
    or p_expires_at <= v_now or p_expires_at > p_verified_at+interval '24 hours'
    or not exists(select 1 from private.ai_provider_vault_bindings b join vault.secrets v on v.id=b.vault_secret_id
      where b.account_id=p_account_id and b.id=p_credential_id and b.revoked_at is null
        and p_verified_at>=b.created_at) then return false; end if;
  update public.ai_free_accounts set credential_id=p_credential_id,
    credential_verified_at=p_verified_at, credential_expires_at=p_expires_at where id=p_account_id;
  insert into public.audit_events(event_type,metadata) values
    ('ai.credential_verified',jsonb_build_object('accountId',p_account_id,'credentialId',p_credential_id));
  return true;
end;
$$;
revoke all on function private.verify_ai_vault_credential(uuid,uuid,timestamptz,timestamptz) from public,anon,authenticated,service_role;

create function private.revoke_ai_vault_credential(p_account_id uuid,p_credential_id uuid)
returns boolean
language plpgsql security invoker set search_path = '' as $$
begin
  perform 1 from public.ai_free_accounts where id=p_account_id for update;
  if not found then return false; end if;
  update private.ai_provider_vault_bindings set revoked_at=clock_timestamp()
    where id=p_credential_id and account_id=p_account_id and revoked_at is null;
  if not found then return false; end if;
  update public.ai_free_accounts set enabled=false, free_only_confirmed=false,
    no_payment_required=false, paid_overage_disabled=false, auto_topup_disabled=false,
    verified_at=null, expires_at=null, credential_id=null,
    credential_verified_at=null, credential_expires_at=null where id=p_account_id;
  insert into public.audit_events(event_type,metadata) values
    ('ai.credential_revoked',jsonb_build_object('accountId',p_account_id,'credentialId',p_credential_id));
  return true;
end;
$$;
revoke all on function private.revoke_ai_vault_credential(uuid,uuid) from public,anon,authenticated,service_role;

-- Only direct privileged SQL can call this function. No public wrapper or
-- grant to the Data API roles is introduced. A separate broker is a release gate.
create function private.read_ai_vault_credential(p_account_id uuid,p_credential_id uuid,p_provider_id text)
returns text
language sql stable security invoker set search_path = '' as $$
  select v.decrypted_secret
  from private.ai_provider_vault_bindings b
  join public.ai_free_accounts a on a.id=b.account_id
  join vault.decrypted_secrets v on v.id=b.vault_secret_id
  where b.id=p_credential_id and b.account_id=p_account_id and b.revoked_at is null
    and a.provider_id=p_provider_id and a.credential_id=b.id
    and a.enabled and a.free_only_confirmed and a.no_payment_required
    and a.paid_overage_disabled and a.auto_topup_disabled
    and a.verified_at between statement_timestamp()-interval '24 hours' and statement_timestamp()
    and a.expires_at>statement_timestamp()
    and a.credential_verified_at between statement_timestamp()-interval '24 hours' and statement_timestamp()
    and a.credential_expires_at>statement_timestamp()
    and length(v.decrypted_secret) between 1 and 4096
    and v.decrypted_secret ~ '^[!-~]+$'
$$;
revoke all on function private.read_ai_vault_credential(uuid,uuid,text) from public,anon,authenticated,service_role;

-- Extend existing snapshots for metadata-only direct-provider catalogs.
-- Existing normalized OpenRouter records and eligibility RPCs stay unchanged.
alter table public.ai_catalog_snapshots
  drop constraint ai_catalog_snapshots_provider_id_check,
  add column direct_catalog jsonb,
  add constraint ai_catalog_snapshots_provider_id_check check (provider_id in ('openrouter','gemini','groq','deepseek')),
  add constraint ai_catalog_direct_shape check (
    (provider_id='openrouter' and direct_catalog is null)
    or (provider_id in ('gemini','groq','deepseek') and direct_catalog is not null
      and jsonb_typeof(direct_catalog)='object'
      and direct_catalog->>'providerId'=provider_id
      and direct_catalog->'verifiedHostedFree'='0'::jsonb
      and direct_catalog->'zeroPriceCandidates'='0'::jsonb
      and jsonb_typeof(direct_catalog->'models')='array')
  );

create function public.store_ai_direct_catalog_snapshot(p_catalog jsonb)
returns uuid
language plpgsql security invoker set search_path = '' as $$
declare
  v_provider text;
  v_discovered timestamptz;
  v_id uuid;
  v_count integer;
  m jsonb;
  v_model text;
  v_seen text[] := array[]::text[];
  v_field text;
  v_method jsonb;
begin
  if jsonb_typeof(p_catalog) is distinct from 'object'
    or octet_length(p_catalog::text)>8388608 then
    raise exception 'invalid direct catalog' using errcode='22023';
  end if;
  if (select count(*) from jsonb_object_keys(p_catalog))<>6
    or not (p_catalog ?& array['providerId','discoveredAt','totalDiscovered','zeroPriceCandidates','verifiedHostedFree','models'])
    or jsonb_typeof(p_catalog->'providerId') is distinct from 'string'
    or jsonb_typeof(p_catalog->'discoveredAt') is distinct from 'string'
    or jsonb_typeof(p_catalog->'totalDiscovered') is distinct from 'number'
    or p_catalog->'zeroPriceCandidates' is distinct from '0'::jsonb
    or p_catalog->'verifiedHostedFree' is distinct from '0'::jsonb
    or jsonb_typeof(p_catalog->'models') is distinct from 'array' then
    raise exception 'invalid direct catalog' using errcode='22023';
  end if;
  v_provider := p_catalog->>'providerId';
  if v_provider not in ('gemini','groq','deepseek') or (p_catalog->>'discoveredAt') !~ '(Z|[+-][0-9]{2}:[0-9]{2})$' then
    raise exception 'invalid direct catalog' using errcode='22023';
  end if;
  v_discovered := (p_catalog->>'discoveredAt')::timestamptz;
  v_count := jsonb_array_length(p_catalog->'models');
  if not isfinite(v_discovered) or v_discovered not between clock_timestamp()-interval '15 minutes' and clock_timestamp()
    or v_count>2000 or p_catalog->'totalDiscovered' is distinct from to_jsonb(v_count) then
    raise exception 'invalid direct catalog bounds' using errcode='22023';
  end if;
  for m in select value from jsonb_array_elements(p_catalog->'models') loop
    if jsonb_typeof(m) is distinct from 'object' then
      raise exception 'invalid direct model' using errcode='22023';
    end if;
    if (select count(*) from jsonb_object_keys(m))<>17
      or not (m ?& array['providerId','providerModelId','displayName','discoveredAt','evidenceUrl',
        'inputModalities','outputModalities','reportedMethods','contextWindow','inputTokenLimit','outputTokenLimit',
        'accessClass','verificationStatus','commercialUse','paymentMethodRequired','freeEligible','catalogZeroPriceCandidate'])
      or m->>'providerId' is distinct from v_provider
      or m->>'discoveredAt' is distinct from p_catalog->>'discoveredAt'
      or m->'freeEligible' is distinct from 'false'::jsonb
      or m->'catalogZeroPriceCandidate' is distinct from 'false'::jsonb
      or m->>'accessClass' is distinct from 'unknown'
      or m->>'verificationStatus' is distinct from 'unknown'
      or m->>'commercialUse' is distinct from 'unknown'
      or m->>'paymentMethodRequired' is distinct from 'unknown'
      or m->'inputModalities' is distinct from '[]'::jsonb
      or m->'outputModalities' is distinct from '[]'::jsonb
      or jsonb_typeof(m->'providerModelId') is distinct from 'string'
      or jsonb_typeof(m->'displayName') is distinct from 'string'
      or length(m->>'displayName')>200 or length(trim(m->>'displayName'))<1
      or jsonb_typeof(m->'reportedMethods') is distinct from 'array' then
      raise exception 'invalid direct model' using errcode='22023';
    end if;
    v_model := m->>'providerModelId';
    if length(v_model) not between 1 and 200 or v_model ~ '://'
      or v_model=any(v_seen) or jsonb_array_length(m->'reportedMethods')>32 then
      raise exception 'invalid direct model identity' using errcode='22023';
    end if;
    v_seen := array_append(v_seen,v_model);
    if (v_provider='gemini' and (v_model !~ '^models/[a-zA-Z0-9._-]+$'
      or m->>'evidenceUrl' is distinct from 'https://generativelanguage.googleapis.com/v1beta/models'
      or m->'contextWindow' is distinct from 'null'::jsonb))
      or (v_provider='groq' and (v_model !~ '^[a-zA-Z0-9._:/-]+$'
      or m->>'evidenceUrl' is distinct from 'https://api.groq.com/openai/v1/models'
      or m->'inputTokenLimit' is distinct from 'null'::jsonb
      or m->'reportedMethods' is distinct from '[]'::jsonb))
      or (v_provider='deepseek' and (v_model !~ '^[a-zA-Z0-9._-]+$'
      or m->>'evidenceUrl' is distinct from 'https://api.deepseek.com/models'
      or m->'inputTokenLimit' is distinct from 'null'::jsonb
      or m->'reportedMethods' is distinct from '[]'::jsonb)) then
      raise exception 'invalid direct provider metadata' using errcode='22023';
    end if;
    foreach v_field in array array['contextWindow','inputTokenLimit','outputTokenLimit'] loop
      if m->v_field is distinct from 'null'::jsonb then
        if jsonb_typeof(m->v_field) is distinct from 'number' or (m->>v_field) !~ '^[0-9]+$' then
          raise exception 'invalid direct model limit' using errcode='22023';
        end if;
        if (m->>v_field)::numeric not between 1 and 9007199254740991 then
          raise exception 'invalid direct model limit' using errcode='22023';
        end if;
      end if;
    end loop;
    for v_method in select value from jsonb_array_elements(m->'reportedMethods') loop
      if jsonb_typeof(v_method) is distinct from 'string' or length(v_method #>> '{}') not between 1 and 80 then
        raise exception 'invalid direct methods' using errcode='22023';
      end if;
    end loop;
  end loop;
  perform pg_advisory_xact_lock(case v_provider when 'gemini' then 6062027 when 'groq' then 6062028 else 6062029 end);
  if exists(select 1 from public.ai_catalog_snapshots where provider_id=v_provider
    and stored_at>clock_timestamp()-interval '5 minutes') then
    raise exception 'direct catalog refresh cooldown' using errcode='PT429';
  end if;
  insert into public.ai_catalog_snapshots(provider_id,discovered_at,direct_catalog)
    values(v_provider,v_discovered,p_catalog) returning id into v_id;
  return v_id;
end;
$$;
revoke all on function public.store_ai_direct_catalog_snapshot(jsonb) from public,anon,authenticated,service_role;
grant execute on function public.store_ai_direct_catalog_snapshot(jsonb) to service_role;

create function public.read_ai_direct_catalog_snapshot(p_provider_id text)
returns jsonb
language sql stable security invoker set search_path = '' as $$
  select case when discovered_at between statement_timestamp()-interval '15 minutes' and statement_timestamp()
    then direct_catalog else null end
  from public.ai_catalog_snapshots
  where provider_id=p_provider_id and provider_id in ('gemini','groq','deepseek')
  order by discovered_at desc limit 1
$$;
revoke all on function public.read_ai_direct_catalog_snapshot(text) from public,anon,authenticated,service_role;
grant execute on function public.read_ai_direct_catalog_snapshot(text) to service_role;

-- Scoped read reporting is owned by the later caller-authorized usage migration.
-- The unaccepted service-role aggregate is not installed on this branch.

-- Narrow database role for the private core's metadata-only credential reader.
-- A separate operator-provisioned login can inherit this role; no login,
-- password, hosted grant, or decrypted Vault table access is provisioned here.
do $$
begin
  if not exists(select 1 from pg_catalog.pg_roles where rolname='thinkframe_catalog_reader') then
    create role thinkframe_catalog_reader nologin noinherit nosuperuser nocreatedb nocreaterole noreplication nobypassrls;
  elsif exists(select 1 from pg_catalog.pg_roles where rolname='thinkframe_catalog_reader'
    and (rolcanlogin or rolsuper or rolcreatedb or rolcreaterole or rolreplication or rolbypassrls)) then
    raise exception 'unsafe existing catalog reader role';
  end if;
end;
$$;
grant usage on schema private to thinkframe_catalog_reader;

-- SECURITY DEFINER is deliberately private: the group cannot select Vault
-- tables, and only this exact current, operator-verified binding can be read.
-- This is a dedicated DB service identity, not a browser/auth.uid identity.
create function private.read_ai_catalog_vault_credential(
  p_account_id uuid,p_credential_id uuid,p_provider_id text
) returns text
language plpgsql security definer set search_path = '' as $$
declare
  v_key text;
begin
  if not pg_catalog.pg_has_role(session_user,'thinkframe_catalog_reader','member')
    or p_provider_id not in ('gemini','deepseek') or p_account_id is null or p_credential_id is null then
    return null;
  end if;
  select v.decrypted_secret into v_key
  from private.ai_provider_vault_bindings b
  join public.ai_free_accounts a on a.id=b.account_id
  join vault.decrypted_secrets v on v.id=b.vault_secret_id
  where b.id=p_credential_id and b.account_id=p_account_id and b.revoked_at is null
    and a.provider_id=p_provider_id and a.credential_id=b.id
    and a.credential_verified_at between statement_timestamp()-interval '24 hours' and statement_timestamp()
    and a.credential_expires_at>statement_timestamp()
    and length(v.decrypted_secret) between 1 and 4096 and v.decrypted_secret ~ '^[!-~]+$';
  if v_key is not null then
    insert into public.audit_events(event_type,metadata)
      values ('ai.catalog_credential_read',jsonb_build_object('accountId',p_account_id,'credentialId',p_credential_id,'providerId',p_provider_id));
  end if;
  return v_key;
end;
$$;
revoke all on function private.read_ai_catalog_vault_credential(uuid,uuid,text)
  from public,anon,authenticated,service_role,thinkframe_catalog_reader;
grant execute on function private.read_ai_catalog_vault_credential(uuid,uuid,text) to thinkframe_catalog_reader;

-- A bounded recovery operation reuses the existing ledger transition and
-- account->reservation locking. It never refunds quota or dispatches again.
create function public.expire_due_ai_free_executions(p_limit integer)
returns jsonb
language plpgsql security invoker set search_path = '' as $$
declare
  r public.ai_free_quota_reservations%rowtype;
  v_code text;
  v_expired integer := 0;
  v_ambiguous integer := 0;
  v_skipped integer := 0;
begin
  if p_limit is null or p_limit not between 1 and 100 then
    raise exception 'invalid recovery batch' using errcode='22023';
  end if;
  -- Select the oldest due batch, then acquire accounts in consistent order.
  -- A concurrent worker may have transitioned a row; the lifecycle RPC
  -- rechecks state and deadline under the account/reservation locks.
  for r in select * from (
    select * from public.ai_free_quota_reservations
    where (execution_state='reserved' and reserved_until<=clock_timestamp())
      or (execution_state='claimed' and claimed_until<=clock_timestamp())
    order by coalesce(claimed_until,reserved_until),request_id limit p_limit
  ) due order by account_id,request_id
  loop
    v_code := public.transition_ai_free_execution(r.request_id,r.account_id,r.credential_id,
      r.model_id,r.workspace_id,r.user_id,'expire');
    if v_code='EXPIRED' then v_expired:=v_expired+1;
    elsif v_code='AMBIGUOUS' then v_ambiguous:=v_ambiguous+1;
    else v_skipped:=v_skipped+1; end if;
  end loop;
  return jsonb_build_object('expired',v_expired,'ambiguous',v_ambiguous,'skipped',v_skipped,'replayed',0);
end;
$$;
revoke all on function public.expire_due_ai_free_executions(integer) from public,anon,authenticated,service_role;
grant execute on function public.expire_due_ai_free_executions(integer) to service_role;

-- Fail-closed scoped quota path. This is bookkeeping only, never a live
-- execution grant. Existing rehearsal RPCs are retained for compatibility.
-- Operators, not workspace users, configure the current limits. No defaults
-- or provider entitlements are seeded. Account caps remain authoritative.
create table private.ai_scoped_quota_windows (
  scope_kind text not null check (scope_kind in ('provider','model','workspace','user')),
  scope_key text not null check (length(scope_key) between 1 and 240),
  window_start timestamptz not null,
  window_end timestamptz not null,
  request_limit integer not null check (request_limit between 1 and 1000000),
  token_limit bigint not null check (token_limit between 1 and 9007199254740991),
  requests_used integer not null default 0 check (requests_used>=0),
  tokens_reserved bigint not null default 0 check (tokens_reserved>=0),
  primary key (scope_kind,scope_key),
  check (isfinite(window_start) and isfinite(window_end) and window_end>window_start
    and window_end<=window_start+interval '24 hours'),
  check (requests_used<=request_limit and tokens_reserved<=token_limit),
  check (
    (scope_kind='provider' and scope_key in ('openrouter','gemini','groq','deepseek'))
    or (scope_kind='model' and scope_key ~ '^(openrouter|gemini|groq|deepseek):[a-zA-Z0-9._:/-]+$'
      and scope_key !~ '://')
    or (scope_kind in ('workspace','user') and scope_key ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$')
  )
);
create table private.ai_scoped_quota_charges (
  request_id uuid not null references public.ai_free_quota_reservations(request_id) on delete cascade,
  scope_kind text not null check (scope_kind in ('provider','model','workspace','user')),
  scope_key text not null,
  window_start timestamptz not null,
  window_end timestamptz not null,
  token_ceiling bigint not null check (token_ceiling between 1 and 1000000),
  primary key (request_id,scope_kind)
);
alter table private.ai_scoped_quota_windows enable row level security;
alter table private.ai_scoped_quota_windows force row level security;
alter table private.ai_scoped_quota_charges enable row level security;
alter table private.ai_scoped_quota_charges force row level security;
revoke all on private.ai_scoped_quota_windows,private.ai_scoped_quota_charges
  from public,anon,authenticated,service_role;
grant usage on schema private to service_role;
grant select on private.ai_scoped_quota_windows,private.ai_scoped_quota_charges to service_role;
grant update(requests_used,tokens_reserved) on private.ai_scoped_quota_windows to service_role;
grant insert on private.ai_scoped_quota_charges to service_role;

-- Charge exactly four scopes in the same transaction as the existing
-- account reservation. Lock account first, then scope rows in stable order;
-- a workspace/user cap is shared across all provider accounts. No refunds,
-- even after cancellation or an ambiguous upstream outcome.
create function public.reserve_ai_scoped_execution(
  p_request_id uuid,p_account_id uuid,p_credential_id uuid,p_model_id text,
  p_workspace_id uuid,p_user_id uuid,p_token_ceiling bigint
) returns text
language plpgsql security invoker set search_path = '' as $$
declare
  a public.ai_free_accounts%rowtype;
  r public.ai_free_quota_reservations%rowtype;
  w private.ai_scoped_quota_windows%rowtype;
  v_now timestamptz;
  v_count integer := 0;
  v_end timestamptz := 'infinity'::timestamptz;
  v_code text;
begin
  if p_request_id is null or p_account_id is null or p_credential_id is null
    or p_model_id is null or length(p_model_id) not between 1 and 200
    or p_model_id !~ '^[a-zA-Z0-9._:/-]+$' or p_model_id ~ '://'
    or p_workspace_id is null or p_user_id is null
    or p_token_ceiling is null or p_token_ceiling not between 1 and 1000000 then
    return 'INVALID_REQUEST';
  end if;
  if not exists(select 1 from public.workspace_members where workspace_id=p_workspace_id
    and user_id=p_user_id and status='active' and role in ('owner','admin','manager','member')) then
    return 'FORBIDDEN';
  end if;
  select * into a from public.ai_free_accounts where id=p_account_id for update;
  if not found or a.provider_id<>'openrouter' then
    return 'FREE_PROVIDER_NOT_VERIFIED';
  end if;
  select * into r from public.ai_free_quota_reservations where request_id=p_request_id;
  if found then
    if r.account_id=p_account_id and r.credential_id=p_credential_id and r.model_id=p_model_id
      and r.workspace_id=p_workspace_id and r.user_id=p_user_id
      and (select count(*) from private.ai_scoped_quota_charges where request_id=p_request_id
        and token_ceiling=p_token_ceiling)=4 then return 'ALREADY_RESERVED'; end if;
    return 'IDEMPOTENCY_CONFLICT';
  end if;
  -- Retain row locks until transaction commit; a concurrent policy change
  -- cannot silently authorize more capacity during this reservation.
  for w in select * from private.ai_scoped_quota_windows q
    where (q.scope_kind,q.scope_key) in (
      ('provider',a.provider_id),('model',a.provider_id||':'||p_model_id),
      ('workspace',p_workspace_id::text),('user',p_user_id::text))
    order by q.scope_kind,q.scope_key for update
  loop
    v_now := clock_timestamp();
    if w.window_start>v_now or w.window_end<=v_now then return 'SCOPED_QUOTA_NOT_CONFIGURED'; end if;
    if w.requests_used>=w.request_limit or p_token_ceiling>w.token_limit-w.tokens_reserved then
      return 'FREE_CAPACITY_EXHAUSTED';
    end if;
    v_count:=v_count+1;
    v_end:=least(v_end,w.window_end);
  end loop;
  if v_count<>4 or v_end<=clock_timestamp() then return 'SCOPED_QUOTA_NOT_CONFIGURED'; end if;
  v_code := public.reserve_ai_free_execution(p_request_id,p_account_id,p_credential_id,p_model_id,p_workspace_id,p_user_id);
  if v_code='ALREADY_RESERVED' then return 'IDEMPOTENCY_CONFLICT'; end if;
  if v_code<>'RESERVED' then return v_code; end if;
  -- If a scope expired while the account RPC ran, abort the whole transaction.
  if v_end<=clock_timestamp() then raise exception 'scoped quota window elapsed' using errcode='40001'; end if;
  update public.ai_free_quota_reservations set reserved_until=least(reserved_until,v_end)
    where request_id=p_request_id;
  update private.ai_scoped_quota_windows q set requests_used=q.requests_used+1,
    tokens_reserved=q.tokens_reserved+p_token_ceiling
    where (q.scope_kind,q.scope_key) in (
      ('provider',a.provider_id),('model',a.provider_id||':'||p_model_id),
      ('workspace',p_workspace_id::text),('user',p_user_id::text));
  insert into private.ai_scoped_quota_charges(request_id,scope_kind,scope_key,window_start,window_end,token_ceiling)
    select p_request_id,q.scope_kind,q.scope_key,q.window_start,q.window_end,p_token_ceiling
    from private.ai_scoped_quota_windows q where (q.scope_kind,q.scope_key) in (
      ('provider',a.provider_id),('model',a.provider_id||':'||p_model_id),
      ('workspace',p_workspace_id::text),('user',p_user_id::text));
  return 'RESERVED';
end;
$$;
revoke all on function public.reserve_ai_scoped_execution(uuid,uuid,uuid,text,uuid,uuid,bigint)
  from public,anon,authenticated,service_role;
grant execute on function public.reserve_ai_scoped_execution(uuid,uuid,uuid,text,uuid,uuid,bigint) to service_role;

-- Scoped claim cannot adopt legacy reservations, change token ceilings, or
-- claim after a limit window was replaced. The original claim rechecks
-- membership, credentials, account terms, model evidence and expiry.
create function public.claim_ai_scoped_execution(
  p_request_id uuid,p_account_id uuid,p_credential_id uuid,p_model_id text,
  p_workspace_id uuid,p_user_id uuid,p_token_ceiling bigint
) returns text
language plpgsql security invoker set search_path = '' as $$
declare
  a public.ai_free_accounts%rowtype;
  r public.ai_free_quota_reservations%rowtype;
  v_count integer;
begin
  if p_request_id is null or p_account_id is null or p_credential_id is null
    or p_model_id is null or p_workspace_id is null or p_user_id is null
    or p_token_ceiling is null or p_token_ceiling not between 1 and 1000000 then
    return 'INVALID_REQUEST';
  end if;
  if not exists(select 1 from public.workspace_members where workspace_id=p_workspace_id
    and user_id=p_user_id and status='active' and role in ('owner','admin','manager','member')) then
    return 'FORBIDDEN';
  end if;
  select * into a from public.ai_free_accounts where id=p_account_id for update;
  if not found or a.provider_id<>'openrouter' then return 'FREE_PROVIDER_NOT_VERIFIED'; end if;
  select * into r from public.ai_free_quota_reservations where request_id=p_request_id for update;
  if not found then return 'NOT_FOUND'; end if;
  if r.account_id is distinct from p_account_id or r.credential_id is distinct from p_credential_id
    or r.model_id is distinct from p_model_id or r.workspace_id is distinct from p_workspace_id
    or r.user_id is distinct from p_user_id then return 'IDEMPOTENCY_CONFLICT'; end if;
  -- Match and lock the original four windows before handing off to the
  -- lifecycle RPC; a cap reset or changed scope must never renew an old grant.
  perform 1 from private.ai_scoped_quota_windows q join private.ai_scoped_quota_charges c
    on c.scope_kind=q.scope_kind and c.scope_key=q.scope_key
    and c.window_start=q.window_start and c.window_end=q.window_end
    where c.request_id=p_request_id and c.token_ceiling=p_token_ceiling
    and (q.scope_kind,q.scope_key) in (
      ('provider',a.provider_id),('model',a.provider_id||':'||p_model_id),
      ('workspace',p_workspace_id::text),('user',p_user_id::text))
    and q.window_start<=clock_timestamp() and q.window_end>clock_timestamp()
    and q.requests_used>=1 and q.tokens_reserved>=p_token_ceiling
    order by q.scope_kind,q.scope_key for update of q;
  get diagnostics v_count = row_count;
  if v_count<>4 then return 'SCOPED_QUOTA_NOT_CONFIGURED'; end if;
  return public.transition_ai_free_execution(p_request_id,p_account_id,p_credential_id,p_model_id,
    p_workspace_id,p_user_id,'claim');
end;
$$;
revoke all on function public.claim_ai_scoped_execution(uuid,uuid,uuid,text,uuid,uuid,bigint)
  from public,anon,authenticated,service_role;
grant execute on function public.claim_ai_scoped_execution(uuid,uuid,uuid,text,uuid,uuid,bigint) to service_role;
