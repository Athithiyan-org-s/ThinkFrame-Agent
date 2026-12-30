begin;

alter table private.durable_jobs drop constraint durable_jobs_kind_check;
alter table private.durable_jobs add constraint durable_jobs_kind_check
  check (kind in ('chat_response','comparison','agent_run','knowledge_ingest','team_run','workflow_run','local_chat','gemini_chat'));
create or replace function private.enqueue_durable_job_impl(p_id uuid,p_workspace uuid,p_actor uuid,
  p_kind text,p_resource uuid,p_deadline timestamptz,p_max_attempts integer)
returns jsonb language plpgsql security definer set search_path=''
as $$
declare j private.durable_jobs%rowtype;
begin
  if p_id is null or p_workspace is null or p_actor is null or p_resource is null
    or p_kind is null or p_kind not in ('chat_response','comparison','agent_run','knowledge_ingest','team_run','workflow_run','local_chat','gemini_chat')
    or p_deadline is null or not isfinite(p_deadline)
    or p_max_attempts is null or p_max_attempts not between 1 and 5 then
    raise exception 'Invalid job' using errcode='22023';
  end if;
  if not private.job_actor_allowed(p_workspace,p_actor) then
    raise exception 'Forbidden' using errcode='42501';
  end if;
  select * into j from private.durable_jobs where id=p_id;
  if found then
    if (j.workspace_id,j.actor_id,j.kind,j.resource_id,j.deadline,j.max_attempts)
      is distinct from (p_workspace,p_actor,p_kind,p_resource,p_deadline,p_max_attempts) then
      raise exception 'Job idempotency conflict' using errcode='23505';
    end if;
    return private.job_projection(j);
  end if;
  if p_deadline<=clock_timestamp() or p_deadline>clock_timestamp()+interval '5 minutes' then
    raise exception 'Invalid deadline' using errcode='22023';
  end if;
  insert into private.durable_jobs(id,workspace_id,actor_id,kind,resource_id,deadline,max_attempts)
    values(p_id,p_workspace,p_actor,p_kind,p_resource,p_deadline,p_max_attempts)
    on conflict do nothing returning * into j;
  if found then
    perform private.record_job_event(j,'ENQUEUED');
  else
    select * into j from private.durable_jobs where id=p_id;
    if not found or (j.workspace_id,j.actor_id,j.kind,j.resource_id,j.deadline,j.max_attempts)
      is distinct from (p_workspace,p_actor,p_kind,p_resource,p_deadline,p_max_attempts) then
      raise exception 'Job idempotency conflict' using errcode='23505';
    end if;
  end if;
  return private.job_projection(j);
end;
$$;

create or replace function private.claim_durable_job_impl(p_worker uuid,p_lease_seconds integer,p_kinds text[])
returns jsonb language plpgsql security definer set search_path=''
as $$
declare j private.durable_jobs%rowtype;
begin
  if p_worker is null or p_lease_seconds is null or p_lease_seconds not between 1 and 60
    or p_kinds is null or cardinality(p_kinds) not between 1 and 8
    or array_position(p_kinds,null) is not null
    or not p_kinds <@ array['chat_response','comparison','agent_run','knowledge_ingest','team_run','workflow_run','local_chat','gemini_chat']::text[] then
    raise exception 'Invalid claim' using errcode='22023';
  end if;
  perform private.reap_durable_jobs_impl(20);
  select * into j from private.durable_jobs
    where state='queued' and kind=any(p_kinds) and available_at<=clock_timestamp()
      and deadline>clock_timestamp() and cancel_requested_at is null and attempt<max_attempts
      and private.job_actor_allowed(workspace_id,actor_id)
    order by available_at,created_at,id limit 1 for update skip locked;
  if not found then return null; end if;
  if not private.job_actor_allowed(j.workspace_id,j.actor_id) then return null; end if;
  update private.durable_jobs set state='running',worker_id=p_worker,
    attempt=attempt+1,fence=fence+1,lease_until=least(deadline,clock_timestamp()+make_interval(secs=>p_lease_seconds)),
    heartbeat_at=clock_timestamp(),updated_at=clock_timestamp()
    where id=j.id returning * into j;
  perform private.record_job_event(j,'CLAIMED');
  return private.job_projection(j);
end;
$$;

