begin;

-- Credential verification is distinct from Google project free-tier evidence.
-- The saved key is released only to the private Python core through a short,
-- revision-bound claim. No browser, Next.js BFF or client role can read it.
alter table private.ai_gemini_owner_connections
  add column verification_claim_id uuid,
  add column verification_claim_expires_at timestamptz,
  add column verification_last_attempt_at timestamptz,
  add column verification_last_outcome text,
  add column verification_response_digest text,
  add constraint ai_gemini_owner_verification_claim_pair check (
    (verification_claim_id is null) = (verification_claim_expires_at is null)
  ),
  add constraint ai_gemini_owner_verification_outcome check (
    verification_last_outcome is null or verification_last_outcome in (
      'verified','credential_rejected','model_unavailable','rate_limited','provider_unavailable'
    )
  ),
  add constraint ai_gemini_owner_verification_digest check (
    verification_response_digest is null or verification_response_digest ~ '^[0-9a-f]{64}$'
  );

create function private.reset_ai_gemini_owner_verification_claim()
returns trigger language plpgsql security invoker set search_path = '' as $$
begin
  if (old.credential_id,old.revision) is distinct from (new.credential_id,new.revision) then
    new.verification_claim_id:=null;
    new.verification_claim_expires_at:=null;
    new.verification_last_attempt_at:=null;
    new.verification_last_outcome:=null;
    new.verification_response_digest:=null;
  end if;
  return new;
end;
$$;
revoke all on function private.reset_ai_gemini_owner_verification_claim()
  from public,anon,authenticated,service_role,thinkframe_byok_writer;
create trigger reset_ai_gemini_owner_verification_claim
before update of credential_id,revision on private.ai_gemini_owner_connections
for each row execute function private.reset_ai_gemini_owner_verification_claim();

-- A bounded one-use verification claim is not a runtime credential claim.
-- It does not reserve quota, create free-tier evidence or authorize inference.
create function private.claim_ai_gemini_owner_verification(
  p_user uuid,p_workspace uuid,p_revision integer
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  c private.ai_gemini_owner_connections%rowtype;
  a public.ai_free_accounts%rowtype;
  v_secret text;
  v_claim uuid;
  v_now timestamptz;
begin
  if not pg_catalog.pg_has_role(session_user,'thinkframe_byok_writer','member')
    or p_user is null or p_workspace is null or p_revision is null or p_revision<1 then
    return null;
  end if;
  if not exists(select 1 from auth.users where id=p_user
      and email_confirmed_at is not null and coalesce(is_anonymous,false)=false)
    or not exists(select 1 from public.workspace_members where workspace_id=p_workspace
      and user_id=p_user and status='active'
      and role in ('owner','admin','manager','member')) then
    return null;
  end if;

  perform pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended(p_user::text||':'||p_workspace::text,6062026)
  );
  select * into c from private.ai_gemini_owner_connections
    where user_id=p_user and workspace_id=p_workspace for update;
  if not found or c.revision<>p_revision or c.credential_id is null then
    return null;
  end if;
  select * into a from public.ai_free_accounts where id=c.account_id for update;
  if not found or a.provider_id<>'gemini'
    or (a.credential_id is not null and a.credential_id is distinct from c.credential_id) then
    return null;
  end if;
  -- Recheck membership after the account lock.
  if not exists(select 1 from public.workspace_members where workspace_id=p_workspace
      and user_id=p_user and status='active'
      and role in ('owner','admin','manager','member')) then
    return null;
  end if;

  v_now:=clock_timestamp();
  if c.verification_claim_expires_at>v_now
    or c.verification_last_attempt_at>v_now-interval '10 seconds' then
    raise exception 'credential verification cooldown' using errcode='P0003';
  end if;
  select v.decrypted_secret into v_secret
    from private.ai_provider_vault_bindings b
    join vault.decrypted_secrets v on v.id=b.vault_secret_id
    where b.id=c.credential_id and b.account_id=c.account_id
      and b.revoked_at is null
      and length(v.decrypted_secret) between 16 and 4096
      and v.decrypted_secret ~ '^[!-~]+$';
  if v_secret is null then
    raise exception 'credential unavailable' using errcode='22023';
  end if;

  v_claim:=gen_random_uuid();
  update private.ai_gemini_owner_connections set
    verification_claim_id=v_claim,
    verification_claim_expires_at=v_now+interval '45 seconds',
    verification_last_attempt_at=v_now,
    verification_last_outcome=null,
    verification_response_digest=null
  where user_id=p_user and workspace_id=p_workspace
    and revision=p_revision and credential_id=c.credential_id;
  if not found then return null; end if;

  return jsonb_build_object(
    'claim_id',v_claim,
    'account_id',c.account_id,
    'credential_id',c.credential_id,
    'user_id',p_user,
    'workspace_id',p_workspace,
    'model_id',c.model_id,
    'revision',c.revision,
    'claimed_until',v_now+interval '45 seconds',
    'secret',v_secret
  );
