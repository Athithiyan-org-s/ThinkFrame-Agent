begin;
create extension if not exists pgtap with schema extensions;
select plan(49);

select ok(not has_table_privilege('service_role','private.ai_gemini_project_attestations','insert'),'backend cannot fabricate project proof');
select ok(not has_table_privilege('service_role','private.ai_gemini_project_attestations','update'),'backend cannot renew billing proof');
select ok(not has_table_privilege('authenticated','private.ai_gemini_project_attestations','select'),'users cannot read project proof');
select ok(not has_function_privilege('authenticated','private.reserve_ai_gemini_execution(uuid,uuid,uuid,text,uuid,uuid)','execute'),'users cannot reserve via private helper');

insert into auth.users(id,email,email_confirmed_at,raw_user_meta_data) values
 ('b1b1b1b1-b1b1-41b1-81b1-b1b1b1b1b1b1','gemini-owner@example.test',now(),'{}'),
 ('b2b2b2b2-b2b2-42b2-82b2-b2b2b2b2b2b2','gemini-other@example.test',null,'{}');
insert into public.ai_free_accounts(id,provider_id)
values('b3b3b3b3-b3b3-43b3-83b3-b3b3b3b3b3b3','gemini');
create temp table gemini_test_binding(id uuid primary key);
insert into gemini_test_binding select private.bind_ai_vault_credential(
 'b3b3b3b3-b3b3-43b3-83b3-b3b3b3b3b3b3',vault.create_secret('synthetic-gemini-test-only'));
select ok(private.verify_ai_vault_credential('b3b3b3b3-b3b3-43b3-83b3-b3b3b3b3b3b3',
 (select id from gemini_test_binding),clock_timestamp(),clock_timestamp()+interval '1 hour'),'operator verifies fixture binding');
grant select on gemini_test_binding to service_role;
-- Explicit owner/model binding for existing synthetic runtime tests.
insert into private.ai_gemini_owner_connections(user_id,workspace_id,account_id,credential_id,model_id,revision)
select 'b1b1b1b1-b1b1-41b1-81b1-b1b1b1b1b1b1',id,'b3b3b3b3-b3b3-43b3-83b3-b3b3b3b3b3b3',
 (select id from gemini_test_binding),'models/gemini-fixture',1
from public.workspaces where created_by='b1b1b1b1-b1b1-41b1-81b1-b1b1b1b1b1b1' and kind='personal';

update public.ai_free_accounts set enabled=true,free_only_confirmed=true,no_payment_required=true,
 paid_overage_disabled=true,auto_topup_disabled=true,verified_at=now(),expires_at=now()+interval '1 hour',
 quota_start=now()-interval '1 minute',quota_end=now()+interval '1 hour',quota_limit=3
 where id='b3b3b3b3-b3b3-43b3-83b3-b3b3b3b3b3b3';

create function pg_temp.direct_fixture(provider text,model text, stamp timestamptz default now()) returns jsonb language sql security invoker as $$
 select jsonb_build_object('providerId',provider,'discoveredAt',stamp,'totalDiscovered',1,
   'verifiedHostedFree',0,'zeroPriceCandidates',0,'models',jsonb_build_array(jsonb_build_object(
     'providerId',provider,'providerModelId',model,'displayName','Synthetic direct model',
     'discoveredAt',stamp,'evidenceUrl',case provider when 'gemini' then 'https://generativelanguage.googleapis.com/v1beta/models' when 'deepseek' then 'https://api.deepseek.com/models' else 'https://api.groq.com/openai/v1/models' end,
     'inputModalities','[]'::jsonb,'outputModalities','[]'::jsonb,'reportedMethods','[]'::jsonb,
     'contextWindow',null,'inputTokenLimit',null,'outputTokenLimit',128,'accessClass','unknown',
     'verificationStatus','unknown','commercialUse','unknown','paymentMethodRequired','unknown',
     'freeEligible',false,'catalogZeroPriceCandidate',false)))
