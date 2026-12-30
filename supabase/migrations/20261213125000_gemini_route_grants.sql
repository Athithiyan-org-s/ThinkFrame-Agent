begin;
-- An operator can authorize another text model for one connection revision.
-- There is deliberately no browser, agent or service-role grant writer.
create table private.gemini_model_grants (
  account_id uuid not null references public.ai_free_accounts on delete cascade,
  credential_id uuid not null references private.ai_provider_vault_bindings on delete cascade,
  user_id uuid not null references auth.users on delete cascade,
  workspace_id uuid not null references public.workspaces on delete cascade,
  connection_revision integer not null check(connection_revision>0),
  model_id text not null check(model_id ~ '^models/[a-zA-Z0-9._-]+$' and length(model_id)<=200),
  authorized_at timestamptz not null default clock_timestamp(),
  expires_at timestamptz not null,
  primary key(account_id,credential_id,model_id),
  check(isfinite(authorized_at) and expires_at>authorized_at and expires_at<=authorized_at+interval '24 hours')
);
alter table private.gemini_model_grants enable row level security;
alter table private.gemini_model_grants force row level security;
revoke all on private.gemini_model_grants from public,anon,authenticated,service_role;
grant select on private.gemini_model_grants to service_role;
create or replace function private.ai_gemini_owner_matches(p_account uuid,p_credential uuid,
  p_user uuid,p_workspace uuid,p_model text)
returns boolean language sql stable security invoker set search_path='' as $$
  select exists(select from private.ai_gemini_owner_connections c
    where c.account_id=p_account and c.credential_id=p_credential
      and c.user_id=p_user and c.workspace_id=p_workspace
      and (c.model_id=p_model or exists(
        select from private.gemini_model_grants g where g.account_id=c.account_id
          and g.credential_id=c.credential_id and g.connection_revision=c.revision
          and g.user_id=c.user_id and g.workspace_id=c.workspace_id and g.model_id=p_model
          and g.authorized_at<=statement_timestamp() and g.expires_at>statement_timestamp())))
$$;

-- Candidate snapshots are advisory. The worker still needs fresh catalog,
-- health, account, model and token evidence and a successful quota claim.
create function private.gemini_routes_impl(p_workspace uuid,p_source uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); stamp timestamptz:=clock_timestamp(); source private.gemini_chat_runs%rowtype;
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor) then
    raise exception 'Forbidden' using errcode='42501';
  end if;
  select r.* into source from private.gemini_chat_runs r join private.durable_jobs j on j.id=r.id
    where r.id=p_source and j.actor_id=actor and j.workspace_id=p_workspace
      and j.kind='gemini_chat' and r.expires_at>stamp and (
        private.gemini_chat_projection(j,r)->>'answer_state'='available' or
        (j.state='failed' and j.effect_started_at is null and j.cancel_requested_at is null
          and j.error_code='GEMINI_EVIDENCE_UNAVAILABLE'
          and not exists(select from public.ai_free_quota_reservations where request_id=j.id)));
  if not found then raise exception 'Source is not eligible' using errcode='42501'; end if;
  return (select coalesce(jsonb_agg(to_jsonb(options)),'[]'::jsonb) from (
    select e.model_id,(m->>'inputTokenLimit')::bigint as input_limit,
      (m->>'outputTokenLimit')::bigint as output_limit
    from public.ai_free_accounts a
    join public.ai_model_free_evidence e on e.account_id=a.id
    join public.ai_provider_account_health h on h.account_id=a.id and h.credential_id=a.credential_id
    cross join lateral jsonb_array_elements((
      select direct_catalog->'models' from public.ai_catalog_snapshots
      where provider_id='gemini' order by discovered_at desc limit 1
    )) m
    where a.id=source.account_id and a.credential_id=source.credential_id and a.provider_id='gemini'
      and private.ai_gemini_owner_matches(a.id,a.credential_id,actor,p_workspace,e.model_id)
      and a.enabled and a.free_only_confirmed and a.no_payment_required and a.auto_topup_disabled
      and a.paid_overage_disabled and a.quota_start<=stamp and a.quota_end>stamp and a.quota_used<a.quota_limit
      and a.verified_at between stamp-interval '24 hours' and stamp and a.expires_at>stamp
      and a.credential_verified_at between stamp-interval '24 hours' and stamp and a.credential_expires_at>stamp
      and private.ai_gemini_billing_expiry(a.id,a.credential_id,stamp) is not null
      and h.provider_id='gemini' and h.last_successful and h.observed_at between stamp-interval '30 seconds' and stamp
      and e.model_id<>source.model_id and e.enabled and e.callable_verified and e.pricing_zero
      and e.access_class in ('permanent_free','limited_free') and e.data_policy_approved and e.terms_approved
      and e.verified_at between stamp-interval '24 hours' and stamp and e.expires_at>stamp
      and e.endpoint='https://generativelanguage.googleapis.com/v1beta/'||e.model_id||':streamGenerateContent?alt=sse'
      and (select max(discovered_at) from public.ai_catalog_snapshots where provider_id='gemini')
        between stamp-interval '15 minutes' and stamp
      and m->>'providerModelId'=e.model_id and m->'reportedMethods' @> '["generateContent"]'::jsonb
      and jsonb_typeof(m->'inputTokenLimit')='number' and jsonb_typeof(m->'outputTokenLimit')='number'
      and (m->>'outputTokenLimit')::bigint>=source.max_output
    order by e.model_id limit 16) options);
