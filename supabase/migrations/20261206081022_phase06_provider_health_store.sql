-- Draft migration; create its timestamped migration via the local CLI in CI.
-- Only existing OpenRouter account records are eligible for health storage.
-- No secrets, account evidence, provider calls or execution grants are created.
create table public.ai_provider_account_health (
  account_id uuid primary key references public.ai_free_accounts(id),
  provider_id text not null check (provider_id = 'openrouter'),
  credential_id uuid not null,
  revision bigint not null check (revision between 1 and 9007199254740991),
  observed_at timestamptz not null check (isfinite(observed_at)),
  last_successful boolean not null,
  failures integer not null check (failures between 0 and 7),
  circuit_until timestamptz check (isfinite(circuit_until)),
  rate_limit_until timestamptz check (isfinite(rate_limit_until)),
  rate_limit_unknown boolean not null,
  review_reason text check (review_reason in ('credential','cost')),
  check ((failures = 0) = (circuit_until is null)),
  check (not last_successful or (
    failures = 0 and circuit_until is null and rate_limit_until is null
    and not rate_limit_unknown and review_reason is null
  ))
);

alter table public.ai_provider_account_health enable row level security;
alter table public.ai_provider_account_health force row level security;
revoke all on public.ai_provider_account_health from public,anon,authenticated,service_role;
grant select,insert,update on public.ai_provider_account_health to service_role;

-- Defence in depth for trusted direct writes as well as the invoker RPC.
-- Review latches cannot be cleared by this slice, even by a reviewed snapshot:
-- a separately authorized and audited recovery operation is still required.
create function private.guard_ai_provider_account_health()
returns trigger
language plpgsql security invoker set search_path = '' as $$
declare
  a public.ai_free_accounts%rowtype;
  v_now timestamptz;
begin
  select * into a from public.ai_free_accounts where id=new.account_id for share;
  if not found or a.provider_id is distinct from new.provider_id
    or a.credential_id is distinct from new.credential_id
    or a.credential_id is null then
    raise exception 'health account binding invalid' using errcode='22023';
  end if;
  v_now := clock_timestamp();
  if new.observed_at is null or not isfinite(new.observed_at)
    or new.observed_at < v_now - interval '30 seconds' or new.observed_at > v_now then
    raise exception 'health observation stale' using errcode='22023';
  end if;
  if tg_op = 'INSERT' then
    if new.revision is distinct from 1::bigint then
      raise exception 'health initial revision invalid' using errcode='22023';
    end if;
  else
    if new.account_id is distinct from old.account_id
      or new.provider_id is distinct from old.provider_id
      or new.revision is distinct from old.revision+1
      or new.observed_at <= old.observed_at then
      raise exception 'health revision invalid' using errcode='22023';
    end if;
    if (old.review_reason='cost' and new.review_reason is distinct from 'cost')
      or (old.review_reason='credential' and new.review_reason is null)
      or (old.rate_limit_unknown and not new.rate_limit_unknown) then
      raise exception 'health review required' using errcode='22023';
    end if;
    if new.last_successful then
      if old.circuit_until > new.observed_at or old.rate_limit_until > new.observed_at then
        raise exception 'health recovery blocked' using errcode='22023';
      end if;
    elsif new.failures < old.failures
      or (old.circuit_until is not null and (new.circuit_until is null or new.circuit_until < old.circuit_until))
      or (old.rate_limit_until is not null and (new.rate_limit_until is null or new.rate_limit_until < old.rate_limit_until)) then
      raise exception 'health cooldown cannot shorten' using errcode='22023';
    end if;
  end if;
  return new;
end;
$$;
revoke all on function private.guard_ai_provider_account_health() from public,anon,authenticated,service_role;
create trigger guard_ai_provider_account_health
before insert or update on public.ai_provider_account_health
for each row execute function private.guard_ai_provider_account_health();

-- Read includes the old credential reference after rotation. The planner
-- refuses healthy observations that do not match the currently bound credential.
create function public.read_ai_account_health(p_account_id uuid, p_provider_id text)
returns jsonb
language sql stable security invoker set search_path = '' as $$
  select to_jsonb(h) from public.ai_provider_account_health h
  where h.account_id=p_account_id and h.provider_id=p_provider_id
$$;
revoke all on function public.read_ai_account_health(uuid,text) from public,anon,authenticated,service_role;
grant execute on function public.read_ai_account_health(uuid,text) to service_role;