end;
$$;
revoke all on function private.claim_ai_gemini_owner_verification(uuid,uuid,integer)
  from public,anon,authenticated,service_role,thinkframe_catalog_reader,thinkframe_runtime_reader;
grant execute on function private.claim_ai_gemini_owner_verification(uuid,uuid,integer)
  to thinkframe_byok_writer;

-- Only the matching, unexpired claim can complete. Successful model-list
-- verification records a short credential proof; all free-tier and billing
-- evidence remains separate and live inference remains disabled.
create function private.complete_ai_gemini_owner_verification(
  p_user uuid,p_workspace uuid,p_revision integer,p_claim_id uuid,
  p_outcome text,p_response_digest text
) returns boolean language plpgsql security definer set search_path = '' as $$
declare
  c private.ai_gemini_owner_connections%rowtype;
  a public.ai_free_accounts%rowtype;
  v_now timestamptz;
begin
  if not pg_catalog.pg_has_role(session_user,'thinkframe_byok_writer','member')
    or p_user is null or p_workspace is null or p_revision is null or p_revision<1
    or p_claim_id is null or p_outcome is null
    or p_outcome not in ('verified','credential_rejected','model_unavailable','rate_limited','provider_unavailable')
    or p_response_digest is null or p_response_digest !~ '^[0-9a-f]{64}$' then
    return false;
  end if;
  perform pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended(p_user::text||':'||p_workspace::text,6062026)
  );
  select * into c from private.ai_gemini_owner_connections
    where user_id=p_user and workspace_id=p_workspace for update;
  if not found or c.revision<>p_revision or c.credential_id is null
    or c.verification_claim_id is distinct from p_claim_id
    or c.verification_claim_expires_at is null
    or c.verification_claim_expires_at<=clock_timestamp() then
    return false;
  end if;
  select * into a from public.ai_free_accounts where id=c.account_id for update;
  if not found or a.provider_id<>'gemini'
    or (a.credential_id is not null and a.credential_id is distinct from c.credential_id)
    or not exists(select 1 from private.ai_provider_vault_bindings b
      join vault.secrets s on s.id=b.vault_secret_id
      where b.id=c.credential_id and b.account_id=c.account_id and b.revoked_at is null) then
    return false;
  end if;
  if not exists(select 1 from auth.users where id=p_user
      and email_confirmed_at is not null and coalesce(is_anonymous,false)=false)
    or not exists(select 1 from public.workspace_members where workspace_id=p_workspace
      and user_id=p_user and status='active'
      and role in ('owner','admin','manager','member')) then
    return false;
  end if;

  v_now:=clock_timestamp();
  if p_outcome='verified' then
    update public.ai_free_accounts set credential_id=c.credential_id,
      credential_verified_at=v_now,
      credential_expires_at=v_now+interval '24 hours'
    where id=c.account_id and provider_id='gemini';
    if not found then return false; end if;
    insert into public.audit_events(event_type,metadata) values
      ('ai.credential_verified',jsonb_build_object(
        'accountId',c.account_id,'credentialId',c.credential_id,
        'modelId',c.model_id,'connectionRevision',c.revision,
        'responseDigest',p_response_digest,'verificationKind','models_list'
      ));
  else
    insert into public.audit_events(event_type,metadata) values
      ('ai.credential_verification_failed',jsonb_build_object(
        'accountId',c.account_id,'credentialId',c.credential_id,
        'modelId',c.model_id,'connectionRevision',c.revision,
        'outcome',p_outcome,'responseDigest',p_response_digest
      ));
  end if;
  update private.ai_gemini_owner_connections set
    verification_claim_id=null,
    verification_claim_expires_at=null,
    verification_last_outcome=p_outcome,
    verification_response_digest=p_response_digest
  where user_id=p_user and workspace_id=p_workspace
    and revision=p_revision and verification_claim_id=p_claim_id;
  return found;
end;
$$;
revoke all on function private.complete_ai_gemini_owner_verification(uuid,uuid,integer,uuid,text,text)
  from public,anon,authenticated,service_role,thinkframe_catalog_reader,thinkframe_runtime_reader;
grant execute on function private.complete_ai_gemini_owner_verification(uuid,uuid,integer,uuid,text,text)
  to thinkframe_byok_writer;

comment on function private.claim_ai_gemini_owner_verification(uuid,uuid,integer) is
  'Private one-use claim for the Python core to validate a saved Gemini key against the fixed Models API. The returned secret is never browser-visible and does not grant inference.';
comment on function private.complete_ai_gemini_owner_verification(uuid,uuid,integer,uuid,text,text) is
  'Fenced completion of Gemini key/model-list verification. This records credential validity only; free-tier eligibility, billing proof and inference authorization are separate.';

commit;
