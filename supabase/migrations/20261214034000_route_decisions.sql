-- After registered local admission. No new queue, credential reader or reservation path.
begin;
create table private.route_decisions (
  id uuid primary key references private.durable_jobs(id) on delete cascade,
  model text not null check(length(model) between 1 and 200),
  decision text not null check(decision ~ '^[0-9a-f]{64}$'),
  binding text check(binding ~ '^[0-9a-f]{64}$'),
  evidence text check(evidence ~ '^[0-9a-f]{64}$'),
  source_id uuid, source_digest text check(source_digest ~ '^[0-9a-f]{64}$'),
  check ((source_id is null)=(source_digest is null) and source_id is distinct from id)
);
alter table private.route_decisions enable row level security;
alter table private.route_decisions force row level security;
revoke all on private.route_decisions from public,anon,authenticated,service_role;

create function private.route_binding(a uuid,c uuid,r integer,m text)
returns text language sql immutable set search_path='' as $$
  select encode(sha256(convert_to(jsonb_build_array(a,c,r,m)::text,'UTF8')),'hex')
$$;
create function private.route_models(p_workspace uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); stamp timestamptz:=clock_timestamp();
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor) then
    raise exception 'Forbidden' using errcode='42501'; end if;
  return (select coalesce(jsonb_agg(to_jsonb(options)),'[]'::jsonb) from (
    select e.model_id,e.model_id=c.model_id as primary_model,
      a.quota_limit-a.quota_used as remaining,
      private.route_binding(c.account_id,c.credential_id,c.revision,e.model_id) as binding,(m->>'inputTokenLimit')::bigint as input_limit,
      (m->>'outputTokenLimit')::bigint as output_limit
    from public.ai_free_accounts a
    join private.ai_gemini_owner_connections c on c.account_id=a.id and c.credential_id=a.credential_id
      and c.user_id=actor and c.workspace_id=p_workspace
    join public.ai_model_free_evidence e on e.account_id=a.id
    join public.ai_provider_account_health h on h.account_id=a.id and h.credential_id=a.credential_id
    cross join lateral jsonb_array_elements((
      select direct_catalog->'models' from public.ai_catalog_snapshots
      where provider_id='gemini' order by discovered_at desc limit 1
    )) m
    where a.provider_id='gemini'
      and private.ai_gemini_owner_matches(a.id,a.credential_id,actor,p_workspace,e.model_id)
      and a.enabled and a.free_only_confirmed and a.no_payment_required and a.auto_topup_disabled
      and a.paid_overage_disabled and a.quota_start<=stamp and a.quota_end>stamp and a.quota_used<a.quota_limit
      and a.verified_at between stamp-interval '24 hours' and stamp and a.expires_at>stamp
      and a.credential_verified_at between stamp-interval '24 hours' and stamp and a.credential_expires_at>stamp
      and private.ai_gemini_billing_expiry(a.id,a.credential_id,stamp) is not null
      and h.provider_id='gemini' and h.last_successful and h.observed_at between stamp-interval '30 seconds' and stamp
      and e.enabled and e.callable_verified and e.pricing_zero
      and e.access_class in ('permanent_free','limited_free') and e.data_policy_approved and e.terms_approved
      and e.verified_at between stamp-interval '24 hours' and stamp and e.expires_at>stamp
      and e.endpoint='https://generativelanguage.googleapis.com/v1beta/'||e.model_id||':streamGenerateContent?alt=sse'
      and (select max(discovered_at) from public.ai_catalog_snapshots where provider_id='gemini')
        between stamp-interval '15 minutes' and stamp
      and m->>'providerModelId'=e.model_id and m->'reportedMethods' @> '["generateContent"]'::jsonb
      and jsonb_typeof(m->'inputTokenLimit')='number' and jsonb_typeof(m->'outputTokenLimit')='number'
    order by primary_model desc,e.model_id limit 16) options);
end $$;