$$;

create function pg_temp.gemini_scoped(n integer, ceiling bigint default 100, claim boolean default false,
 actor uuid default 'b1b1b1b1-b1b1-41b1-81b1-b1b1b1b1b1b1')
returns text language plpgsql security invoker as $$
declare
  r uuid:=('b4000000-0000-4000-8000-'||lpad(n::text,12,'0'))::uuid;
  c uuid;
  w uuid;
begin
  select id into c from gemini_test_binding;
  select id into w from public.workspaces where created_by='b1b1b1b1-b1b1-41b1-81b1-b1b1b1b1b1b1' and kind='personal';
  if claim then
    return public.claim_ai_scoped_execution(r,'b3b3b3b3-b3b3-43b3-83b3-b3b3b3b3b3b3',c,'models/gemini-fixture',w,actor,ceiling);
  end if;
  return public.reserve_ai_scoped_execution(r,'b3b3b3b3-b3b3-43b3-83b3-b3b3b3b3b3b3',c,'models/gemini-fixture',w,actor,ceiling);
end;
$$;
create function pg_temp.gemini_settle(n integer, cost text) returns text language sql security invoker as $$
 select public.transition_ai_free_execution(('b4000000-0000-4000-8000-'||lpad(n::text,12,'0'))::uuid,
 'b3b3b3b3-b3b3-43b3-83b3-b3b3b3b3b3b3',(select id from gemini_test_binding),'models/gemini-fixture',
 (select id from public.workspaces where created_by='b1b1b1b1-b1b1-41b1-81b1-b1b1b1b1b1b1' and kind='personal'),
 'b1b1b1b1-b1b1-41b1-81b1-b1b1b1b1b1b1','settle',2,1,3,cost)
$$;

set local role service_role;
select lives_ok($q$select public.store_ai_direct_catalog_snapshot(jsonb_set(
 pg_temp.direct_fixture('gemini','models/gemini-fixture'),'{models,0,reportedMethods}','["generateContent"]'::jsonb))$q$,'Gemini catalog persisted with normalized identity');
select ok((select not zero_price_candidate from public.ai_model_registry where model_id='models/gemini-fixture'),'catalog identity does not grant zero pricing');
select is(pg_temp.gemini_scoped(1),'SCOPED_QUOTA_NOT_CONFIGURED','no default quota limits');
reset role;

insert into private.ai_scoped_quota_windows(scope_kind,scope_key,window_start,window_end,request_limit,token_limit)
values ('provider','gemini',now()-interval '1 minute',now()+interval '1 hour',3,500),
 ('model','gemini:models/gemini-fixture',now()-interval '1 minute',now()+interval '1 hour',3,300),
 ('user','b1b1b1b1-b1b1-41b1-81b1-b1b1b1b1b1b1',now()-interval '1 minute',now()+interval '1 hour',3,500);
insert into private.ai_scoped_quota_windows(scope_kind,scope_key,window_start,window_end,request_limit,token_limit)
select 'workspace',id::text,now()-interval '1 minute',now()+interval '1 hour',3,500
from public.workspaces where created_by='b1b1b1b1-b1b1-41b1-81b1-b1b1b1b1b1b1' and kind='personal';
set local role service_role;
select is(pg_temp.gemini_scoped(1),'FREE_PROVIDER_NOT_VERIFIED','metadata plus account flags are insufficient');
reset role;

insert into private.ai_gemini_project_attestations(account_id,credential_id,project_number,billing_disabled,verified_at,expires_at)
values('b3b3b3b3-b3b3-43b3-83b3-b3b3b3b3b3b3',(select id from gemini_test_binding),
 '123456789012',false,clock_timestamp(),clock_timestamp()+interval '30 minutes');
