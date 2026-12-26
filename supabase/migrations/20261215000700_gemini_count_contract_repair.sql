-- Complete, replay-safe repair for the preserved 20261214062000 source.
-- Offline staging may use this body at the unapplied historical identity; the
-- forward identity may then run again without replacing evidence or wrapping
-- the provider settlement transition twice. No historical SQL is rewritten.
-- Count evidence remains separate from consent, quota and zero-cost evidence.
begin;

alter table public.ai_free_quota_reservations
  add column if not exists provider_token_count_status text not null default 'not_attempted'
    check(provider_token_count_status in ('not_attempted','exact','unavailable')),
  add column if not exists provider_token_count_evidence jsonb,
  add column if not exists provider_token_count_evidence_digest text
    check(provider_token_count_evidence_digest is null or provider_token_count_evidence_digest ~ '^[a-f0-9]{64}$'),
  add column if not exists provider_token_count_recorded_at timestamptz,
  add column if not exists provider_token_count_usage_match boolean,
  add column if not exists provider_token_count_usage_delta bigint,
  add column if not exists provider_token_count_usage_reconciled_at timestamptz;

do $repair$
begin
  if not exists(select from pg_constraint
      where conrelid='public.ai_free_quota_reservations'::regclass
        and conname='ai_free_provider_token_count_binding') then
    alter table public.ai_free_quota_reservations
      add constraint ai_free_provider_token_count_binding check(
        (provider_token_count_status='not_attempted'
          and provider_token_count_evidence is null
          and provider_token_count_evidence_digest is null
          and provider_token_count_recorded_at is null)
        or
        (provider_token_count_status in ('exact','unavailable')
          and jsonb_typeof(provider_token_count_evidence)='object'
          and provider_token_count_evidence_digest is not null
          and provider_token_count_recorded_at is not null
          and provider_token_count_evidence->>'request_id'=request_id::text
          and provider_token_count_evidence->>'model_id'=model_id
          and provider_token_count_evidence->>'credential_id'=credential_id::text
          and provider_token_count_evidence->>'workspace_id'=workspace_id::text
          and provider_token_count_evidence->>'actor_id'=user_id::text
          and provider_token_count_evidence->>'status'=provider_token_count_status)
      );
  end if;
  if not exists(select from pg_constraint
      where conrelid='public.ai_free_quota_reservations'::regclass
        and conname='ai_free_provider_token_usage_reconciliation') then
    alter table public.ai_free_quota_reservations
      add constraint ai_free_provider_token_usage_reconciliation check(
        (provider_token_count_usage_match is null
          and provider_token_count_usage_delta is null
          and provider_token_count_usage_reconciled_at is null)
        or
        (provider_token_count_status='exact'
          and provider_token_count_usage_match is not null
          and provider_token_count_usage_delta is not null
          and provider_token_count_usage_reconciled_at is not null
          and input_tokens is not null
          and provider_token_count_usage_delta=input_tokens-
            (provider_token_count_evidence->>'counted_tokens')::bigint
          and provider_token_count_usage_match=(provider_token_count_usage_delta=0))
      );
  end if;
end
$repair$;

create or replace function private.guard_provider_token_count_immutability()
returns trigger language plpgsql set search_path='' as $$
begin
  if (old.provider_token_count_status,old.provider_token_count_evidence,
      old.provider_token_count_evidence_digest,old.provider_token_count_recorded_at)
     is distinct from
     (new.provider_token_count_status,new.provider_token_count_evidence,
      new.provider_token_count_evidence_digest,new.provider_token_count_recorded_at)
     and old.provider_token_count_status<>'not_attempted' then
    raise exception 'Provider token-count evidence is immutable' using errcode='23505';
  end if;
  if old.provider_token_count_usage_reconciled_at is not null
    and (old.provider_token_count_usage_match,old.provider_token_count_usage_delta,
         old.provider_token_count_usage_reconciled_at)
      is distinct from
      (new.provider_token_count_usage_match,new.provider_token_count_usage_delta,
       new.provider_token_count_usage_reconciled_at) then
    raise exception 'Provider token usage reconciliation is immutable' using errcode='23505';
  end if;
  return new;
end
$$;

do $repair$
begin
  if not exists(select from pg_trigger
      where tgrelid='public.ai_free_quota_reservations'::regclass
        and tgname='ai_free_provider_token_count_immutable' and not tgisinternal) then
    create trigger ai_free_provider_token_count_immutable
      before update on public.ai_free_quota_reservations
      for each row execute function private.guard_provider_token_count_immutability();
  end if;
end
$repair$;

create or replace function public.record_gemini_token_count_evidence(
  p_id uuid,p_worker uuid,p_fence bigint,p_evidence jsonb
) returns jsonb language plpgsql security definer set search_path='' as $$
declare
  q public.ai_free_quota_reservations%rowtype;
  a public.ai_free_accounts%rowtype;
  j private.durable_jobs%rowtype;
  r private.gemini_chat_runs%rowtype;
  manifest jsonb;
  root_id uuid;
  node text;
  status text;
  evidence jsonb;
  evidence_digest text;
  now_at timestamptz:=clock_timestamp();
  exact_count bigint;