-- No Gemini response is released on token metadata alone. A successful stream
-- and confirmed ambiguous settlement can produce a held answer, which only an
-- independent operator receipt can release. Runtime and public roles cannot
-- write the receipt table or call the reconciliation function.
create table private.gemini_chat_runs (
  id uuid primary key references private.durable_jobs(id) on delete cascade,
  account_id uuid not null references public.ai_free_accounts(id),
  credential_id uuid not null,
  model_id text not null check (model_id ~ '^models/[a-zA-Z0-9._-]+$' and length(model_id)<=200),
  prompt text not null check (octet_length(prompt) between 1 and 4000),
  max_output integer not null check (max_output between 1 and 512),
  expires_at timestamptz not null default (clock_timestamp()+interval '7 days'),
  held_answer text check (held_answer is null or octet_length(held_answer) between 1 and 12000),
  finish_reason text check (finish_reason in ('stop','length')),
  held_at timestamptz,
  check ((held_answer is null)=(held_at is null)),
  check ((held_answer is null)=(finish_reason is null))
);
create index gemini_chat_expiry_idx on private.gemini_chat_runs(expires_at,id);
alter table private.gemini_chat_runs enable row level security;
alter table private.gemini_chat_runs force row level security;
revoke all on private.gemini_chat_runs from public,anon,authenticated,service_role;

create table private.gemini_zero_cost_receipts (
  id uuid primary key,
  request_id uuid not null unique references public.ai_free_quota_reservations(request_id) on delete cascade,
  account_id uuid not null,
  credential_id uuid not null,
  project_number text not null check (project_number ~ '^[0-9]{6,20}$'),
  evidence_sha256 text not null check (evidence_sha256 ~ '^[0-9a-f]{64}$'),
  verified_at timestamptz not null check (isfinite(verified_at)),
  recorded_at timestamptz not null default clock_timestamp(),
  input_tokens bigint not null check(input_tokens between 0 and 1000000),
  output_tokens bigint not null check(output_tokens between 1 and 512),
  total_tokens bigint not null check(total_tokens between 1 and 1000000),
  check (total_tokens>=greatest(input_tokens,output_tokens))
);
alter table private.gemini_zero_cost_receipts enable row level security;
alter table private.gemini_zero_cost_receipts force row level security;
revoke all on private.gemini_zero_cost_receipts from public,anon,authenticated,service_role;

do $$
begin
  if not exists(select 1 from pg_catalog.pg_roles where rolname='thinkframe_gemini_reconciler') then
    create role thinkframe_gemini_reconciler nologin noinherit nosuperuser nocreatedb nocreaterole noreplication nobypassrls;
  elsif exists(select 1 from pg_catalog.pg_roles where rolname='thinkframe_gemini_reconciler'
    and (rolcanlogin or rolsuper or rolcreatedb or rolcreaterole or rolreplication or rolbypassrls)) then
    raise exception 'Unsafe Gemini reconciliation role';
  end if;
end $$;
grant usage on schema private to thinkframe_gemini_reconciler;

alter table public.ai_free_quota_reservations drop constraint ai_free_execution_usage;
alter table public.ai_free_quota_reservations add constraint ai_free_execution_usage check (
  (input_tokens is null or input_tokens between 0 and 9007199254740991)
  and (output_tokens is null or output_tokens between 0 and 9007199254740991)
  and (total_tokens is null or total_tokens between 0 and 9007199254740991)
  and cost_status in ('unknown','zero_reported','zero_verified')
  and (execution_state<>'settled' or (num_nonnulls(input_tokens,output_tokens,total_tokens)=3
    and total_tokens>=greatest(input_tokens,output_tokens) and cost_status in ('zero_reported','zero_verified')))
  and (cost_status<>'zero_verified' or (execution_state='settled' and reconciliation_id is not null))
);

create function private.guard_gemini_verified_cost()
returns trigger language plpgsql security definer set search_path='' as $$
begin
  if tg_op='UPDATE' and old.cost_status='zero_verified' then
    if (new.request_id,new.account_id,new.credential_id,new.model_id,new.workspace_id,new.user_id,
      new.execution_state,new.input_tokens,new.output_tokens,new.total_tokens,new.cost_status,new.reconciliation_id)
      is distinct from (old.request_id,old.account_id,old.credential_id,old.model_id,old.workspace_id,old.user_id,
      old.execution_state,old.input_tokens,old.output_tokens,old.total_tokens,old.cost_status,old.reconciliation_id) then
      raise exception 'Verified receipt is immutable' using errcode='42501';
    end if;
  elsif new.cost_status='zero_verified' then
    if not pg_catalog.pg_has_role(session_user,'thinkframe_gemini_reconciler','member')
      or not exists(select 1 from private.gemini_zero_cost_receipts x join public.ai_free_accounts a on a.id=x.account_id
        where x.id=new.reconciliation_id and x.request_id=new.request_id and x.account_id=new.account_id
          and x.credential_id=new.credential_id and a.provider_id='gemini'
          and (x.input_tokens,x.output_tokens,x.total_tokens)=(new.input_tokens,new.output_tokens,new.total_tokens)) then
      raise exception 'Independent receipt required' using errcode='42501';
    end if;
  end if;
  if new.cost_status='zero_reported' and exists(select 1 from public.ai_free_accounts
      where id=new.account_id and provider_id='gemini') then
    raise exception 'Gemini does not report monetary zero cost' using errcode='42501';
  end if;
  return new;