-- Handoffs use only a retained, completed standalone root. A handoff cannot
-- become another handoff's source or import arbitrary document references.
create function private.route_source(w uuid,a uuid,s uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare j private.durable_jobs%rowtype; body text; released jsonb;
begin
  if s is null then return null; end if;
  select q.* into j from private.durable_jobs q join private.route_decisions d on d.id=q.id
    where q.id=s and q.workspace_id=w and q.actor_id=a and d.source_id is null
      and q.state='succeeded' and q.cancel_requested_at is null for share of q;
  if not found then return null; end if;
  if j.kind='local_chat' and exists(select from private.local_ai_runs where id=s and expires_at>clock_timestamp()) then
    body:=j.result->>'text';
  elsif j.kind='gemini_chat' then
    select private.gemini_chat_projection(j,r) into released from private.gemini_chat_runs r
      where r.id=s and r.expires_at>clock_timestamp();
    if released->>'answer_state'='available' then body:=released->>'answer'; end if;
  end if;
  if length(btrim(body))>0 then
    return jsonb_build_object('kind',j.kind,'excerpt',left(body,800),
      'digest',encode(sha256(convert_to(body,'UTF8')),'hex'));
  end if;
  return null;
end $$;

create function public.intelligence_inventory(p_workspace uuid,p_hosted boolean,p_source uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid();
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor) then
    raise exception 'Forbidden' using errcode='42501'; end if;
  return jsonb_build_object('workspace_id',p_workspace,'actor_id',actor,
    'models',case when p_hosted then private.route_models(p_workspace) else '[]'::jsonb end,
    'source',private.route_source(p_workspace,actor,p_source),
    'local_active',(select count(*) from private.durable_jobs where workspace_id=p_workspace and actor_id=actor
      and kind='local_chat' and state in ('queued','running')),
    'hosted_active',(select count(*) from private.durable_jobs where workspace_id=p_workspace and actor_id=actor
      and kind='gemini_chat' and state in ('queued','running','reconciliation_required')),
    'history',(select coalesce(jsonb_agg(to_jsonb(h)),'[]'::jsonb) from (
      select d.id,d.model,d.source_id,d.decision,q.created_at,q.deadline,q.kind,q.state,q.error_code
      from private.durable_jobs q join private.route_decisions d on d.id=q.id
      where q.workspace_id=p_workspace and q.actor_id=actor and (
        exists(select from private.local_ai_runs where id=q.id and expires_at>clock_timestamp())
        or exists(select from private.gemini_chat_runs where id=q.id and expires_at>clock_timestamp()))
      order by q.created_at desc,q.id limit 40) h));
end $$;

create function public.submit_intelligence_route(p_workspace uuid,p_id uuid,p_prompt text,p_maximum integer,
    p_model text,p_route jsonb,p_binding text,p_evidence text,p_source uuid,p_source_digest text,
    p_decision text,p_seconds integer,p_consent boolean)
returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); prior private.route_decisions%rowtype; src jsonb; j private.durable_jobs%rowtype;
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor) or p_consent is distinct from true
    or p_id is null or p_seconds is null or p_seconds not between 30 and 300 then
    raise exception 'Forbidden' using errcode='42501'; end if;
  perform pg_advisory_xact_lock(hashtextextended(p_id::text,0));
  select * into j from private.durable_jobs where id=p_id for update;
  if found then
    select * into prior from private.route_decisions where id=p_id;
    if not found or (j.actor_id,j.workspace_id,prior.decision,prior.model,prior.source_id,prior.binding)
      is distinct from (actor,p_workspace,p_decision,p_model,p_source,p_binding) or not (
        exists(select from private.local_ai_runs where id=p_id and prompt=p_prompt and max_output=p_maximum
          and model_route=p_route and expires_at>clock_timestamp()) or
        exists(select from private.gemini_chat_runs where id=p_id and prompt=p_prompt and max_output=p_maximum
          and p_route is null and expires_at>clock_timestamp())) then
      raise exception 'Decision conflict' using errcode='23505'; end if;
  else
    if p_source is not null then
      src:=private.route_source(p_workspace,actor,p_source);
      if src is null or src->>'digest' is distinct from p_source_digest
        or (src->>'kind'='local_chat') is distinct from (p_route is null) then
        raise exception 'Source changed' using errcode='42501'; end if;
    end if;
    if p_route is null then
      perform 1 from private.ai_gemini_owner_connections where user_id=actor and workspace_id=p_workspace for share;
      if p_evidence is null or not exists(select from jsonb_array_elements(private.route_models(p_workspace)) m
        where m->>'binding'=p_binding and m->>'model_id'=p_model and m->>'primary_model'='true') then
        raise exception 'Route changed' using errcode='42501'; end if;
      perform public.submit_authorized_gemini(p_id,p_workspace,p_prompt,p_maximum,p_model,true);
    else
      if p_route->>'mode' is distinct from 'registered' or p_route->>'alias' is distinct from p_model
        or p_binding is not null or p_evidence is not null then
        raise exception 'Invalid deployment' using errcode='22023'; end if;
      perform private.submit_local_ai_run_impl(p_id,p_workspace,'team',p_prompt,p_maximum,null);
      update private.local_ai_runs set model_route=p_route where id=p_id and model_route is null;
      if not found then raise exception 'Deployment conflict' using errcode='23505'; end if;
    end if;
    update private.durable_jobs set deadline=least(deadline,created_at+make_interval(secs=>p_seconds))
      where id=p_id and state='queued' and actor_id=actor and workspace_id=p_workspace
        and created_at>=transaction_timestamp() returning * into j;
    if not found then raise exception 'Decision conflict' using errcode='23505'; end if;
    insert into private.route_decisions values(p_id,p_model,p_decision,p_binding,p_evidence,p_source,p_source_digest);
  end if;
  return jsonb_build_object('id',j.id,'workspace_id',j.workspace_id,'actor_id',j.actor_id,'kind',j.kind,
    'state',j.state,'deadline',j.deadline,'decision',p_decision);