begin
  if p_id is null or p_worker is null or p_fence is null or p_fence<1
    or jsonb_typeof(p_evidence) is distinct from 'object'
    or not (p_evidence ?& array['status','method','request_digest','response_digest',
      'counted_tokens','counted_at','modality','coverage','model_id','model_revision',
      'credential_revision','route_revision','unavailable_reason'])
    or p_evidence-array['status','method','request_digest','response_digest',
      'counted_tokens','counted_at','modality','coverage','model_id','model_revision',
      'credential_revision','route_revision','unavailable_reason']<>'{}'::jsonb then
    raise exception 'Invalid provider token-count evidence' using errcode='22023';
  end if;
  status:=p_evidence->>'status';
  if coalesce(status,'') not in ('exact','unavailable')
    or coalesce(p_evidence->>'request_digest','') !~ '^[a-f0-9]{64}$'
    or coalesce(p_evidence->>'route_revision','') !~ '^[a-f0-9]{64}$'
    or jsonb_typeof(p_evidence->'coverage') is distinct from 'array'
    or jsonb_typeof(p_evidence->'counted_at') is distinct from 'string'
    or jsonb_typeof(p_evidence->'modality') is distinct from 'string'
    or p_evidence->>'method' is distinct from 'models.countTokens.generateContentRequest'
    or p_evidence->>'modality' is distinct from 'text_only' then
    raise exception 'Invalid provider count identity' using errcode='22023';
  end if;
  if status='exact' then
    if coalesce(p_evidence->>'response_digest','') !~ '^[a-f0-9]{64}$'
      or jsonb_typeof(p_evidence->'counted_tokens') is distinct from 'number'
      or coalesce(p_evidence->>'counted_tokens','') !~ '^[0-9]{1,16}$'
      or p_evidence->'unavailable_reason' is distinct from 'null'
      or p_evidence->'coverage' is distinct from '["contents","systemInstruction"]'::jsonb then
      raise exception 'Incomplete exact provider count' using errcode='22023';
    end if;
    exact_count:=(p_evidence->>'counted_tokens')::bigint;
  else
    if p_evidence->'response_digest' is distinct from 'null'
      or p_evidence->'counted_tokens' is distinct from 'null'
      or coalesce(p_evidence->>'unavailable_reason','') not in
        ('unsupported_or_unavailable','provider_shape_unsupported') then
      raise exception 'Invalid unavailable provider count' using errcode='22023';
    end if;
    exact_count:=null;
  end if;
  if (p_evidence->>'counted_at')::timestamptz>now_at
    or (p_evidence->>'counted_at')::timestamptz<now_at-interval '2 minutes' then
    raise exception 'Stale provider token-count evidence' using errcode='22023';
  end if;

  select * into strict a from public.ai_free_accounts where id=(
    select account_id from public.ai_free_quota_reservations where request_id=p_id
  ) for update;
  select * into strict q from public.ai_free_quota_reservations where request_id=p_id for update;
  select * into strict j from private.durable_jobs
    where id=p_id and worker_id=p_worker and fence=p_fence and kind='gemini_chat'
      and state='running' and lease_until>now_at and deadline>now_at
      and cancel_requested_at is null and effect_started_at is null
    for update;
  select * into strict r from private.gemini_chat_runs where id=p_id;
  if q.execution_state<>'claimed' or q.claimed_until is null or q.claimed_until<=now_at
    or q.reserved_until<=now_at or q.model_id not like 'models/%'
    or not private.job_actor_allowed(j.workspace_id,j.actor_id)
    or (q.workspace_id,q.user_id,q.credential_id,q.model_id)
       is distinct from (j.workspace_id,j.actor_id,a.credential_id,r.model_id)
    or (r.account_id,r.credential_id,r.model_id)
       is distinct from (a.id,a.credential_id,q.model_id)
    or a.provider_id is distinct from 'gemini'
    or a.credential_verified_at is null
    or (p_evidence->>'credential_revision')::timestamptz is distinct from a.credential_verified_at then
    raise exception 'Provider count reservation binding changed' using errcode='42501';
  end if;
  if coalesce(p_evidence->>'model_id','') is distinct from q.model_id
    or (p_evidence->>'model_revision')::timestamptz is distinct from (
      select verified_at from public.ai_model_free_evidence where id=q.evidence_id
    ) then
    raise exception 'Provider count model revision changed' using errcode='42501';
  end if;
  root_id:=coalesce(r.objective_root_id,p_id);
  manifest:=private.hosted_objective_payload(r.prompt);
  node:=coalesce(r.objective_node,manifest->>'node','chat');

  evidence:=p_evidence || jsonb_build_object(
    'request_id',p_id,'account_id',a.id,'credential_id',a.credential_id,
    'workspace_id',j.workspace_id,'actor_id',j.actor_id,'root_id',root_id,
    'node',node,'reservation_id',q.request_id,
    'credential_revision',a.credential_verified_at,
    'model_revision',(select verified_at from public.ai_model_free_evidence where id=q.evidence_id),
    'counted_tokens',exact_count
  );
  evidence_digest:=encode(sha256(convert_to(evidence::text,'UTF8')),'hex');
  if q.provider_token_count_status<>'not_attempted' then
    if q.provider_token_count_evidence_digest=evidence_digest
      and q.provider_token_count_evidence=evidence then
      return jsonb_build_object('state','already_recorded','evidence_digest',evidence_digest,
        'status',q.provider_token_count_status);
    end if;
    raise exception 'Provider count evidence already bound to another payload' using errcode='23505';
  end if;
  update public.ai_free_quota_reservations set
    provider_token_count_status=status,
    provider_token_count_evidence=evidence,
    provider_token_count_evidence_digest=evidence_digest,
    provider_token_count_recorded_at=now_at
    where request_id=p_id and execution_state='claimed'
      and provider_token_count_status='not_attempted';
  if not found then raise exception 'Provider count evidence fence changed' using errcode='40001'; end if;
  return jsonb_build_object('state','recorded','evidence_digest',evidence_digest,'status',status);