set local role service_role;
select is(pg_temp.gemini_scoped(1),'FREE_PROVIDER_NOT_VERIFIED','billing-enabled project denied');
reset role;
update private.ai_gemini_project_attestations set billing_disabled=true
where account_id='b3b3b3b3-b3b3-43b3-83b3-b3b3b3b3b3b3';
set local role service_role;
select is(pg_temp.gemini_scoped(1),'FREE_PROVIDER_NOT_VERIFIED','billing proof alone is not model entitlement');
insert into public.ai_model_free_evidence(account_id,model_id,access_class,enabled,callable_verified,
 pricing_zero,terms_approved,data_policy_approved,endpoint,evidence_url,verified_at,expires_at)
values('b3b3b3b3-b3b3-43b3-83b3-b3b3b3b3b3b3','models/gemini-fixture','limited_free',true,true,true,true,true,
 'https://generativelanguage.googleapis.com/v1beta/models/gemini-fixture:streamGenerateContent?alt=sse',
 'https://ai.google.dev/gemini-api/docs/pricing',now(),now()+interval '1 hour');
select is(public.reserve_ai_free_execution('b4000000-0000-4000-8000-000000000099',
 'b3b3b3b3-b3b3-43b3-83b3-b3b3b3b3b3b3',(select id from gemini_test_binding),'models/gemini-fixture',
 (select id from public.workspaces where created_by='b1b1b1b1-b1b1-41b1-81b1-b1b1b1b1b1b1' and kind='personal'),
 'b1b1b1b1-b1b1-41b1-81b1-b1b1b1b1b1b1'),'FREE_PROVIDER_NOT_VERIFIED','Gemini cannot bypass scopes using legacy reserve');
select is(pg_temp.gemini_scoped(1,100,false,'b2b2b2b2-b2b2-42b2-82b2-b2b2b2b2b2b2'),'FORBIDDEN','wrong tenant denied');
select is(pg_temp.gemini_scoped(1),'RESERVED','fresh project and model evidence use shared ledger');
select is(pg_temp.gemini_scoped(1),'ALREADY_RESERVED','same reservation is idempotent');
select is((select count(*) from private.ai_scoped_quota_charges),4::bigint,'one charge for each scope');
select is(pg_temp.gemini_scoped(1,101,true),'SCOPED_QUOTA_NOT_CONFIGURED','claim cannot change token ceiling');
reset role;

update private.ai_gemini_project_attestations set billing_disabled=false
where account_id='b3b3b3b3-b3b3-43b3-83b3-b3b3b3b3b3b3';
set local role service_role;
select is(pg_temp.gemini_scoped(1,100,true),'FREE_PROVIDER_NOT_VERIFIED','claim rechecks revoked billing status');
reset role;
update private.ai_gemini_project_attestations set billing_disabled=true
where account_id='b3b3b3b3-b3b3-43b3-83b3-b3b3b3b3b3b3';
set local role authenticated;
set local request.jwt.claim.sub = 'b1b1b1b1-b1b1-41b1-81b1-b1b1b1b1b1b1';
do $fixture$
begin
  perform public.submit_authorized_gemini(
    'b4000000-0000-4000-8000-000000000001',
    (select id from public.workspaces where created_by=auth.uid() and kind='personal'),
    'Synthetic scoped execution 1',16,'models/gemini-fixture',true);
end $fixture$;
reset role;
set local role service_role;
do $fixture$
declare job jsonb;
begin
  job:=public.claim_durable_job('b5000000-0000-4000-8000-000000000001',60,array['gemini_chat']);
  if job->>'id' is distinct from 'b4000000-0000-4000-8000-000000000001' then
    raise exception 'Expected synthetic Gemini job';
  end if;
end $fixture$;
select is(pg_temp.gemini_scoped(1,100,true),'CLAIMED','claim with fresh evidence and scopes');
select is(pg_temp.gemini_settle(1,'zero_reported'),'INVALID_REQUEST','Gemini cannot invent reported-zero cost');
select is(pg_temp.gemini_settle(1,'unknown'),'AMBIGUOUS','token counts with unknown cost remain ambiguous');
select is(pg_temp.gemini_scoped(2,201),'FREE_CAPACITY_EXHAUSTED','model token cap enforced');
select is(pg_temp.gemini_scoped(2),'RESERVED','second reservation accepted');
select is((select quota_used from public.ai_free_accounts where id='b3b3b3b3-b3b3-43b3-83b3-b3b3b3b3b3b3'),2,'account and scope counters preserve denials');
reset role;

