-- Additive candidate: preserve the existing registry, grants and atomic reservation RPC.
-- No hosted evidence, credentials or inference is provisioned by this migration.

alter table public.ai_free_accounts
  add column credential_id uuid,
  add column credential_verified_at timestamptz,
  add column credential_expires_at timestamptz,
  add constraint ai_free_account_credential_binding check (
    num_nonnulls(credential_id, credential_verified_at, credential_expires_at) = 0
    or (num_nonnulls(credential_id, credential_verified_at, credential_expires_at) = 3
        and credential_expires_at > credential_verified_at)
  );
create unique index ai_free_account_credential_idx on public.ai_free_accounts(credential_id)
  where credential_id is not null;

alter table public.ai_free_quota_reservations
  add column credential_id uuid,
  add column execution_state text not null default 'legacy_reserved',
  add column reserved_until timestamptz,
  add column claimed_until timestamptz,
  add column lifecycle_updated_at timestamptz,
  add column input_tokens bigint,
  add column output_tokens bigint,
  add column total_tokens bigint,
  add column cost_status text not null default 'unknown',
  add column reconciliation_id uuid,
  add constraint ai_free_execution_state check (execution_state in (
    'legacy_reserved','reserved','claimed','cancelled','expired','ambiguous','settled'
  )),
  add constraint ai_free_execution_binding check (
    (execution_state = 'legacy_reserved' and credential_id is null and reserved_until is null)
    or (execution_state <> 'legacy_reserved' and credential_id is not null and reserved_until is not null
        and lifecycle_updated_at is not null and reserved_until <= window_end)
  ),
  add constraint ai_free_execution_usage check (
    (input_tokens is null or input_tokens between 0 and 9007199254740991)
    and (output_tokens is null or output_tokens between 0 and 9007199254740991)
    and (total_tokens is null or total_tokens between 0 and 9007199254740991)
    and cost_status in ('unknown','zero_reported')
    and (execution_state <> 'settled' or (num_nonnulls(input_tokens, output_tokens, total_tokens) = 3
      and total_tokens >= input_tokens and total_tokens >= output_tokens and cost_status = 'zero_reported'))
  );
create index ai_free_execution_recovery_idx on public.ai_free_quota_reservations(execution_state,reserved_until,claimed_until)
  where execution_state in ('reserved','claimed','ambiguous');
-- Legacy rows remain non-claimable. No authenticated/anon access is added.
grant update(credential_id,execution_state,reserved_until,claimed_until,lifecycle_updated_at,
  input_tokens,output_tokens,total_tokens,cost_status,reconciliation_id)
  on public.ai_free_quota_reservations to service_role;

create function public.reserve_ai_free_execution(
  p_request_id uuid, p_account_id uuid, p_credential_id uuid, p_model_id text,
  p_workspace_id uuid, p_user_id uuid
) returns text
language plpgsql security invoker set search_path = '' as $$
declare
  a public.ai_free_accounts%rowtype;
  r public.ai_free_quota_reservations%rowtype;
  v_code text;
  v_now timestamptz;
begin
  if p_request_id is null or p_account_id is null or p_credential_id is null or p_model_id is null
    or p_workspace_id is null or p_user_id is null then return 'INVALID_REQUEST'; end if;
  if not exists (select 1 from public.workspace_members where workspace_id = p_workspace_id
    and user_id = p_user_id and status = 'active' and role in ('owner','admin','manager','member'))
    then return 'FORBIDDEN'; end if;
  select * into a from public.ai_free_accounts where id = p_account_id for update;
  if not found then return 'FREE_PROVIDER_NOT_VERIFIED'; end if;
  v_now := clock_timestamp();
  select * into r from public.ai_free_quota_reservations where request_id = p_request_id;
  if found then
    if r.account_id = p_account_id and r.credential_id = p_credential_id and r.model_id = p_model_id
      and r.workspace_id = p_workspace_id and r.user_id = p_user_id then return 'ALREADY_RESERVED'; end if;
    return 'IDEMPOTENCY_CONFLICT';
  end if;
  if a.credential_id is distinct from p_credential_id or a.credential_verified_at is null
    or a.credential_verified_at > v_now or a.credential_verified_at < v_now - interval '24 hours'
    or a.credential_expires_at is null or a.credential_expires_at <= v_now
    then return 'FREE_PROVIDER_NOT_VERIFIED'; end if;
  -- Preserve the original SQL account lock, membership, evidence, snapshot and quota checks.
  v_code := public.reserve_ai_free_request(p_request_id,p_account_id,p_model_id,p_workspace_id,p_user_id);
  if v_code <> 'RESERVED' then return v_code; end if;
  update public.ai_free_quota_reservations q set credential_id = p_credential_id,
    execution_state = 'reserved', lifecycle_updated_at = v_now,
    reserved_until = least(v_now + interval '5 minutes', q.window_end, a.expires_at,
      a.verified_at + interval '24 hours', a.credential_expires_at, a.credential_verified_at + interval '24 hours',
      e.expires_at, e.verified_at + interval '24 hours', s.discovered_at + interval '15 minutes')
  from public.ai_model_free_evidence e, public.ai_catalog_snapshots s
  where q.request_id = p_request_id and e.id = q.evidence_id and s.id = q.snapshot_id;
  if not found then raise exception 'reservation binding failed'; end if;
  return 'RESERVED';
end;
$$;
revoke all on function public.reserve_ai_free_execution(uuid,uuid,uuid,text,uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function public.reserve_ai_free_execution(uuid,uuid,uuid,text,uuid,uuid) to service_role;

-- State transitions are service-only, bound to the original reservation. Claiming
-- is bookkeeping, not permission to call an inference provider. No cap refunds.
create function public.transition_ai_free_execution(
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
    if not exists (select 1 from public.ai_catalog_snapshots s join public.ai_model_registry m on m.snapshot_id=s.id
      where s.id=r.snapshot_id and s.provider_id=a.provider_id and m.model_id=r.model_id and m.zero_price_candidate
        and s.discovered_at between v_now-interval '15 minutes' and v_now
        and s.id=(select id from public.ai_catalog_snapshots where provider_id=a.provider_id order by discovered_at desc limit 1))
      then return 'FREE_PROVIDER_NOT_VERIFIED'; end if;
    perform 1 from public.ai_model_free_evidence where id=r.evidence_id and account_id=a.id and model_id=r.model_id
      and enabled and callable_verified and pricing_zero and terms_approved and data_policy_approved
      and access_class in ('permanent_free','limited_free') and verified_at between v_now-interval '24 hours' and v_now
      and expires_at>v_now for share;
    if not found then return 'FREE_PROVIDER_NOT_VERIFIED'; end if;
    update public.ai_free_quota_reservations set execution_state='claimed', lifecycle_updated_at=v_now,
      claimed_until=least(v_now+interval '30 seconds',r.reserved_until) where request_id=p_request_id;
    return 'CLAIMED';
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