end
$$;

-- Preserve the pre-count transition once. On a target with 62000 recorded, its
-- private function already exists; on first staging this captures the original.
do $repair$
begin
  if to_regprocedure('private.transition_ai_free_execution_before_token_count(uuid,uuid,uuid,text,uuid,uuid,text,bigint,bigint,bigint,text,uuid)') is null then
    if to_regprocedure('public.transition_ai_free_execution(uuid,uuid,uuid,text,uuid,uuid,text,bigint,bigint,bigint,text,uuid)') is null then
      raise exception 'Provider execution transition dependency is unavailable' using errcode='55000';
    end if;
    alter function public.transition_ai_free_execution(
      uuid,uuid,uuid,text,uuid,uuid,text,bigint,bigint,bigint,text,uuid
    ) rename to transition_ai_free_execution_before_token_count;
    alter function public.transition_ai_free_execution_before_token_count(
      uuid,uuid,uuid,text,uuid,uuid,text,bigint,bigint,bigint,text,uuid
    ) set schema private;
  end if;
end
$repair$;

create or replace function public.transition_ai_free_execution(
  p_request_id uuid,p_account_id uuid,p_credential_id uuid,p_model_id text,
  p_workspace_id uuid,p_user_id uuid,p_action text,
  p_input_tokens bigint default null,p_output_tokens bigint default null,
  p_total_tokens bigint default null,p_cost_status text default 'unknown',
  p_reconciliation_id uuid default null
) returns text language plpgsql security definer set search_path='' as $$
declare
  result text;
  q public.ai_free_quota_reservations%rowtype;
  actual_delta bigint;
begin
  result:=private.transition_ai_free_execution_before_token_count(
    p_request_id,p_account_id,p_credential_id,p_model_id,p_workspace_id,p_user_id,p_action,
    p_input_tokens,p_output_tokens,p_total_tokens,p_cost_status,p_reconciliation_id);
  if result not in ('AMBIGUOUS','SETTLED','ALREADY_SETTLED')
    or p_action not in ('settle','reconcile') or p_input_tokens is null then
    return result;
  end if;
  select * into strict q from public.ai_free_quota_reservations
    where request_id=p_request_id for update;
  if q.provider_token_count_status<>'exact' then
    return result;
  end if;
  actual_delta:=p_input_tokens-(q.provider_token_count_evidence->>'counted_tokens')::bigint;
  if q.provider_token_count_usage_reconciled_at is not null then
    if (q.provider_token_count_usage_match,q.provider_token_count_usage_delta)
      is distinct from (actual_delta=0,actual_delta) then
      return 'IDEMPOTENCY_CONFLICT';
    end if;
  else
    update public.ai_free_quota_reservations set
      provider_token_count_usage_match=(actual_delta=0),
      provider_token_count_usage_delta=actual_delta,
      provider_token_count_usage_reconciled_at=clock_timestamp()
      where request_id=p_request_id and provider_token_count_status='exact'
        and provider_token_count_usage_reconciled_at is null;
    if not found then raise exception 'Provider token usage reconciliation fence changed' using errcode='40001'; end if;
  end if;
  if actual_delta<>0 then return 'TOKEN_COUNT_USAGE_MISMATCH'; end if;
  return result;
end
$$;

revoke all on function private.guard_provider_token_count_immutability()
  from public,anon,authenticated,service_role;
revoke all on function public.record_gemini_token_count_evidence(uuid,uuid,bigint,jsonb)
  from public,anon,authenticated,service_role;
grant execute on function public.record_gemini_token_count_evidence(uuid,uuid,bigint,jsonb)
  to service_role;
revoke all on function private.transition_ai_free_execution_before_token_count(
  uuid,uuid,uuid,text,uuid,uuid,text,bigint,bigint,bigint,text,uuid
) from public,anon,authenticated,service_role;
revoke all on function public.transition_ai_free_execution(
  uuid,uuid,uuid,text,uuid,uuid,text,bigint,bigint,bigint,text,uuid
) from public,anon,authenticated,service_role;
grant execute on function public.transition_ai_free_execution(
  uuid,uuid,uuid,text,uuid,uuid,text,bigint,bigint,bigint,text,uuid
) to service_role;

commit;