end $$;

create function private.gemini_reroute_impl(p_workspace uuid,p_source uuid,p_id uuid,p_model text,p_consent boolean,p_prompt text,p_maximum integer)
returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); base private.gemini_chat_runs%rowtype; existing boolean;
begin
  if p_id is null or p_id=p_source or p_consent is distinct from true or actor is null
      or not private.job_actor_allowed(p_workspace,actor) then
    raise exception 'Forbidden' using errcode='42501';
  end if;
  perform pg_advisory_xact_lock(hashtextextended(p_id::text,0));
  select r.* into base from private.gemini_chat_runs r join private.durable_jobs j on j.id=r.id
    where j.workspace_id=p_workspace and j.actor_id=actor and r.id=p_source and r.expires_at>clock_timestamp()
    for share of r,j;
  if not found then raise exception 'Source unavailable' using errcode='42501'; end if;
  if (base.prompt,base.max_output) is distinct from (p_prompt,p_maximum) then
    raise exception 'Source changed' using errcode='23505';
  end if;
  existing:=exists(select from private.durable_jobs where id=p_id);
  if not existing and not exists(select from jsonb_array_elements(private.gemini_routes_impl(p_workspace,p_source)) t
     where t->>'model_id'=p_model) then
    raise exception 'Route unavailable' using errcode='42501';
  end if;
  perform private.submit_gemini_chat_impl(p_id,p_workspace,base.prompt,base.max_output);
  if not existing then
    update private.gemini_chat_runs set model_id=p_model,conversation_id=base.conversation_id,
      source_turn=p_source where id=p_id;
  end if;
  if not exists(select from private.gemini_chat_runs where id=p_id and source_turn=p_source
    and model_id=p_model and model_id<>base.model_id and account_id=base.account_id
    and credential_id=base.credential_id) then
    raise exception 'Route conflict' using errcode='23505';
  end if;
  return private.read_gemini_chat_impl(p_id,p_workspace);
end $$;
create function public.gemini_routes(p_workspace uuid,p_source uuid)
returns jsonb language sql security invoker set search_path='' as $$
  select private.gemini_routes_impl(p_workspace,p_source)
$$;
create function public.gemini_reroute(p_workspace uuid,p_source uuid,p_id uuid,p_model text,p_consent boolean,p_prompt text,p_maximum integer)
returns jsonb language sql security invoker set search_path='' as $$
  select private.gemini_reroute_impl(p_workspace,p_source,p_id,p_model,p_consent,p_prompt,p_maximum)
$$;
revoke all on function private.gemini_routes_impl(uuid,uuid),public.gemini_routes(uuid,uuid),
  private.gemini_reroute_impl(uuid,uuid,uuid,text,boolean,text,integer),public.gemini_reroute(uuid,uuid,uuid,text,boolean,text,integer)
  from public,anon,authenticated,service_role;
grant execute on function private.gemini_routes_impl(uuid,uuid),public.gemini_routes(uuid,uuid),
  private.gemini_reroute_impl(uuid,uuid,uuid,text,boolean,text,integer),public.gemini_reroute(uuid,uuid,uuid,text,boolean,text,integer)
  to authenticated;
commit;
