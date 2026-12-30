-- Private aggregate observations for the configured Gemini worker; no probe,
-- reservation, secret retrieval, external request or execution authorization.
begin;
create or replace function public.worker_pressure(p_kind text) returns jsonb
language plpgsql security definer set search_path='' as $$
declare stamp timestamptz:=statement_timestamp(); gauges jsonb;
begin
  if p_kind is null or p_kind not in ('local_chat','gemini_chat','workflow_run','knowledge_ingest','local_speech','neural_media')
    then raise exception 'Unsupported worker' using errcode='22023'; end if;
  select jsonb_build_object(
    'ready',count(*) filter(where state='queued' and available_at<=stamp and deadline>stamp and cancel_requested_at is null),
    'delayed',count(*) filter(where state='queued' and available_at>stamp and deadline>stamp and cancel_requested_at is null),
    'oldest_seconds',coalesce(floor(extract(epoch from stamp-min(available_at)
      filter(where state='queued' and available_at<=stamp and deadline>stamp and cancel_requested_at is null)))::bigint,0),
    'leased',count(*) filter(where state='running' and lease_until>stamp and deadline>stamp),
    'expired',count(*) filter(where (state='running' and lease_until<=stamp) or (state in ('queued','running') and deadline<=stamp)),
    'reconciliation',count(*) filter(where state='reconciliation_required'),
    'cancelling',count(*) filter(where state in ('queued','running') and cancel_requested_at is not null))
    into gauges from private.durable_jobs where kind=p_kind and state in ('queued','running','reconciliation_required');
  if p_kind in ('local_chat','neural_media') then
    gauges:=gauges||(select jsonb_build_object(
      'cpu_leases',count(*) filter(where a.device='cpu'),
      'gpu_leases',count(*) filter(where a.device<>'cpu'),
      'gpu_devices_in_use',count(distinct a.device) filter(where a.device<>'cpu'))
      from private.compute_allocations a join private.durable_jobs j on j.id=a.job_id and j.fence=a.fence
      where j.kind=p_kind and j.state='running' and j.lease_until>stamp and j.deadline>stamp)
      ||(select jsonb_build_object(
      'cpu_routes',count(*) filter(where l.device='cpu'),
      'gpu_routes',count(*) filter(where l.device<>'cpu'))
      from private.compute_listeners l where l.seen_at>stamp-interval '45 seconds'
        and case when p_kind='local_chat' then l.route->>'mode'='registered'
          and l.context_at>stamp-interval '45 seconds' and l.profile_at>stamp-interval '45 seconds'
          and private.valid_loaded_profile(l.context_profile,l.route,l.context_tokens,l.slots) else l.route ? 'family' end);
  end if;
  if p_kind='local_chat' then
    gauges:=gauges||(select jsonb_build_object(
      'specialist_waiting',count(*) filter(where t.state='pending'),
      'specialist_running',count(*) filter(where t.state='running'))
      from private.local_specialist_tasks t join private.durable_jobs j on j.id=t.root and j.fence=t.fence
      where t.state in ('pending','running') and t.expires_at>stamp and j.state='running'
        and j.lease_until>stamp and j.deadline>stamp and j.cancel_requested_at is null);
  elsif p_kind='gemini_chat' then
    gauges:=gauges||(select jsonb_build_object(
      'provider_claims',count(*) filter(where q.execution_state='claimed'),
      'provider_ambiguous',count(*) filter(where q.execution_state='ambiguous'))
      from public.ai_free_quota_reservations q join public.ai_free_accounts a on a.id=q.account_id
      where q.execution_state in ('claimed','ambiguous') and a.provider_id='gemini');
  end if;
  return gauges;
end $$;

create function public.worker_provider_readiness(p_actor uuid,p_workspace uuid,p_account uuid,
  p_credential uuid,p_model text,p_profile text,p_bound integer)
returns jsonb language plpgsql security definer set search_path='' as $$
declare stamp timestamptz:=statement_timestamp(); c private.ai_gemini_owner_connections%rowtype;
  a public.ai_free_accounts%rowtype; out jsonb; scope record;
  matches bigint; requests bigint; tokens bigint; windows integer:=0;
  all_headroom boolean:=true; credential_ok boolean; account_ok boolean;
  billing_ok boolean; model_ok boolean; catalog_ok boolean; health_ok boolean;
  worker_ok boolean;