-- Private runtime broker privileges and one-shot claim. The key here is a
-- rollback-scoped synthetic fixture, never a real stored provider credential.
select ok(not has_function_privilege('anon','private.claim_ai_gemini_vault_credential(uuid,uuid,uuid,text,uuid,uuid,bigint)','execute'),'anonymous cannot release runtime credentials');
select ok(not has_function_privilege('authenticated','private.claim_ai_gemini_vault_credential(uuid,uuid,uuid,text,uuid,uuid,bigint)','execute'),'ordinary caller cannot release runtime credentials');
select ok(not has_function_privilege('service_role','private.claim_ai_gemini_vault_credential(uuid,uuid,uuid,text,uuid,uuid,bigint)','execute'),'Data API service role cannot release runtime credentials');
select ok(not has_function_privilege('thinkframe_catalog_reader','private.claim_ai_gemini_vault_credential(uuid,uuid,uuid,text,uuid,uuid,bigint)','execute'),'catalog role cannot use inference credential broker');
select ok(has_function_privilege('thinkframe_runtime_reader','private.claim_ai_gemini_vault_credential(uuid,uuid,uuid,text,uuid,uuid,bigint)','execute'),'runtime group can invoke narrow claim boundary');
select ok(not has_table_privilege('thinkframe_runtime_reader','vault.decrypted_secrets','select'),'runtime group cannot enumerate Vault secrets');
select ok(not has_function_privilege('thinkframe_runtime_reader','private.read_ai_vault_credential(uuid,uuid,text)','execute'),'runtime group cannot bypass claim using raw resolver');
select ok((select not rolcanlogin and not rolsuper and not rolbypassrls and not rolcreaterole from pg_catalog.pg_roles where rolname='thinkframe_runtime_reader'),'runtime group has no login or elevated role attributes');
select ok(not pg_has_role('service_role','thinkframe_runtime_reader','member'),'no service role membership seeded');

create function pg_temp.gemini_broker(n integer, ceiling bigint default 100,
 actor uuid default 'b1b1b1b1-b1b1-41b1-81b1-b1b1b1b1b1b1')
returns jsonb language sql security invoker as $$
 select private.claim_ai_gemini_vault_credential(
 ('b4000000-0000-4000-8000-'||lpad(n::text,12,'0'))::uuid,
 'b3b3b3b3-b3b3-43b3-83b3-b3b3b3b3b3b3',(select id from gemini_test_binding),'models/gemini-fixture',
 (select id from public.workspaces where created_by='b1b1b1b1-b1b1-41b1-81b1-b1b1b1b1b1b1' and kind='personal'),
 actor,ceiling)
$$;

set local role service_role;
do $fixture$
begin
  if public.finish_durable_job('b4000000-0000-4000-8000-000000000001',
    'b5000000-0000-4000-8000-000000000001',1,'failed',null,'SYNTHETIC_END') is distinct from 'FAILED' then
    raise exception 'Expected first synthetic job to finish';
  end if;
end $fixture$;
reset role;
set local role authenticated;
set local request.jwt.claim.sub = 'b1b1b1b1-b1b1-41b1-81b1-b1b1b1b1b1b1';
do $fixture$
begin
  perform public.submit_authorized_gemini(
    'b4000000-0000-4000-8000-000000000003',
    (select id from public.workspaces where created_by=auth.uid() and kind='personal'),
    'Synthetic scoped execution 3',16,'models/gemini-fixture',true);
