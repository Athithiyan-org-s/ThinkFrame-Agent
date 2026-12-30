-- Forward-only Gemini BYOK reconciliation of PR #72. Preserve the accepted gateway migration.
-- No real key, hosted login, provider execution or network activation is provisioned.
alter table public.ai_free_accounts
  drop constraint ai_free_accounts_direct_execution_disabled,
  add constraint ai_free_accounts_direct_execution_disabled
    check (provider_id in ('openrouter','gemini') or not enabled),
  add constraint ai_gemini_enabled_account_evidence_check check (
    provider_id<>'gemini' or not enabled or (
      credential_id is not null and free_only_confirmed and no_payment_required
      and paid_overage_disabled and auto_topup_disabled and verified_at is not null
      and expires_at is not null
    )
  );

-- BYOK bindings are private to a user and workspace, including shared workspaces.
create table private.ai_gemini_owner_connections (
  user_id uuid not null references auth.users(id) on delete cascade,
  workspace_id uuid not null references public.workspaces(id) on delete cascade,
  account_id uuid not null unique references public.ai_free_accounts(id),
  credential_id uuid unique references private.ai_provider_vault_bindings(id),
  model_id text not null check (length(model_id) between 8 and 200 and model_id ~ '^models/[a-zA-Z0-9._-]+$'),
  revision integer not null check (revision between 1 and 2147483647),
  updated_at timestamptz not null default clock_timestamp(),
  primary key (user_id,workspace_id)
);
alter table private.ai_gemini_owner_connections enable row level security;
alter table private.ai_gemini_owner_connections force row level security;
revoke all on private.ai_gemini_owner_connections from public,anon,authenticated,service_role;
grant select on private.ai_gemini_owner_connections to service_role;

create function private.ai_gemini_owner_matches(p_account uuid,p_credential uuid,
  p_user uuid,p_workspace uuid,p_model text)
returns boolean language sql stable security invoker set search_path = '' as $$
  select exists(select 1 from private.ai_gemini_owner_connections c
    where c.account_id=p_account and c.credential_id=p_credential
      and c.user_id=p_user and c.workspace_id=p_workspace and c.model_id=p_model)
$$;
revoke all on function private.ai_gemini_owner_matches(uuid,uuid,uuid,uuid,text) from public,anon,authenticated,service_role;
grant execute on function private.ai_gemini_owner_matches(uuid,uuid,uuid,uuid,text) to service_role;

-- Independently attested Google project billing status, not catalog metadata.
-- Only the operator may write this proof. One account per project.
create table private.ai_gemini_project_attestations (
  account_id uuid primary key references public.ai_free_accounts(id),
  credential_id uuid not null unique references private.ai_provider_vault_bindings(id),
  project_number text not null unique check (project_number ~ '^[0-9]{6,20}$'),
  billing_disabled boolean not null default false,
  verified_at timestamptz not null,
  expires_at timestamptz not null,
  check (isfinite(verified_at) and isfinite(expires_at)
    and expires_at>verified_at and expires_at<=verified_at+interval '1 hour')
);
alter table private.ai_gemini_project_attestations enable row level security;
alter table private.ai_gemini_project_attestations force row level security;
revoke all on private.ai_gemini_project_attestations from public,anon,authenticated,service_role;
grant select on private.ai_gemini_project_attestations to service_role;
create function private.guard_ai_gemini_project_attestation()
returns trigger language plpgsql security invoker set search_path = '' as $$
declare
  v_account uuid;
begin
  v_account:=case when tg_op='DELETE' then old.account_id else new.account_id end;
  perform 1 from public.ai_free_accounts where id=v_account and provider_id='gemini' for update;
  if not found then raise exception 'Gemini account required' using errcode='22023'; end if;
  if tg_op='DELETE' then return old; end if;
  if tg_op='UPDATE' and (old.account_id<>new.account_id or old.project_number<>new.project_number) then
    raise exception 'project binding identity cannot change' using errcode='22023';
  end if;
  if not exists(select 1 from private.ai_provider_vault_bindings b
    join public.ai_free_accounts a on a.id=b.account_id
    where b.id=new.credential_id and b.account_id=new.account_id and b.revoked_at is null
      and a.credential_id=b.id and a.credential_verified_at is not null
      and new.verified_at>=a.credential_verified_at) then
    raise exception 'verified Vault binding required' using errcode='22023';
  end if;
  return new;
end;
$$;
revoke all on function private.guard_ai_gemini_project_attestation() from public,anon,authenticated,service_role;
create trigger guard_ai_gemini_project_attestation before insert or update or delete
on private.ai_gemini_project_attestations for each row
execute function private.guard_ai_gemini_project_attestation();

-- Reserve and claim hold the account lock; attestation changes serialize
-- with those operations. No key retrieval privilege is added.
create function private.ai_gemini_billing_expiry(p_account uuid,p_credential uuid,p_now timestamptz)
returns timestamptz language sql stable security invoker set search_path = '' as $$
  select g.expires_at from private.ai_gemini_project_attestations g
  join public.ai_free_accounts a on a.id=g.account_id
  where g.account_id=p_account and g.credential_id=p_credential and g.billing_disabled
    and a.provider_id='gemini' and a.credential_id=p_credential
    and g.verified_at>=a.credential_verified_at and g.verified_at<=p_now and g.expires_at>p_now