begin
  if p_actor is null or p_workspace is null or p_account is null or p_credential is null
    or coalesce(p_model,'') !~ '^models/[A-Za-z0-9._-]{1,193}$'
    or coalesce(p_profile,'') !~ '^[a-f0-9]{64}$' or p_bound is null or p_bound not between 1 and 999999
    then raise exception 'Invalid observation scope' using errcode='22023'; end if;
  select * into c from private.ai_gemini_owner_connections where workspace_id=p_workspace
    and user_id=p_actor and account_id=p_account and credential_id=p_credential and model_id=p_model;
  if not found or not private.job_actor_allowed(p_workspace,p_actor)
    then return jsonb_build_object('binding_current',0); end if;
  out:=jsonb_build_object('binding_current',1);
  select * into a from public.ai_free_accounts where id=p_account and credential_id=p_credential and provider_id='gemini';
  if not found then return out||jsonb_build_object('account_evidence_current',0); end if;
  credential_ok:=coalesce(a.credential_verified_at between stamp-interval '24 hours' and stamp
    and a.credential_expires_at>stamp,false);
  account_ok:=coalesce(a.enabled and a.free_only_confirmed and a.no_payment_required
    and a.auto_topup_disabled and a.paid_overage_disabled and a.quota_start<=stamp and a.quota_end>stamp
    and a.verified_at between stamp-interval '24 hours' and stamp and a.expires_at>stamp,false);
  billing_ok:=private.ai_gemini_billing_expiry(a.id,a.credential_id,stamp) is not null;
  select exists(select 1 from public.ai_model_free_evidence e
    where e.account_id=p_account and e.model_id=p_model and e.enabled and e.callable_verified and e.pricing_zero
      and e.access_class in ('permanent_free','limited_free') and e.data_policy_approved and e.terms_approved
      and e.verified_at between stamp-interval '24 hours' and stamp and e.expires_at>stamp
      and e.endpoint='https://generativelanguage.googleapis.com/v1beta/'||p_model||':streamGenerateContent?alt=sse') into model_ok;
  select exists(select 1 from (select discovered_at,direct_catalog from public.ai_catalog_snapshots
    where provider_id='gemini' order by discovered_at desc limit 1) cat
    cross join lateral jsonb_array_elements(cat.direct_catalog->'models') m
    where cat.discovered_at between stamp-interval '15 minutes' and stamp
      and m->>'providerModelId'=p_model and m->'reportedMethods' @> '["generateContent"]'::jsonb
      and jsonb_typeof(m->'inputTokenLimit')='number' and jsonb_typeof(m->'outputTokenLimit')='number') into catalog_ok;
  select exists(select 1 from public.ai_provider_account_health h
    where h.account_id=p_account and h.credential_id=p_credential and h.provider_id='gemini'
      and h.last_successful and h.observed_at between stamp-interval '30 seconds' and stamp) into health_ok;
  select exists(select 1 from private.hosted_listener l where l.workspace_id=p_workspace and l.actor_id=p_actor
    and l.binding=private.route_binding(p_account,p_credential,c.revision,p_model)
    and l.profile=p_profile and l.input_bound=p_bound and l.seen_at between stamp-interval '45 seconds' and stamp) into worker_ok;
  out:=out||jsonb_build_object('credential_evidence_current',credential_ok::integer,
    'account_evidence_current',account_ok::integer,'billing_evidence_current',billing_ok::integer,
    'model_evidence_current',model_ok::integer,'catalog_evidence_current',catalog_ok::integer,
    'health_evidence_current',health_ok::integer,'worker_binding_current',worker_ok::integer,
    'input_upper_bound',p_bound);
  if a.quota_start<=stamp and a.quota_end>stamp then
    out:=out||jsonb_build_object('account_requests_remaining',greatest(0,a.quota_limit-a.quota_used));
  end if;
  for scope in select * from (values ('provider','gemini'),('model','gemini:'||p_model),
    ('user',p_actor::text),('workspace',p_workspace::text)) s(kind,key)
  loop
    select count(*),min(greatest(0,w.request_limit-w.requests_used)),min(greatest(0,w.token_limit-w.tokens_reserved))
      into matches,requests,tokens from private.ai_scoped_quota_windows w
      where w.scope_kind=scope.kind and w.scope_key=scope.key and w.window_start<=stamp and w.window_end>stamp;
    if matches=1 then
      windows:=windows+1;
      out:=out||jsonb_build_object(scope.kind||'_requests_remaining',requests,scope.kind||'_tokens_remaining',tokens);
      all_headroom:=all_headroom and requests>0 and tokens>=p_bound+1;
    else all_headroom:=false; end if;
  end loop;
  out:=out||jsonb_build_object('quota_windows_current',windows);
  -- An absent window is unknown, not a known zero. This readiness observation
  -- only covers one request with minimum output 1, not a dispatch grant.
  if windows=4 and out ? 'account_requests_remaining' then
    out:=out||jsonb_build_object('minimum_request_headroom',
      (all_headroom and (out->>'account_requests_remaining')::bigint>0)::integer);
  end if;
  return out;
end $$;
revoke all on function public.worker_provider_readiness(uuid,uuid,uuid,uuid,text,text,integer)
  from public,anon,authenticated,service_role;
grant execute on function public.worker_provider_readiness(uuid,uuid,uuid,uuid,text,text,integer) to service_role;
commit;