end $$;
revoke all on function private.guard_gemini_verified_cost() from public,anon,authenticated,service_role;
create trigger guard_gemini_verified_cost before insert or update on public.ai_free_quota_reservations
for each row execute function private.guard_gemini_verified_cost();

create function private.gemini_chat_projection(j private.durable_jobs,r private.gemini_chat_runs)
returns jsonb language sql stable security invoker set search_path='' as $$
  select jsonb_build_object('id',(j).id,'workspace_id',(j).workspace_id,'actor_id',(j).actor_id,
    'kind','gemini_chat','state',(j).state,'prompt',(r).prompt,'model_id',(r).model_id,
    'max_output',(r).max_output,'created_at',(j).created_at,'expires_at',(r).expires_at,
    'error_code',(j).error_code,'answer_state',
      case when (r).held_answer is null then 'not_available'
        when q.execution_state='settled' and q.cost_status='zero_verified' and receipt.id is not null then 'available'
        else 'accounting_pending' end,
    'answer',case when q.execution_state='settled' and q.cost_status='zero_verified' and receipt.id is not null
      then (r).held_answer else null end,
    'usage',case when q.execution_state='settled' and q.cost_status='zero_verified' and receipt.id is not null
      then jsonb_build_object('input_tokens',q.input_tokens,'output_tokens',q.output_tokens,'total_tokens',q.total_tokens,'cost_status','zero_verified')
      else null end)
  from (select 1) as singleton
  left join public.ai_free_quota_reservations q on q.request_id=(j).id and q.workspace_id=(j).workspace_id
    and q.user_id=(j).actor_id and q.account_id=(r).account_id and q.credential_id=(r).credential_id and q.model_id=(r).model_id
  left join private.gemini_zero_cost_receipts receipt on receipt.request_id=q.request_id
    and receipt.id=q.reconciliation_id and receipt.account_id=q.account_id and receipt.credential_id=q.credential_id
    and (receipt.input_tokens,receipt.output_tokens,receipt.total_tokens)=(q.input_tokens,q.output_tokens,q.total_tokens)
$$;
revoke all on function private.gemini_chat_projection(private.durable_jobs,private.gemini_chat_runs)
  from public,anon,authenticated,service_role;

create function private.submit_gemini_chat_impl(p_id uuid,p_workspace uuid,p_prompt text,p_max_output integer)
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
    or exists(select 1 from private.durable_jobs where workspace_id=p_workspace and actor_id=actor
      and kind='gemini_chat' and state in ('queued','running'))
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

create function private.read_gemini_chat_impl(p_id uuid,p_workspace uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); j private.durable_jobs%rowtype; r private.gemini_chat_runs%rowtype;
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor) then raise exception 'Forbidden' using errcode='42501'; end if;
  select * into j from private.durable_jobs where id=p_id and workspace_id=p_workspace and actor_id=actor and kind='gemini_chat';
  if not found then raise exception 'Forbidden' using errcode='42501'; end if;
  select * into r from private.gemini_chat_runs where id=p_id and expires_at>clock_timestamp();
  if not found then raise exception 'Forbidden' using errcode='42501'; end if;
  return private.gemini_chat_projection(j,r);
end $$;

create function private.list_gemini_chats_impl(p_workspace uuid)
returns jsonb language sql stable security definer set search_path='' as $$
  select coalesce(jsonb_agg(data order by created_at desc,id),'[]'::jsonb) from (
    select j.id,j.created_at,private.gemini_chat_projection(j,r) data
    from private.durable_jobs j join private.gemini_chat_runs r on r.id=j.id
    where j.workspace_id=p_workspace and j.actor_id=auth.uid() and j.kind='gemini_chat'
      and private.job_actor_allowed(j.workspace_id,j.actor_id) and r.expires_at>now()
    order by j.created_at desc,j.id limit 10
  ) bounded
$$;

create function private.gemini_chat_job_allowed(p_id uuid,p_worker uuid,p_fence bigint)
returns private.durable_jobs language plpgsql security definer set search_path='' as $$
declare j private.durable_jobs%rowtype;
begin
  select * into j from private.durable_jobs where id=p_id for update;
  if not found or j.kind<>'gemini_chat' or j.resource_id<>j.id or j.state<>'running'
    or j.worker_id is distinct from p_worker or j.fence is distinct from p_fence
    or j.lease_until<=clock_timestamp() or j.deadline<=clock_timestamp()
    or j.cancel_requested_at is not null or not private.job_actor_allowed(j.workspace_id,j.actor_id) then
    raise exception 'Lease lost' using errcode='42501';
  end if;
  return j;