create function public.compare_and_swap_ai_account_health(
  p_account_id uuid, p_expected_revision bigint, p_snapshot jsonb
) returns text
language plpgsql security invoker set search_path = '' as $$
declare
  a public.ai_free_accounts%rowtype;
  proposed public.ai_provider_account_health%rowtype;
  v_revision bigint;
begin
  if p_account_id is null or p_expected_revision is null
    or p_expected_revision not between 0 and 9007199254740990
    or jsonb_typeof(p_snapshot) is distinct from 'object' then
    raise exception 'invalid health snapshot' using errcode='22023';
  end if;
  if (select count(*) from jsonb_object_keys(p_snapshot)) <> 11
    or not (p_snapshot ?& array['account_id','provider_id','credential_id','revision',
      'observed_at','last_successful','failures','circuit_until','rate_limit_until',
      'rate_limit_unknown','review_reason'])
    or jsonb_typeof(p_snapshot->'account_id') is distinct from 'string'
    or jsonb_typeof(p_snapshot->'provider_id') is distinct from 'string'
    or jsonb_typeof(p_snapshot->'credential_id') is distinct from 'string'
    or jsonb_typeof(p_snapshot->'observed_at') is distinct from 'string'
    or jsonb_typeof(p_snapshot->'last_successful') is distinct from 'boolean'
    or jsonb_typeof(p_snapshot->'rate_limit_unknown') is distinct from 'boolean'
    or jsonb_typeof(p_snapshot->'revision') is distinct from 'number'
    or (p_snapshot->>'revision') !~ '^[0-9]+$'
    or jsonb_typeof(p_snapshot->'failures') is distinct from 'number'
    or (p_snapshot->>'failures') !~ '^[0-9]+$'
    or jsonb_typeof(p_snapshot->'circuit_until') not in ('null','string')
    or jsonb_typeof(p_snapshot->'rate_limit_until') not in ('null','string')
    or jsonb_typeof(p_snapshot->'review_reason') not in ('null','string') then
    raise exception 'invalid health snapshot' using errcode='22023';
  end if;
  -- Require explicit timezone offsets for every supplied observation/reset.
  if (p_snapshot->>'observed_at') !~ '(Z|[+-][0-9]{2}:[0-9]{2})$'
    or (p_snapshot->>'circuit_until' is not null and (p_snapshot->>'circuit_until') !~ '(Z|[+-][0-9]{2}:[0-9]{2})$')
    or (p_snapshot->>'rate_limit_until' is not null and (p_snapshot->>'rate_limit_until') !~ '(Z|[+-][0-9]{2}:[0-9]{2})$') then
    raise exception 'invalid health timestamp' using errcode='22023';
  end if;
  proposed := jsonb_populate_record(null::public.ai_provider_account_health,p_snapshot);
  if proposed.account_id is distinct from p_account_id
    or proposed.revision is distinct from p_expected_revision+1 then
    raise exception 'invalid health snapshot binding' using errcode='22023';
  end if;
  -- Account -> health row lock order serializes initial inserts and updates,
  -- and prevents credential rotation from racing a successful RPC write.
  select * into a from public.ai_free_accounts where id=p_account_id for update;
  if not found or a.provider_id is distinct from proposed.provider_id
    or a.credential_id is distinct from proposed.credential_id
    or a.credential_id is null then
    raise exception 'health account binding invalid' using errcode='22023';
  end if;
  select revision into v_revision from public.ai_provider_account_health where account_id=p_account_id for update;
  if coalesce(v_revision,0) <> p_expected_revision then return 'CONFLICT'; end if;
  if v_revision is null then
    insert into public.ai_provider_account_health select proposed.*;
  else
    update public.ai_provider_account_health
      set credential_id=proposed.credential_id, revision=proposed.revision,
          observed_at=proposed.observed_at, last_successful=proposed.last_successful,
          failures=proposed.failures, circuit_until=proposed.circuit_until,
          rate_limit_until=proposed.rate_limit_until, rate_limit_unknown=proposed.rate_limit_unknown,
          review_reason=proposed.review_reason
      where account_id=p_account_id and revision=p_expected_revision;
    if not found then return 'CONFLICT'; end if;
  end if;
  return 'SAVED';
end;
$$;
revoke all on function public.compare_and_swap_ai_account_health(uuid,bigint,jsonb) from public,anon,authenticated,service_role;
grant execute on function public.compare_and_swap_ai_account_health(uuid,bigint,jsonb) to service_role;