$$;
revoke all on function private.ai_gemini_billing_expiry(uuid,uuid,timestamptz) from public,anon,authenticated,service_role;
grant execute on function private.ai_gemini_billing_expiry(uuid,uuid,timestamptz) to service_role;

-- Rotation and revocation remove the corresponding proof transactionally.
create function private.invalidate_ai_gemini_attestation()
returns trigger language plpgsql security invoker set search_path = '' as $$
begin
  if new.revoked_at is not null and old.revoked_at is null then
    delete from private.ai_gemini_project_attestations where credential_id=new.id;
  end if;
  return new;
end;
$$;
revoke all on function private.invalidate_ai_gemini_attestation() from public,anon,authenticated,service_role;
create trigger invalidate_ai_gemini_attestation after update of revoked_at
on private.ai_provider_vault_bindings for each row
execute function private.invalidate_ai_gemini_attestation();

-- Reuse normalized identity rows and the existing ledger foreign keys.
-- Discovery metadata continues to be non-executable and price-unknown.
alter table public.ai_model_registry drop constraint ai_model_registry_evidence_url_check,
  add constraint ai_model_registry_evidence_url_check check (
    evidence_url='https://openrouter.ai/api/v1/models'
    or (evidence_url='https://generativelanguage.googleapis.com/v1beta/models'
      and model_id ~ '^models/[a-zA-Z0-9._-]+$' and not zero_price_candidate
      and catalog_access_class='unknown')
  );
alter table public.ai_model_free_evidence drop constraint ai_model_free_evidence_endpoint_check,
  drop constraint ai_model_free_evidence_evidence_url_check,
  add constraint ai_model_free_evidence_endpoint_check check (
    endpoint='https://openrouter.ai/api/v1/chat/completions'
    or (model_id ~ '^models/[a-zA-Z0-9._-]+$'
      and endpoint='https://generativelanguage.googleapis.com/v1beta/'||model_id||':streamGenerateContent?alt=sse')
  ),
  add constraint ai_model_free_evidence_evidence_url_check check (
    (endpoint='https://openrouter.ai/api/v1/chat/completions' and evidence_url like 'https://openrouter.ai/%' and length(evidence_url)<=1000)
    or (endpoint<>'https://openrouter.ai/api/v1/chat/completions'
      and evidence_url='https://ai.google.dev/gemini-api/docs/pricing')
  );

create or replace function public.store_ai_direct_catalog_snapshot(p_catalog jsonb)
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
  if v_provider='gemini' then
    insert into public.ai_model_registry(snapshot_id,model_id,display_name,input_modalities,
      output_modalities,context_window,catalog_access_class,zero_price_candidate,evidence_url)
    select v_id,records.item->>'providerModelId',records.item->>'displayName',array[]::text[],array[]::text[],
      null,'unknown',false,'https://generativelanguage.googleapis.com/v1beta/models'
    from jsonb_array_elements(p_catalog->'models') as records(item);
  end if;
  return v_id;
end;
$$;
revoke all on function public.store_ai_direct_catalog_snapshot(jsonb) from public,anon,authenticated,service_role;
grant execute on function public.store_ai_direct_catalog_snapshot(jsonb) to service_role;