end $$;
revoke all on function private.gemini_chat_job_allowed(uuid,uuid,bigint) from public,anon,authenticated,service_role;

create function private.read_gemini_chat_context_impl(p_id uuid,p_worker uuid,p_fence bigint)
returns jsonb language plpgsql security definer set search_path='' as $$
declare j private.durable_jobs%rowtype; r private.gemini_chat_runs%rowtype;
  a public.ai_free_accounts%rowtype; e public.ai_model_free_evidence%rowtype;
  g private.ai_gemini_project_attestations%rowtype; h public.ai_provider_account_health%rowtype;
  s public.ai_catalog_snapshots%rowtype; catalog_model jsonb; stamp timestamptz:=clock_timestamp();
begin
  j:=private.gemini_chat_job_allowed(p_id,p_worker,p_fence);
  select * into r from private.gemini_chat_runs where id=p_id and expires_at>stamp;
  if not found or not private.ai_gemini_owner_matches(r.account_id,r.credential_id,j.actor_id,j.workspace_id,r.model_id) then
    raise exception 'Gemini connection unavailable' using errcode='42501';
  end if;
  select * into a from public.ai_free_accounts where id=r.account_id and provider_id='gemini' and credential_id=r.credential_id for share;
  if not found or not a.enabled or not a.free_only_confirmed or not a.no_payment_required or not a.paid_overage_disabled
    or not a.auto_topup_disabled or a.verified_at is null or a.expires_at is null
    or a.credential_verified_at is null or a.credential_expires_at is null
    or a.quota_limit is null or a.quota_used>=a.quota_limit
    or private.ai_gemini_billing_expiry(a.id,r.credential_id,stamp) is null then raise exception 'Free evidence unavailable' using errcode='42501'; end if;
  select * into g from private.ai_gemini_project_attestations where account_id=a.id and credential_id=r.credential_id;
  if not found then raise exception 'Project evidence unavailable' using errcode='42501'; end if;
  select * into e from public.ai_model_free_evidence where account_id=a.id and model_id=r.model_id
    and endpoint='https://generativelanguage.googleapis.com/v1beta/'||r.model_id||':streamGenerateContent?alt=sse';
  if not found then raise exception 'Model evidence unavailable' using errcode='42501'; end if;
  select * into s from public.ai_catalog_snapshots where provider_id='gemini' order by discovered_at desc limit 1;
  if not found or s.discovered_at not between stamp-interval '15 minutes' and stamp then
    raise exception 'Catalog unavailable' using errcode='42501'; end if;
  select m.value into catalog_model from jsonb_array_elements(s.direct_catalog->'models') m(value)
    where m.value->>'providerModelId'=r.model_id and m.value->'reportedMethods' @> '["generateContent"]'::jsonb;
  if not found or jsonb_typeof(catalog_model->'inputTokenLimit') is distinct from 'number'
    or jsonb_typeof(catalog_model->'outputTokenLimit') is distinct from 'number' then
    raise exception 'Model capabilities unavailable' using errcode='42501'; end if;
  select * into h from public.ai_provider_account_health where account_id=a.id and provider_id='gemini' and credential_id=r.credential_id;
  if not found then raise exception 'Health unavailable' using errcode='42501'; end if;
  return jsonb_build_object('id',j.id,'workspace_id',j.workspace_id,'actor_id',j.actor_id,
    'prompt',r.prompt,'model_id',r.model_id,'max_output',r.max_output,
    'catalog_input_limit',catalog_model->'inputTokenLimit','catalog_output_limit',catalog_model->'outputTokenLimit',
    'remaining_requests',a.quota_limit-a.quota_used,
    'account',jsonb_build_object('account_id',a.id,'provider_id',a.provider_id,'enabled',a.enabled,
      'free_only_confirmed',a.free_only_confirmed,'no_payment_required',a.no_payment_required,
      'paid_overage_disabled',a.paid_overage_disabled,'auto_topup_disabled',a.auto_topup_disabled,
      'verified_at',a.verified_at,'expires_at',a.expires_at,'credential_id',a.credential_id,
      'credential_verified_at',a.credential_verified_at,'credential_expires_at',a.credential_expires_at,
      'gemini_project',jsonb_build_object('account_id',g.account_id,'credential_id',g.credential_id,
        'billing_disabled',g.billing_disabled,'verified_at',g.verified_at,'expires_at',g.expires_at)),
    'evidence',jsonb_build_object('provider_id','gemini','account_id',e.account_id,'model_id',e.model_id,
      'catalog_discovered_at',s.discovered_at,'zero_price_candidate',false,'access_class',e.access_class,
      'enabled',e.enabled,'callable_verified',e.callable_verified,'pricing_zero',e.pricing_zero,
      'terms_approved',e.terms_approved,'data_policy_approved',e.data_policy_approved,
      'verified_at',e.verified_at,'expires_at',e.expires_at),
    'health',(to_jsonb(h)-'account_id'-'provider_id')||jsonb_build_object('scope',jsonb_build_object('account_id',h.account_id,'provider_id',h.provider_id)));