end $fixture$;
reset role;
set local role service_role;
do $fixture$
declare job jsonb;
begin
  job:=public.claim_durable_job('b5000000-0000-4000-8000-000000000001',60,array['gemini_chat']);
  if job->>'id' is distinct from 'b4000000-0000-4000-8000-000000000003' then
    raise exception 'Expected synthetic Gemini job';
  end if;
end $fixture$;
select is(pg_temp.gemini_scoped(3),'RESERVED','third reservation available for private broker');
reset role;
select is(pg_temp.gemini_broker(3),null::jsonb,'missing health prevents credential release');
set local role service_role;
select is(public.compare_and_swap_ai_account_health('b3b3b3b3-b3b3-43b3-83b3-b3b3b3b3b3b3',0,
 jsonb_build_object('account_id','b3b3b3b3-b3b3-43b3-83b3-b3b3b3b3b3b3','provider_id','gemini',
 'credential_id',(select id from gemini_test_binding),'revision',1,'observed_at',clock_timestamp(),
 'last_successful',true,'failures',0,'circuit_until',null,'rate_limit_until',null,
 'rate_limit_unknown',false,'review_reason',null)),'SAVED','synthetic healthy snapshot available');
reset role;
select is(pg_temp.gemini_broker(3,101),null::jsonb,'wrong scoped token ceiling cannot release key');
select is(pg_temp.gemini_broker(3,100,'b2b2b2b2-b2b2-42b2-82b2-b2b2b2b2b2b2'),null::jsonb,'wrong tenant cannot release key');
update private.ai_gemini_project_attestations set billing_disabled=false
where account_id='b3b3b3b3-b3b3-43b3-83b3-b3b3b3b3b3b3';
select is(pg_temp.gemini_broker(3),null::jsonb,'changed billing status blocks key release');
update private.ai_gemini_project_attestations set billing_disabled=true
where account_id='b3b3b3b3-b3b3-43b3-83b3-b3b3b3b3b3b3';
select is((select execution_state from public.ai_free_quota_reservations where request_id='b4000000-0000-4000-8000-000000000003'),'reserved','denials do not consume the claim');
create temp table gemini_release_fixture as select pg_temp.gemini_broker(3) as grant_result;
select ok((select grant_result->>'secret'='synthetic-gemini-test-only' and grant_result->>'provider_id'='gemini'
 and grant_result->>'request_id'='b4000000-0000-4000-8000-000000000003'
 and grant_result->>'credential_id'=(select id::text from gemini_test_binding)
 and (grant_result->>'token_ceiling')::bigint=100 and (grant_result->>'claimed_until')::timestamptz>clock_timestamp()
 from gemini_release_fixture),'private claim releases only bound fixture key with current lease');
select is((select execution_state from public.ai_free_quota_reservations where request_id='b4000000-0000-4000-8000-000000000003'),'claimed','release and scoped claim commit together');
select is(pg_temp.gemini_broker(3),null::jsonb,'duplicate claim cannot retrieve credential again');
select is((select count(*) from public.audit_events where event_type='ai.runtime_credential_claimed'
 and metadata->>'requestId'='b4000000-0000-4000-8000-000000000003'),1::bigint,'one redacted audit record for release');
select ok(not exists(select 1 from public.audit_events where event_type='ai.runtime_credential_claimed'
 and metadata::text like '%synthetic-gemini-test-only%'),'audit contains no fixture secret');

select ok(private.revoke_ai_vault_credential('b3b3b3b3-b3b3-43b3-83b3-b3b3b3b3b3b3',(select id from gemini_test_binding)),'operator revokes credential');
select is((select count(*) from private.ai_gemini_project_attestations),0::bigint,'credential revocation invalidates project proof');
set local role service_role;
select is(pg_temp.gemini_scoped(2,100,true),'FREE_PROVIDER_NOT_VERIFIED','revoked credential cannot claim reserved work');
reset role;
select is(pg_temp.gemini_broker(2),null::jsonb,'revoked credential cannot be released for reserved work');
select * from finish();
rollback;