create or replace function private.read_ai_catalog_vault_credential(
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
    and not exists(select 1 from private.ai_gemini_owner_connections c where c.account_id=a.id)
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

-- Scoped Gemini reservation shares the existing durable ledger.
create function private.reserve_ai_gemini_execution(
  p_request_id uuid,p_account_id uuid,p_credential_id uuid,p_model_id text,
  p_workspace_id uuid,p_user_id uuid
) returns text language plpgsql security invoker set search_path = '' as $$
declare
  a public.ai_free_accounts%rowtype;
  e public.ai_model_free_evidence%rowtype;
  s public.ai_catalog_snapshots%rowtype;
  v_now timestamptz;
  v_expiry timestamptz;
  v_inserted uuid;
begin
  select * into a from public.ai_free_accounts where id=p_account_id for update;
  if not found or a.provider_id<>'gemini' then return 'FREE_PROVIDER_NOT_VERIFIED'; end if;
  if not private.ai_gemini_owner_matches(a.id,p_credential_id,p_user_id,p_workspace_id,p_model_id)
    then return 'FREE_PROVIDER_NOT_VERIFIED'; end if;
  v_now:=clock_timestamp();
  v_expiry:=private.ai_gemini_billing_expiry(a.id,p_credential_id,v_now);
  if v_expiry is null or not a.enabled or not a.free_only_confirmed or not a.no_payment_required
    or not a.paid_overage_disabled or not a.auto_topup_disabled
    or a.verified_at is null or a.verified_at not between v_now-interval '24 hours' and v_now
    or a.expires_at is null or a.expires_at<=v_now
    or a.credential_id is distinct from p_credential_id
    or a.credential_verified_at is null or a.credential_verified_at not between v_now-interval '24 hours' and v_now
    or a.credential_expires_at is null or a.credential_expires_at<=v_now
    or p_model_id is null or p_model_id !~ '^models/[a-zA-Z0-9._-]+$'
    then return 'FREE_PROVIDER_NOT_VERIFIED'; end if;
  if not exists(select 1 from public.workspace_members where workspace_id=p_workspace_id and user_id=p_user_id
    and status='active' and role in ('owner','admin','manager','member')) then return 'FORBIDDEN'; end if;
  select * into s from public.ai_catalog_snapshots where provider_id='gemini'
    order by discovered_at desc limit 1;
  if not found or s.discovered_at not between v_now-interval '15 minutes' and v_now
    or not coalesce(s.direct_catalog->'models' @> jsonb_build_array(jsonb_build_object(
      'providerModelId',p_model_id,'reportedMethods',jsonb_build_array('generateContent'))),false)
    then return 'FREE_PROVIDER_NOT_VERIFIED'; end if;
  select * into e from public.ai_model_free_evidence where account_id=a.id and model_id=p_model_id
    and endpoint='https://generativelanguage.googleapis.com/v1beta/'||p_model_id||':streamGenerateContent?alt=sse'
    and enabled and callable_verified and pricing_zero and terms_approved and data_policy_approved
    and access_class in ('permanent_free','limited_free')
    and verified_at between v_now-interval '24 hours' and v_now and expires_at>v_now for share;
  if not found then return 'FREE_PROVIDER_NOT_VERIFIED'; end if;
  if a.quota_start is null or a.quota_start>v_now or a.quota_end is null or a.quota_end<=v_now
    or a.quota_limit is null or a.quota_used>=a.quota_limit then return 'FREE_CAPACITY_EXHAUSTED'; end if;
  insert into public.ai_free_quota_reservations(request_id,account_id,evidence_id,snapshot_id,model_id,
    workspace_id,user_id,window_start,window_end,credential_id,execution_state,reserved_until,lifecycle_updated_at)
  values(p_request_id,a.id,e.id,s.id,p_model_id,p_workspace_id,p_user_id,a.quota_start,a.quota_end,
    p_credential_id,'reserved',least(v_now+interval '5 minutes',a.quota_end,a.expires_at,a.verified_at+interval '24 hours',
    a.credential_expires_at,a.credential_verified_at+interval '24 hours',e.expires_at,e.verified_at+interval '24 hours',
    s.discovered_at+interval '15 minutes',v_expiry),v_now)
  on conflict(request_id) do nothing returning request_id into v_inserted;
  if v_inserted is null then return 'IDEMPOTENCY_CONFLICT'; end if;
  update public.ai_free_accounts set quota_used=quota_used+1 where id=a.id;
  return 'RESERVED';
end;
$$;
revoke all on function private.reserve_ai_gemini_execution(uuid,uuid,uuid,text,uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function private.reserve_ai_gemini_execution(uuid,uuid,uuid,text,uuid,uuid) to service_role;

-- Charge exactly four scopes in the same transaction as the existing
-- account reservation. Lock account first, then scope rows in stable order;
-- a workspace/user cap is shared across all provider accounts. No refunds,
-- even after cancellation or an ambiguous upstream outcome.
create or replace function public.reserve_ai_scoped_execution(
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
  if not found or a.provider_id not in ('openrouter','gemini') then
    return 'FREE_PROVIDER_NOT_VERIFIED';
  end if;
  if a.provider_id='gemini' and not private.ai_gemini_owner_matches(a.id,p_credential_id,p_user_id,p_workspace_id,p_model_id)
    then return 'FREE_PROVIDER_NOT_VERIFIED'; end if;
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
  if a.provider_id='gemini' then
    v_code:=private.reserve_ai_gemini_execution(p_request_id,p_account_id,p_credential_id,p_model_id,p_workspace_id,p_user_id);
  else
    v_code:=public.reserve_ai_free_execution(p_request_id,p_account_id,p_credential_id,p_model_id,p_workspace_id,p_user_id);
  end if;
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
create or replace function public.claim_ai_scoped_execution(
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
  if not found or a.provider_id not in ('openrouter','gemini') then return 'FREE_PROVIDER_NOT_VERIFIED'; end if;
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

-- Extend the existing lifecycle, without a second ledger.
create or replace function public.transition_ai_free_execution(
  p_request_id uuid, p_account_id uuid, p_credential_id uuid, p_model_id text,
  p_workspace_id uuid, p_user_id uuid, p_action text,
  p_input_tokens bigint default null, p_output_tokens bigint default null,
  p_total_tokens bigint default null, p_cost_status text default 'unknown',
  p_reconciliation_id uuid default null
) returns text
language plpgsql security invoker set search_path = '' as $$
declare
  a public.ai_free_accounts%rowtype;
  r public.ai_free_quota_reservations%rowtype;
  v_now timestamptz;
  v_state text;
  v_complete boolean;
  v_billing_expiry timestamptz;
  v_scope_count integer;
begin
  if p_request_id is null or p_account_id is null or p_credential_id is null or p_model_id is null
    or p_workspace_id is null or p_user_id is null or p_action is null
    or p_action not in ('claim','cancel','expire','settle','reconcile')
    or p_cost_status is null or p_cost_status not in ('unknown','zero_reported')
    or (p_input_tokens is not null and p_input_tokens not between 0 and 9007199254740991)
    or (p_output_tokens is not null and p_output_tokens not between 0 and 9007199254740991)
    or (p_total_tokens is not null and p_total_tokens not between 0 and 9007199254740991)
    or (p_action not in ('settle','reconcile') and (num_nonnulls(p_input_tokens,p_output_tokens,p_total_tokens) <> 0 or p_cost_status <> 'unknown'))
    or (p_reconciliation_id is not null and p_action <> 'reconcile')
    then return 'INVALID_REQUEST'; end if;
  -- Consistent account -> reservation -> evidence lock order with reservation creation.
  select * into a from public.ai_free_accounts where id = p_account_id for update;
  if not found then return 'NOT_FOUND'; end if;
  select * into r from public.ai_free_quota_reservations where request_id = p_request_id for update;
  if not found then return 'NOT_FOUND'; end if;
  if r.account_id is distinct from p_account_id or r.credential_id is distinct from p_credential_id
    or r.model_id is distinct from p_model_id or r.workspace_id is distinct from p_workspace_id
    or r.user_id is distinct from p_user_id then return 'IDEMPOTENCY_CONFLICT'; end if;
  v_now := clock_timestamp();
  v_complete := num_nonnulls(p_input_tokens,p_output_tokens,p_total_tokens) = 3
    and p_total_tokens >= p_input_tokens and p_total_tokens >= p_output_tokens and p_cost_status = 'zero_reported';

  if v_complete and exists(select 1 from private.ai_scoped_quota_charges
    where request_id=p_request_id and token_ceiling<p_total_tokens) then
    v_complete:=false;
  end if;

  if p_action = 'claim' then
    if r.execution_state = 'claimed' then return 'ALREADY_CLAIMED'; end if;
    if r.execution_state <> 'reserved' then return 'INVALID_STATE'; end if;
    if r.reserved_until <= v_now then
      update public.ai_free_quota_reservations set execution_state='expired', lifecycle_updated_at=v_now where request_id=p_request_id;
      return 'EXPIRED';
    end if;
    if not exists (select 1 from public.workspace_members where workspace_id=p_workspace_id and user_id=p_user_id
      and status='active' and role in ('owner','admin','manager','member')) then return 'FORBIDDEN'; end if;
    if not a.enabled or not a.free_only_confirmed or not a.no_payment_required or not a.paid_overage_disabled or not a.auto_topup_disabled
      or a.verified_at is null or a.verified_at > v_now or a.verified_at < v_now-interval '24 hours'
      or a.expires_at is null or a.expires_at <= v_now
      or a.credential_id is distinct from p_credential_id or a.credential_verified_at is null
      or a.credential_verified_at > v_now or a.credential_verified_at < v_now-interval '24 hours'
      or a.credential_expires_at is null or a.credential_expires_at <= v_now
      or a.quota_start is distinct from r.window_start or a.quota_end is distinct from r.window_end
      or a.quota_end <= v_now or a.quota_limit is null or a.quota_used < 1
      then return 'FREE_PROVIDER_NOT_VERIFIED'; end if;
    if a.provider_id='gemini' then
      if not private.ai_gemini_owner_matches(a.id,p_credential_id,p_user_id,p_workspace_id,p_model_id)
        then return 'FREE_PROVIDER_NOT_VERIFIED'; end if;
      v_billing_expiry:=private.ai_gemini_billing_expiry(a.id,p_credential_id,v_now);
      if v_billing_expiry is null then return 'FREE_PROVIDER_NOT_VERIFIED'; end if;
      -- Legacy claim cannot bypass the four scoped quota charges.
      perform 1 from private.ai_scoped_quota_windows q join private.ai_scoped_quota_charges c
        on c.scope_kind=q.scope_kind and c.scope_key=q.scope_key
        and c.window_start=q.window_start and c.window_end=q.window_end
        where c.request_id=p_request_id and (q.scope_kind,q.scope_key) in (
          ('provider',a.provider_id),('model',a.provider_id||':'||r.model_id),
          ('workspace',r.workspace_id::text),('user',r.user_id::text))
        and q.window_start<=v_now and q.window_end>v_now
        and q.requests_used>=1 and q.tokens_reserved>=c.token_ceiling
        order by q.scope_kind,q.scope_key for update of q;
      get diagnostics v_scope_count=row_count;
      if v_scope_count<>4 or (select count(distinct token_ceiling) from private.ai_scoped_quota_charges
        where request_id=p_request_id)<>1 then return 'FREE_PROVIDER_NOT_VERIFIED'; end if;
    elsif a.provider_id<>'openrouter' then return 'FREE_PROVIDER_NOT_VERIFIED';
    end if;
    if not exists (select 1 from public.ai_catalog_snapshots s join public.ai_model_registry m on m.snapshot_id=s.id
      where s.id=r.snapshot_id and s.provider_id=a.provider_id and m.model_id=r.model_id
        and ((a.provider_id='openrouter' and m.zero_price_candidate)
          or (a.provider_id='gemini' and s.direct_catalog->'models' @> jsonb_build_array(
            jsonb_build_object('providerModelId',r.model_id,'reportedMethods',jsonb_build_array('generateContent')))))
        and s.discovered_at between v_now-interval '15 minutes' and v_now
        and s.id=(select id from public.ai_catalog_snapshots where provider_id=a.provider_id order by discovered_at desc limit 1))
      then return 'FREE_PROVIDER_NOT_VERIFIED'; end if;
    perform 1 from public.ai_model_free_evidence where id=r.evidence_id and account_id=a.id and model_id=r.model_id
      and ((a.provider_id='openrouter' and endpoint='https://openrouter.ai/api/v1/chat/completions')
        or (a.provider_id='gemini' and endpoint='https://generativelanguage.googleapis.com/v1beta/'||r.model_id||':streamGenerateContent?alt=sse'))
      and enabled and callable_verified and pricing_zero and terms_approved and data_policy_approved
      and access_class in ('permanent_free','limited_free') and verified_at between v_now-interval '24 hours' and v_now
      and expires_at>v_now for share;
    if not found then return 'FREE_PROVIDER_NOT_VERIFIED'; end if;
    update public.ai_free_quota_reservations set execution_state='claimed', lifecycle_updated_at=v_now,
      claimed_until=least(v_now+interval '30 seconds',r.reserved_until,coalesce(v_billing_expiry,'infinity'::timestamptz)) where request_id=p_request_id;
    return 'CLAIMED';
  end if;

  -- Gemini streams do not report monetary cost. Never infer a zero charge.
  if a.provider_id='gemini' and p_action in ('settle','reconcile') and p_cost_status='zero_reported' then
    return 'INVALID_REQUEST';
  end if;
  if r.execution_state = 'settled' and p_action in ('settle','reconcile') then
    if r.input_tokens is not distinct from p_input_tokens and r.output_tokens is not distinct from p_output_tokens
      and r.total_tokens is not distinct from p_total_tokens and r.cost_status=p_cost_status
      and r.reconciliation_id is not distinct from p_reconciliation_id then return 'ALREADY_SETTLED'; end if;
    return 'IDEMPOTENCY_CONFLICT';
  end if;
  if p_action = 'cancel' then
    if r.execution_state in ('cancelled','ambiguous') then return upper(r.execution_state); end if;
    if r.execution_state = 'reserved' then v_state := 'cancelled';
    elsif r.execution_state = 'claimed' then v_state := 'ambiguous';
    else return 'INVALID_STATE'; end if;
  elsif p_action = 'expire' then
    if r.execution_state in ('expired','ambiguous') then return upper(r.execution_state); end if;
    if r.execution_state = 'reserved' then
      if r.reserved_until > v_now then return 'NOT_DUE'; end if;
      v_state := 'expired';
    elsif r.execution_state = 'claimed' then
      if r.claimed_until is null or r.claimed_until > v_now then return 'NOT_DUE'; end if;
      v_state := 'ambiguous';
    else return 'INVALID_STATE'; end if;
  elsif p_action = 'settle' then
    if r.execution_state = 'ambiguous' then return 'AMBIGUOUS'; end if;
    if r.execution_state <> 'claimed' then return 'INVALID_STATE'; end if;
    v_state := case when v_complete then 'settled' else 'ambiguous' end;
  elsif p_action = 'reconcile' then
    if r.execution_state <> 'ambiguous' then return 'INVALID_STATE'; end if;
    if not v_complete or p_reconciliation_id is null then return 'INVALID_REQUEST'; end if;
    v_state := 'settled';
  else return 'INVALID_REQUEST'; end if;

  update public.ai_free_quota_reservations set execution_state=v_state,lifecycle_updated_at=v_now,
    input_tokens=case when p_action in ('settle','reconcile') then p_input_tokens else input_tokens end,
    output_tokens=case when p_action in ('settle','reconcile') then p_output_tokens else output_tokens end,
    total_tokens=case when p_action in ('settle','reconcile') then p_total_tokens else total_tokens end,
    cost_status=case when p_action in ('settle','reconcile') then p_cost_status else cost_status end,
    reconciliation_id=case when p_action='reconcile' then p_reconciliation_id else reconciliation_id end
    where request_id=p_request_id;
  return upper(v_state);
end;
$$;
revoke all on function public.transition_ai_free_execution(uuid,uuid,uuid,text,uuid,uuid,text,bigint,bigint,bigint,text,uuid) from public,anon,authenticated,service_role;
grant execute on function public.transition_ai_free_execution(uuid,uuid,uuid,text,uuid,uuid,text,bigint,bigint,bigint,text,uuid) to service_role;

-- Keep the legacy reservation path OpenRouter-only.
create or replace function public.reserve_ai_free_request(
  p_request_id uuid, p_account_id uuid, p_model_id text,
  p_workspace_id uuid, p_user_id uuid
)
returns text
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_account public.ai_free_accounts%rowtype;
  v_existing public.ai_free_quota_reservations%rowtype;
  v_evidence uuid;
  v_snapshot uuid;
  v_inserted uuid;
begin
  if p_request_id is null or p_account_id is null or p_workspace_id is null
    or p_user_id is null or p_model_id is null then
    return 'INVALID_REQUEST';
  end if;
  if not exists (
    select 1 from public.workspace_members
    where workspace_id = p_workspace_id and user_id = p_user_id
      and status = 'active' and role in ('owner','admin','manager','member')
  ) then
    return 'FORBIDDEN';
  end if;
  select * into v_account from public.ai_free_accounts
  where id = p_account_id for update;
  if not found or v_account.provider_id<>'openrouter' then return 'FREE_PROVIDER_NOT_VERIFIED'; end if;

  select * into v_existing from public.ai_free_quota_reservations
  where request_id = p_request_id;
  if found then
    if v_existing.account_id = p_account_id and v_existing.model_id = p_model_id
      and v_existing.workspace_id = p_workspace_id and v_existing.user_id = p_user_id then
      return 'ALREADY_RESERVED';
    end if;
    return 'IDEMPOTENCY_CONFLICT';
  end if;

  if not v_account.enabled or not v_account.free_only_confirmed
    or not v_account.no_payment_required or not v_account.paid_overage_disabled
    or not v_account.auto_topup_disabled or v_account.verified_at is null
    or v_account.verified_at > now() or v_account.verified_at < now() - interval '24 hours'
    or v_account.expires_at is null or v_account.expires_at <= now() then
    return 'FREE_PROVIDER_NOT_VERIFIED';
  end if;

  select id into v_snapshot from public.ai_catalog_snapshots
  where provider_id = v_account.provider_id order by discovered_at desc limit 1;
  if not exists (
    select 1 from public.ai_model_registry m
    join public.ai_catalog_snapshots s on s.id = m.snapshot_id
    where m.snapshot_id = v_snapshot and m.model_id = p_model_id
      and m.zero_price_candidate and s.discovered_at <= now()
      and s.discovered_at >= now() - interval '15 minutes'
  ) then
    return 'FREE_PROVIDER_NOT_VERIFIED';
  end if;

  select id into v_evidence from public.ai_model_free_evidence
  where account_id = p_account_id and model_id = p_model_id and enabled
    and callable_verified and pricing_zero and terms_approved and data_policy_approved
    and access_class in ('permanent_free','limited_free')
    and verified_at <= now() and verified_at >= now() - interval '24 hours'
    and expires_at > now() for share;
  if not found then return 'FREE_PROVIDER_NOT_VERIFIED'; end if;

  if v_account.quota_start is null or v_account.quota_start > now()
    or v_account.quota_end is null or v_account.quota_end <= now()
    or v_account.quota_limit is null or v_account.quota_used >= v_account.quota_limit then
    return 'FREE_CAPACITY_EXHAUSTED';
  end if;

  insert into public.ai_free_quota_reservations(
    request_id, account_id, evidence_id, snapshot_id, model_id,
    workspace_id, user_id, window_start, window_end
  ) values (
    p_request_id, p_account_id, v_evidence, v_snapshot, p_model_id,
    p_workspace_id, p_user_id, v_account.quota_start, v_account.quota_end
  ) on conflict (request_id) do nothing returning request_id into v_inserted;
  if v_inserted is null then return 'IDEMPOTENCY_CONFLICT'; end if;
  update public.ai_free_accounts set quota_used = quota_used + 1 where id = p_account_id;
  return 'RESERVED';
end;
$$;
revoke all on function public.reserve_ai_free_request(uuid,uuid,text,uuid,uuid) from public, anon, authenticated, service_role;
grant execute on function public.reserve_ai_free_request(uuid,uuid,text,uuid,uuid) to service_role;



-- Gemini health uses the same credential-bound revision and review latches.
-- This does not enable provider probes or execution; Groq/DeepSeek remain
-- outside the trusted inference health store until their policies exist.
alter table public.ai_provider_account_health
  drop constraint ai_provider_account_health_provider_id_check,
  add constraint ai_provider_account_health_provider_id_check
    check (provider_id in ('openrouter','gemini'));


-- Private runtime credential boundary. Separate from the catalog reader.
-- No LOGIN, memberships, DSN, account enablement or hosted grants are seeded.
do $$
begin
  if not exists(select 1 from pg_catalog.pg_roles where rolname='thinkframe_runtime_reader') then
    create role thinkframe_runtime_reader nologin noinherit nosuperuser nocreatedb nocreaterole noreplication nobypassrls;
  elsif exists(select 1 from pg_catalog.pg_roles where rolname='thinkframe_runtime_reader'
    and (rolcanlogin or rolsuper or rolcreatedb or rolcreaterole or rolreplication or rolbypassrls)) then
    raise exception 'unsafe existing runtime reader role';
  end if;
end;
$$;
grant usage on schema private to thinkframe_runtime_reader;

-- One successful scoped claim and one credential release in the same
-- transaction. The dedicated SQL identity is trusted, not a browser actor.
-- The existing claim function independently checks membership, quota windows,
-- current model evidence, account terms and Gemini billing attestation.
-- A second claim, unavailable key, stale health or changed binding cannot
-- release a key. The returned lease is not permission for live inference.
create function private.claim_ai_gemini_vault_credential(
  p_request_id uuid,p_account_id uuid,p_credential_id uuid,p_model_id text,
  p_workspace_id uuid,p_user_id uuid,p_token_ceiling bigint
) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  a public.ai_free_accounts%rowtype;
  h public.ai_provider_account_health%rowtype;
  v_key text;
  v_code text;
  v_now timestamptz;
  v_until timestamptz;
begin
  if not pg_catalog.pg_has_role(session_user,'thinkframe_runtime_reader','member')
    or p_request_id is null or p_account_id is null or p_credential_id is null
    or p_model_id is null or length(p_model_id)>200 or p_model_id !~ '^models/[a-zA-Z0-9._-]+$'
    or p_workspace_id is null or p_user_id is null
    or p_token_ceiling is null or p_token_ceiling not between 1 and 1000000 then
    return null;
  end if;
  -- Same account lock as rotation, billing-proof changes and scoped claims.
  select * into a from public.ai_free_accounts where id=p_account_id for update;
  if not found or a.provider_id<>'gemini' or a.credential_id is distinct from p_credential_id
    or not private.ai_gemini_owner_matches(p_account_id,p_credential_id,p_user_id,p_workspace_id,p_model_id) then
    return null;
  end if;
  select * into h from public.ai_provider_account_health where account_id=a.id for share;
  if not found then return null; end if;
  v_now:=clock_timestamp();
  if h.provider_id<>'gemini' or h.credential_id is distinct from p_credential_id
    or not h.last_successful or h.failures<>0 or h.circuit_until is not null
    or h.rate_limit_until is not null or h.rate_limit_unknown or h.review_reason is not null
    or h.observed_at not between v_now-interval '30 seconds' and v_now then
    return null;
  end if;
  v_code:=public.claim_ai_scoped_execution(p_request_id,p_account_id,p_credential_id,p_model_id,
    p_workspace_id,p_user_id,p_token_ceiling);
  if v_code is distinct from 'CLAIMED' then return null; end if;

  -- Fetch the key only after a successful new claim. A missing key or
  -- elapsed lease aborts the transaction instead of returning a partial grant.
  v_key:=private.read_ai_vault_credential(p_account_id,p_credential_id,'gemini');
  select least(r.claimed_until,h.observed_at+interval '30 seconds') into v_until
    from public.ai_free_quota_reservations r where r.request_id=p_request_id
      and r.execution_state='claimed' and r.claimed_until is not null;
  if v_key is null or v_until is null or v_until<=clock_timestamp()+interval '1 second' then
    raise exception 'credential lease unavailable' using errcode='40001';
  end if;
  insert into public.audit_events(event_type,metadata) values
    ('ai.runtime_credential_claimed',jsonb_build_object('requestId',p_request_id,
      'accountId',p_account_id,'credentialId',p_credential_id,'providerId','gemini'));
  if v_until<=clock_timestamp()+interval '1 second' then
    raise exception 'credential lease unavailable' using errcode='40001';
  end if;
  return jsonb_build_object('request_id',p_request_id,'account_id',p_account_id,
    'credential_id',p_credential_id,'provider_id','gemini','model_id',p_model_id,
    'workspace_id',p_workspace_id,'user_id',p_user_id,'token_ceiling',p_token_ceiling,
    'claimed_until',v_until,'secret',v_key);
end;
$$;
revoke all on function private.claim_ai_gemini_vault_credential(uuid,uuid,uuid,text,uuid,uuid,bigint)
  from public,anon,authenticated,service_role,thinkframe_catalog_reader,thinkframe_runtime_reader;
grant execute on function private.claim_ai_gemini_vault_credential(uuid,uuid,uuid,text,uuid,uuid,bigint)
  to thinkframe_runtime_reader;


-- The BYOK writer has one private capability, not a Vault read grant.
do $$
begin
  if not exists(select 1 from pg_catalog.pg_roles where rolname='thinkframe_byok_writer') then
    create role thinkframe_byok_writer nologin noinherit nosuperuser nocreatedb nocreaterole noreplication nobypassrls;
  elsif exists(select 1 from pg_catalog.pg_roles where rolname='thinkframe_byok_writer'
    and (rolcanlogin or rolsuper or rolcreatedb or rolcreaterole or rolreplication or rolbypassrls)) then
    raise exception 'unsafe existing BYOK role';
  end if;
end;
$$;
grant usage on schema private to thinkframe_byok_writer;

-- Remove only the old value from this owned binding; retain audit identity.
create function private.retire_ai_gemini_owner_secret(p_account uuid,p_credential uuid)
returns void language plpgsql security invoker set search_path = '' as $$
declare
  v_secret uuid;
begin
  if p_credential is null then return; end if;
  select vault_secret_id into v_secret from private.ai_provider_vault_bindings
    where id=p_credential and account_id=p_account;
  if not found then raise exception 'connection binding unavailable' using errcode='22023'; end if;
  perform private.revoke_ai_vault_credential(p_account,p_credential);
  update public.ai_model_free_evidence set enabled=false where account_id=p_account;
  delete from vault.secrets where id=v_secret;
end;
$$;
revoke all on function private.retire_ai_gemini_owner_secret(uuid,uuid) from public,anon,authenticated,service_role,thinkframe_byok_writer;

create function private.cleanup_ai_gemini_owner_connection()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  perform 1 from public.ai_free_accounts where id=old.account_id for update;
  perform private.retire_ai_gemini_owner_secret(old.account_id,old.credential_id);
  return old;
end;
$$;
revoke all on function private.cleanup_ai_gemini_owner_connection() from public,anon,authenticated,service_role,thinkframe_byok_writer;
create trigger cleanup_ai_gemini_owner_connection before delete on private.ai_gemini_owner_connections
for each row execute function private.cleanup_ai_gemini_owner_connection();

-- The private core first verifies the caller bearer against Supabase Auth.
-- p_user is that server-derived identity. No user id or destination is taken
-- from the key-entry form. SQL independently enforces active membership.
-- An optimistic revision prevents stale browser writes. A stored credential
-- is pending verification, never an inference grant.
create function private.manage_ai_gemini_owner_connection(
  p_user uuid,p_workspace uuid,p_action text,p_revision integer,p_model text,p_key text
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  c private.ai_gemini_owner_connections%rowtype;
  a public.ai_free_accounts%rowtype;
  v_account uuid;
  v_secret uuid;
  v_binding uuid;
  v_revision integer:=0;
  v_state text:='disconnected';
  v_now timestamptz;
  v_verified_until timestamptz;
begin
  if not pg_catalog.pg_has_role(session_user,'thinkframe_byok_writer','member') then return null; end if;
  if p_user is null or p_workspace is null or p_action is null or p_action not in ('get','save','disconnect')
    or (p_action='get' and (p_revision is not null or p_model is not null or p_key is not null))
    or (p_action='disconnect' and (p_revision is null or p_revision<0 or p_model is not null or p_key is not null))
    or (p_action='save' and (p_revision is null or p_revision<0 or p_model is null or length(p_model)>200
      or p_model !~ '^models/[a-zA-Z0-9._-]+$' or p_key is null or length(p_key) not between 16 and 4096
      or p_key !~ '^[!-~]+$')) then
    raise exception 'invalid connection request' using errcode='22023';
  end if;
  if not exists(select 1 from auth.users where id=p_user and email_confirmed_at is not null
      and coalesce(is_anonymous,false)=false)
    or not exists(select 1 from public.workspace_members where workspace_id=p_workspace
      and user_id=p_user and status='active' and role in ('owner','admin','manager','member')) then
    return null;
  end if;
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_user::text||':'||p_workspace::text,6062026));
  select * into c from private.ai_gemini_owner_connections where user_id=p_user and workspace_id=p_workspace;
  if found then
    v_revision:=c.revision;
    select * into a from public.ai_free_accounts where id=c.account_id for update;
    if not found or a.provider_id<>'gemini' then raise exception 'connection unavailable' using errcode='22023'; end if;
  end if;
  -- Recheck membership after waiting for the account lock.
  if not exists(select 1 from public.workspace_members where workspace_id=p_workspace
      and user_id=p_user and status='active' and role in ('owner','admin','manager','member')) then return null; end if;
  v_now:=clock_timestamp();
  if p_action<>'get' and v_revision<>p_revision then
    raise exception 'connection revision changed' using errcode='P0002';
  end if;
  if p_action='save' then
    if v_revision>0 and c.updated_at>v_now-interval '5 seconds' then
      raise exception 'connection write cooldown' using errcode='P0003';
    end if;
    if v_revision=0 then
      insert into public.ai_free_accounts(provider_id) values('gemini') returning id into v_account;
    else
      v_account:=c.account_id;
      perform private.retire_ai_gemini_owner_secret(v_account,c.credential_id);
    end if;
    v_secret:=vault.create_secret(p_key);
    v_binding:=private.bind_ai_vault_credential(v_account,v_secret);
    insert into private.ai_gemini_owner_connections(user_id,workspace_id,account_id,credential_id,model_id,revision,updated_at)
      values(p_user,p_workspace,v_account,v_binding,p_model,v_revision+1,clock_timestamp())
    on conflict(user_id,workspace_id) do update set credential_id=excluded.credential_id,
      model_id=excluded.model_id,revision=excluded.revision,updated_at=excluded.updated_at;
  elsif p_action='disconnect' and v_revision>0 and c.credential_id is not null then
    perform private.retire_ai_gemini_owner_secret(c.account_id,c.credential_id);
    update private.ai_gemini_owner_connections set credential_id=null,revision=revision+1,updated_at=clock_timestamp()
      where user_id=p_user and workspace_id=p_workspace;
  end if;
  select * into c from private.ai_gemini_owner_connections where user_id=p_user and workspace_id=p_workspace;
  if not found then
    return jsonb_build_object('state','disconnected','revision',0,'model_id',null,
      'updated_at',null,'verified_until',null,'inference_enabled',false);
  end if;
  select * into a from public.ai_free_accounts where id=c.account_id;
  if c.credential_id is not null and exists(select 1 from private.ai_provider_vault_bindings b
      join vault.secrets v on v.id=b.vault_secret_id where b.id=c.credential_id
      and b.account_id=c.account_id and b.revoked_at is null) then
    v_state:='pending_verification';
    if a.credential_id=c.credential_id and a.credential_verified_at is not null then
      if a.credential_expires_at>clock_timestamp()
        and a.credential_verified_at between clock_timestamp()-interval '24 hours' and clock_timestamp() then
        v_state:='credential_verified';
        v_verified_until:=a.credential_expires_at;
      else
        v_state:='verification_expired';
      end if;
    end if;
  end if;
  return jsonb_build_object('state',v_state,'revision',c.revision,'model_id',c.model_id,
    'updated_at',c.updated_at,'verified_until',v_verified_until,'inference_enabled',false);
end;
$$;
revoke all on function private.manage_ai_gemini_owner_connection(uuid,uuid,text,integer,text,text)
  from public,anon,authenticated,service_role,thinkframe_catalog_reader,thinkframe_runtime_reader,thinkframe_byok_writer;
grant execute on function private.manage_ai_gemini_owner_connection(uuid,uuid,text,integer,text,text)
  to thinkframe_byok_writer;