end $$;

-- The held answer is written only after confirmed provider usage and an
-- ambiguous (unknown cost) settlement. Never store it in generic job result.
create function private.hold_gemini_chat_answer_impl(p_id uuid,p_worker uuid,p_fence bigint,p_answer text,
  p_finish text,p_input bigint,p_output bigint,p_total bigint)
returns text language plpgsql security definer set search_path='' as $$
declare j private.durable_jobs%rowtype; r private.gemini_chat_runs%rowtype; q public.ai_free_quota_reservations%rowtype; outcome text;
begin
  j:=private.gemini_chat_job_allowed(p_id,p_worker,p_fence);
  if j.effect_started_at is null or p_answer is null or octet_length(p_answer) not between 1 and 12000
    or p_finish is null or p_finish not in ('stop','length') or num_nonnulls(p_input,p_output,p_total)<>3
    or p_input<0 or p_output<1 or p_total<greatest(p_input,p_output) or p_total>1000000 then
    raise exception 'Invalid held result' using errcode='22023';
  end if;
  select * into r from private.gemini_chat_runs where id=p_id and held_answer is null and expires_at>clock_timestamp() for update;
  if not found or p_output>r.max_output or not private.ai_gemini_owner_matches(r.account_id,r.credential_id,j.actor_id,j.workspace_id,r.model_id) then
    raise exception 'Result unavailable' using errcode='42501'; end if;
  select * into q from public.ai_free_quota_reservations where request_id=p_id for share;
  if not found or (q.account_id,q.credential_id,q.model_id,q.workspace_id,q.user_id,q.input_tokens,q.output_tokens,q.total_tokens,
      q.execution_state,q.cost_status) is distinct from
    (r.account_id,r.credential_id,r.model_id,j.workspace_id,j.actor_id,p_input,p_output,p_total,'ambiguous','unknown')
    or (select count(*) from private.ai_scoped_quota_charges where request_id=p_id and token_ceiling>=p_total)<>4 then
    raise exception 'Accounting outcome unavailable' using errcode='42501';
  end if;
  update private.gemini_chat_runs set held_answer=p_answer,finish_reason=p_finish,held_at=clock_timestamp() where id=p_id;
  outcome:=private.finish_durable_job_impl(p_id,p_worker,p_fence,'succeeded',jsonb_build_object('answer_state','accounting_pending'),null);
  if outcome<>'SUCCEEDED' then raise exception 'Lease lost at result commit' using errcode='42501'; end if;
  return outcome;
end $$;

-- One independent receipt, restricted to an operator login outside the API and
-- runtime roles. Evidence must be obtained from the actual billing/usage
-- authority and retained outside Git. A digest is provenance, not verification
-- by itself; this SQL records an explicit trusted operator attestation.
create function private.reconcile_gemini_chat(p_id uuid,p_receipt uuid,p_project text,p_evidence_sha256 text,
  p_verified_at timestamptz,p_input bigint,p_output bigint,p_total bigint)
returns text language plpgsql security definer set search_path='' as $$
declare j private.durable_jobs%rowtype; r private.gemini_chat_runs%rowtype;
  q public.ai_free_quota_reservations%rowtype; receipt private.gemini_zero_cost_receipts%rowtype;
  stamp timestamptz:=clock_timestamp();