end $$;

create function public.route_still_current(p_id uuid,p_worker uuid,p_fence bigint,p_evidence text)
returns boolean language plpgsql security definer set search_path='' as $$
declare j private.durable_jobs%rowtype; d private.route_decisions%rowtype;
begin
  select * into j from private.durable_jobs where id=p_id and worker_id=p_worker and fence=p_fence
    and state='running' and lease_until>clock_timestamp() and deadline>clock_timestamp()
    and cancel_requested_at is null and private.job_actor_allowed(workspace_id,actor_id) for share;
  if not found then return false; end if;
  select * into d from private.route_decisions where id=p_id;
  if not found then return true; end if;
  if d.source_id is not null and private.route_source(j.workspace_id,j.actor_id,d.source_id)->>'digest'
      is distinct from d.source_digest then return false; end if;
  if j.kind='local_chat' then return true; end if;
  return d.evidence is not distinct from p_evidence and exists(
    select from private.ai_gemini_owner_connections c where c.user_id=j.actor_id and c.workspace_id=j.workspace_id
      and c.model_id=d.model and private.route_binding(c.account_id,c.credential_id,c.revision,c.model_id)=d.binding);
end $$;
revoke all on function private.route_binding(uuid,uuid,integer,text),private.route_models(uuid),
 private.route_source(uuid,uuid,uuid),public.intelligence_inventory(uuid,boolean,uuid),
 public.submit_intelligence_route(uuid,uuid,text,integer,text,jsonb,text,text,uuid,text,text,integer,boolean),
 public.route_still_current(uuid,uuid,bigint,text) from public,anon,authenticated,service_role;
grant execute on function public.intelligence_inventory(uuid,boolean,uuid),
 public.submit_intelligence_route(uuid,uuid,text,integer,text,jsonb,text,text,uuid,text,text,integer,boolean) to authenticated;
grant execute on function public.route_still_current(uuid,uuid,bigint,text) to service_role;
commit;