begin
  if not pg_catalog.pg_has_role(session_user,'thinkframe_gemini_reconciler','member') then
    raise exception 'Independent reconciliation identity required' using errcode='42501'; end if;
  if p_id is null or p_receipt is null or p_project is null or p_project !~ '^[0-9]{6,20}$'
    or p_evidence_sha256 is null or p_evidence_sha256 !~ '^[0-9a-f]{64}$'
    or p_verified_at is null or not isfinite(p_verified_at) or p_verified_at>stamp
    or num_nonnulls(p_input,p_output,p_total)<>3 or p_input<0 or p_output<1 or p_output>512
    or p_total<greatest(p_input,p_output) or p_total>1000000 then
    raise exception 'Invalid receipt' using errcode='22023'; end if;
  select * into j from private.durable_jobs where id=p_id and kind='gemini_chat' and state='succeeded' for update;
  if not found or not private.job_actor_allowed(j.workspace_id,j.actor_id) then raise exception 'Run unavailable' using errcode='42501'; end if;
  select * into r from private.gemini_chat_runs where id=p_id and held_answer is not null and expires_at>stamp for update;
  if not found or p_verified_at<r.held_at then raise exception 'Held response unavailable' using errcode='42501'; end if;
  perform 1 from public.ai_free_accounts where id=r.account_id and provider_id='gemini' for update;
  if not found then raise exception 'Account unavailable' using errcode='42501'; end if;
  select * into q from public.ai_free_quota_reservations where request_id=p_id for update;
  if not found or (q.account_id,q.credential_id,q.model_id,q.workspace_id,q.user_id,q.input_tokens,q.output_tokens,q.total_tokens)
    is distinct from (r.account_id,r.credential_id,r.model_id,j.workspace_id,j.actor_id,p_input,p_output,p_total) then
    raise exception 'Receipt binding mismatch' using errcode='42501'; end if;
  select * into receipt from private.gemini_zero_cost_receipts where request_id=p_id;
  if found then
    if (receipt.id,receipt.project_number,receipt.evidence_sha256,receipt.verified_at,receipt.input_tokens,receipt.output_tokens,receipt.total_tokens)
      is distinct from (p_receipt,p_project,p_evidence_sha256,p_verified_at,p_input,p_output,p_total)
      or q.execution_state<>'settled' or q.cost_status<>'zero_verified' or q.reconciliation_id<>p_receipt then
      raise exception 'Receipt conflict' using errcode='23505'; end if;
    return 'ALREADY_SETTLED';
  end if;
  if q.execution_state<>'ambiguous' or q.cost_status<>'unknown'
    or not private.ai_gemini_owner_matches(r.account_id,r.credential_id,j.actor_id,j.workspace_id,r.model_id)
    or not exists(select 1 from private.ai_gemini_project_attestations where account_id=r.account_id
       and credential_id=r.credential_id and project_number=p_project and billing_disabled)
    or (select count(*) from private.ai_scoped_quota_charges where request_id=p_id and token_ceiling>=p_total)<>4 then
    raise exception 'Verified free reconciliation unavailable' using errcode='42501';
  end if;
  insert into private.gemini_zero_cost_receipts(id,request_id,account_id,credential_id,project_number,
    evidence_sha256,verified_at,input_tokens,output_tokens,total_tokens)
    values(p_receipt,p_id,r.account_id,r.credential_id,p_project,p_evidence_sha256,p_verified_at,p_input,p_output,p_total);
  update public.ai_free_quota_reservations set execution_state='settled',cost_status='zero_verified',
    reconciliation_id=p_receipt,lifecycle_updated_at=stamp where request_id=p_id;
  insert into public.audit_events(actor_user_id,workspace_id,event_type,metadata)
    values(null,j.workspace_id,'ai.gemini.zero_cost_verified',jsonb_build_object('requestId',p_id,
      'receiptId',p_receipt,'evidenceSha256',p_evidence_sha256));
  return 'SETTLED';
end $$;
revoke all on function private.reconcile_gemini_chat(uuid,uuid,text,text,timestamptz,bigint,bigint,bigint)
  from public,anon,authenticated,service_role,thinkframe_runtime_reader,thinkframe_byok_writer,thinkframe_gemini_reconciler;
grant execute on function private.reconcile_gemini_chat(uuid,uuid,text,text,timestamptz,bigint,bigint,bigint) to thinkframe_gemini_reconciler;

create function private.forget_gemini_chat_impl(p_id uuid,p_workspace uuid)
returns boolean language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); j private.durable_jobs%rowtype;
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor) then raise exception 'Forbidden' using errcode='42501'; end if;
  select * into j from private.durable_jobs where id=p_id and workspace_id=p_workspace and actor_id=actor and kind='gemini_chat' for update;
  if not found then raise exception 'Forbidden' using errcode='42501'; end if;
  if j.state in ('queued','running') then raise exception 'Active run' using errcode='23505'; end if;
  delete from private.durable_jobs where id=p_id;
  -- Reservation, usage receipt and audit are retained independently.
  return found;
end $$;

create function private.purge_expired_gemini_chats_impl(p_limit integer)
returns integer language plpgsql security definer set search_path='' as $$
declare n integer;
begin
  if p_limit is null or p_limit not between 1 and 100 then raise exception 'Invalid batch' using errcode='22023'; end if;
  with expired as (
    select j.id from private.durable_jobs j join private.gemini_chat_runs r on r.id=j.id
    where r.expires_at<=clock_timestamp() and j.kind='gemini_chat' and j.state not in ('queued','running')
    order by r.expires_at,j.id limit p_limit for update of j skip locked
  ) delete from private.durable_jobs j using expired e where j.id=e.id;
  get diagnostics n=row_count;
  return n;
end $$;

revoke all on function private.submit_gemini_chat_impl(uuid,uuid,text,integer) from public,anon,authenticated,service_role;
grant execute on function private.submit_gemini_chat_impl(uuid,uuid,text,integer) to authenticated;
create function public.submit_gemini_chat(p_id uuid,p_workspace uuid,p_prompt text,p_max_output integer) returns jsonb
language sql security invoker set search_path='' as $$ select private.submit_gemini_chat_impl(p_id,p_workspace,p_prompt,p_max_output) $$;
revoke all on function public.submit_gemini_chat(uuid,uuid,text,integer) from public,anon,authenticated,service_role;
grant execute on function public.submit_gemini_chat(uuid,uuid,text,integer) to authenticated;
revoke all on function private.read_gemini_chat_impl(uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function private.read_gemini_chat_impl(uuid,uuid) to authenticated;
create function public.read_gemini_chat(p_id uuid,p_workspace uuid) returns jsonb
language sql security invoker set search_path='' as $$ select private.read_gemini_chat_impl(p_id,p_workspace) $$;
revoke all on function public.read_gemini_chat(uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function public.read_gemini_chat(uuid,uuid) to authenticated;
revoke all on function private.list_gemini_chats_impl(uuid) from public,anon,authenticated,service_role;
grant execute on function private.list_gemini_chats_impl(uuid) to authenticated;
create function public.list_gemini_chats(p_workspace uuid) returns jsonb
language sql security invoker set search_path='' as $$ select private.list_gemini_chats_impl(p_workspace) $$;
revoke all on function public.list_gemini_chats(uuid) from public,anon,authenticated,service_role;
grant execute on function public.list_gemini_chats(uuid) to authenticated;
revoke all on function private.read_gemini_chat_context_impl(uuid,uuid,bigint) from public,anon,authenticated,service_role;
grant execute on function private.read_gemini_chat_context_impl(uuid,uuid,bigint) to service_role;
create function public.read_gemini_chat_context(p_id uuid,p_worker uuid,p_fence bigint) returns jsonb
language sql security invoker set search_path='' as $$ select private.read_gemini_chat_context_impl(p_id,p_worker,p_fence) $$;
revoke all on function public.read_gemini_chat_context(uuid,uuid,bigint) from public,anon,authenticated,service_role;
grant execute on function public.read_gemini_chat_context(uuid,uuid,bigint) to service_role;
revoke all on function private.hold_gemini_chat_answer_impl(uuid,uuid,bigint,text,text,bigint,bigint,bigint) from public,anon,authenticated,service_role;
grant execute on function private.hold_gemini_chat_answer_impl(uuid,uuid,bigint,text,text,bigint,bigint,bigint) to service_role;
create function public.hold_gemini_chat_answer(p_id uuid,p_worker uuid,p_fence bigint,p_answer text,p_finish text,p_input bigint,p_output bigint,p_total bigint) returns text
language sql security invoker set search_path='' as $$ select private.hold_gemini_chat_answer_impl(p_id,p_worker,p_fence,p_answer,p_finish,p_input,p_output,p_total) $$;
revoke all on function public.hold_gemini_chat_answer(uuid,uuid,bigint,text,text,bigint,bigint,bigint) from public,anon,authenticated,service_role;
grant execute on function public.hold_gemini_chat_answer(uuid,uuid,bigint,text,text,bigint,bigint,bigint) to service_role;
revoke all on function private.forget_gemini_chat_impl(uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function private.forget_gemini_chat_impl(uuid,uuid) to authenticated;
create function public.forget_gemini_chat(p_id uuid,p_workspace uuid) returns boolean
language sql security invoker set search_path='' as $$ select private.forget_gemini_chat_impl(p_id,p_workspace) $$;
revoke all on function public.forget_gemini_chat(uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function public.forget_gemini_chat(uuid,uuid) to authenticated;
revoke all on function private.purge_expired_gemini_chats_impl(integer) from public,anon,authenticated,service_role;
grant execute on function private.purge_expired_gemini_chats_impl(integer) to service_role;
create function public.purge_expired_gemini_chats(p_limit integer) returns integer
language sql security invoker set search_path='' as $$ select private.purge_expired_gemini_chats_impl(p_limit) $$;
revoke all on function public.purge_expired_gemini_chats(integer) from public,anon,authenticated,service_role;
grant execute on function public.purge_expired_gemini_chats(integer) to service_role;

create or replace function private.read_ai_workspace_usage_impl(
  p_workspace_id uuid, p_organization_id uuid,
  p_from timestamptz, p_to timestamptz, p_limit integer,
  p_before_reserved_at timestamptz, p_before_id uuid
) returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_actor uuid := auth.uid();
  v_count bigint;
  v_result jsonb;
begin
  if v_actor is null or not exists (
    select 1
    from public.workspaces w
    join public.workspace_members m on m.workspace_id = w.id
    where w.id = p_workspace_id and m.user_id = v_actor
      and m.status = 'active' and m.role in ('owner', 'admin')
      and (p_organization_id is null or
           (w.kind = 'organization' and w.organization_id = p_organization_id))
  ) then
    raise exception 'Forbidden' using errcode = '42501';
  end if;

  if p_from is null or p_to is null or not isfinite(p_from) or not isfinite(p_to)
    or p_to <= p_from or p_to - p_from > interval '31 days'
    or p_limit is null or p_limit not between 1 and 100
    or (p_before_reserved_at is null) <> (p_before_id is null)
    or (p_before_reserved_at is not null and
        (not isfinite(p_before_reserved_at) or p_before_reserved_at < p_from or p_before_reserved_at >= p_to))
  then
    raise exception 'Invalid usage filters' using errcode = '22023';
  end if;

  -- Counts are exact within a bounded reservation-origin cohort; they are
  -- current lifecycle states, not transition-event counts or historical as-of
  -- snapshots. Never silently truncate a larger cohort.
  with scoped as materialized (
    select q.request_id, q.reserved_at, q.lifecycle_updated_at, q.execution_state,
           case when q.execution_state = 'settled' then q.input_tokens end as input_tokens,
           case when q.execution_state = 'settled' then q.output_tokens end as output_tokens,
           case when q.execution_state = 'settled' then q.total_tokens end as total_tokens,
           case when q.execution_state = 'settled' then q.cost_status else 'unknown' end as cost_status
    from public.ai_free_quota_reservations q
    where q.workspace_id = p_workspace_id and q.reserved_at >= p_from and q.reserved_at < p_to
    order by q.reserved_at desc, q.request_id desc
    limit 10001
  ), totals as (
    select count(*) as total,
      count(*) filter (where execution_state = 'legacy_reserved') as legacy_reserved,
      count(*) filter (where execution_state = 'reserved') as reserved,
      count(*) filter (where execution_state = 'claimed') as claimed,
      count(*) filter (where execution_state = 'cancelled') as cancelled,
      count(*) filter (where execution_state = 'expired') as expired,
      count(*) filter (where execution_state = 'ambiguous') as ambiguous,
      count(*) filter (where execution_state = 'settled') as settled,
      bool_and(cost_status='zero_reported') filter (where execution_state='settled') as all_reported,
      bool_and(cost_status='zero_verified') filter (where execution_state='settled') as all_verified,
      sum(input_tokens) as input_tokens, sum(output_tokens) as output_tokens,
      sum(total_tokens) as total_tokens
    from scoped
  ), candidates as materialized (
    select * from scoped
    where p_before_reserved_at is null or
      (reserved_at, request_id) < (p_before_reserved_at, p_before_id)
    order by reserved_at desc, request_id desc limit p_limit + 1
  ), page as materialized (
    select * from candidates order by reserved_at desc, request_id desc limit p_limit
  )
  select totals.total, jsonb_build_object(
    'workspace_id', p_workspace_id,
    'organization_id', p_organization_id,
    'from_reserved_at', p_from,
    'to_reserved_at', p_to,
    'counts', jsonb_build_object(
      'total', totals.total, 'legacy_reserved', totals.legacy_reserved,
      'reserved', totals.reserved, 'claimed', totals.claimed,
      'cancelled', totals.cancelled, 'expired', totals.expired,
      'ambiguous', totals.ambiguous, 'settled', totals.settled
    ),
    'settled_usage', case when totals.settled > 0 then jsonb_build_object(
      'input_tokens', totals.input_tokens::text,
      'output_tokens', totals.output_tokens::text,
      'total_tokens', totals.total_tokens::text,
      'cost_status', case when totals.all_reported then 'zero_reported' when totals.all_verified then 'zero_verified' else 'zero_mixed' end
    ) else null end,
    -- The existing account-wide cap is not a workspace allocation. Do not
    -- expose cross-workspace account usage or mislabel a global cap.
    'quota_limit', null,
    'history', (select coalesce(jsonb_agg(jsonb_build_object(
      'request_id', request_id, 'reserved_at', reserved_at,
      'lifecycle_updated_at', lifecycle_updated_at, 'execution_state', execution_state,
      'input_tokens', input_tokens::text, 'output_tokens', output_tokens::text,
      'total_tokens', total_tokens::text, 'cost_status', cost_status
    ) order by reserved_at desc, request_id desc), '[]'::jsonb) from page),
    'next_cursor', case when (select count(*) from candidates) > p_limit then
      (select jsonb_build_object('reserved_at', reserved_at, 'id', request_id)
       from page order by reserved_at, request_id limit 1)
      else null end
  ) into v_count, v_result from totals;

  if v_count > 10000 then
    raise exception 'Narrow the usage date range' using errcode = '22023';
  end if;
  return v_result;
end;
$$;

commit;
