begin;
create extension if not exists pgtap with schema extensions;
select plan(34);

select ok(not has_function_privilege('authenticated','public.reserve_ai_free_execution(uuid,uuid,uuid,text,uuid,uuid)','execute'),'authenticated cannot reserve execution');
select ok(not has_function_privilege('anon','public.reserve_ai_free_execution(uuid,uuid,uuid,text,uuid,uuid)','execute'),'anon cannot reserve execution');
select ok(not has_function_privilege('authenticated','public.transition_ai_free_execution(uuid,uuid,uuid,text,uuid,uuid,text,bigint,bigint,bigint,text,uuid)','execute'),'authenticated cannot transition execution');
select ok(not has_function_privilege('anon','public.transition_ai_free_execution(uuid,uuid,uuid,text,uuid,uuid,text,bigint,bigint,bigint,text,uuid)','execute'),'anon cannot transition execution');
select ok(not has_column_privilege('authenticated','public.ai_free_quota_reservations','execution_state','update'),'users cannot forge state');
select ok(not has_column_privilege('authenticated','public.ai_free_accounts','credential_id','select'),'credential references private');
select is((select count(*) from pg_proc where oid in ('public.reserve_ai_free_execution(uuid,uuid,uuid,text,uuid,uuid)'::regprocedure,'public.transition_ai_free_execution(uuid,uuid,uuid,text,uuid,uuid,text,bigint,bigint,bigint,text,uuid)'::regprocedure) and not prosecdef),2::bigint,'both new RPCs are SECURITY INVOKER');

insert into auth.users(id,email,raw_user_meta_data) values
 ('81818181-8181-4181-8181-818181818181','lifecycle-owner@test.local','{}'),
 ('82828282-8282-4282-8282-828282828282','lifecycle-other@test.local','{}');

-- Only synthetic, transaction-local evidence. Existing snapshot publisher stays authoritative.
set local role service_role;
select lives_ok($q$select public.store_ai_catalog_snapshot(jsonb_build_object(
 'discoveredAt',now(),'totalDiscovered',1,'zeroPriceCandidates',1,'verifiedHostedFree',0,
 'models',jsonb_build_array(jsonb_build_object('providerId','openrouter','providerModelId','fixture/lifecycle:free',
 'displayName','Synthetic lifecycle','inputModalities',array['text'],'outputModalities',array['text'],'contextWindow',8192,
 'accessClass','unknown','catalogZeroPriceCandidate',true,'discoveredAt',now(),'evidenceUrl','https://openrouter.ai/api/v1/models',
 'verificationStatus','unknown','freeEligible',false,'commercialUse','unknown','paymentMethodRequired','unknown'))))$q$,'store synthetic snapshot');
insert into public.ai_free_accounts(id,provider_id,enabled,free_only_confirmed,no_payment_required,paid_overage_disabled,auto_topup_disabled,verified_at,expires_at,quota_start,quota_end,quota_limit)
values ('83838383-8383-4383-8383-838383838383','openrouter',true,true,true,true,true,now(),now()+interval '1 hour',now()-interval '1 minute',now()+interval '1 hour',4);
insert into public.ai_model_free_evidence(account_id,model_id,access_class,enabled,callable_verified,pricing_zero,terms_approved,data_policy_approved,endpoint,evidence_url,verified_at,expires_at)
values ('83838383-8383-4383-8383-838383838383','fixture/lifecycle:free','limited_free',true,true,true,true,true,'https://openrouter.ai/api/v1/chat/completions','https://openrouter.ai/collections/free-models',now(),now()+interval '1 hour');
reset role;

-- Session-local fixture helpers, all calls run with the current invoker privileges.
create function pg_temp.reserve_fixture(n integer, credential uuid default '84848484-8484-4484-8484-848484848484', actor uuid default '81818181-8181-4181-8181-818181818181') returns text language sql security invoker as $$
 select public.reserve_ai_free_execution(('85000000-0000-4000-8000-'||lpad(n::text,12,'0'))::uuid,
 '83838383-8383-4383-8383-838383838383',credential,'fixture/lifecycle:free',
 (select id from public.workspaces where created_by='81818181-8181-4181-8181-818181818181' and kind='personal'),actor)
$$;
create function pg_temp.transition_fixture(n integer, action text, i bigint default null, o bigint default null, t bigint default null, cost text default 'unknown', reconciliation uuid default null) returns text language sql security invoker as $$
 select public.transition_ai_free_execution(('85000000-0000-4000-8000-'||lpad(n::text,12,'0'))::uuid,
 '83838383-8383-4383-8383-838383838383','84848484-8484-4484-8484-848484848484','fixture/lifecycle:free',
 (select id from public.workspaces where created_by='81818181-8181-4181-8181-818181818181' and kind='personal'),
 '81818181-8181-4181-8181-818181818181',action,i,o,t,cost,reconciliation)
$$;
set local role service_role;
select is(pg_temp.reserve_fixture(1),'FREE_PROVIDER_NOT_VERIFIED','unbound credential denied');
update public.ai_free_accounts set credential_id='84848484-8484-4484-8484-848484848484',credential_verified_at=now(),credential_expires_at=now()+interval '1 hour' where id='83838383-8383-4383-8383-838383838383';
select is(pg_temp.reserve_fixture(1,'84848484-8484-4484-8484-848484848484','82828282-8282-4282-8282-828282828282'),'FORBIDDEN','other tenant cannot reserve');
select is(pg_temp.reserve_fixture(1),'RESERVED','bound free evidence reserves atomically');
select is(pg_temp.reserve_fixture(1),'ALREADY_RESERVED','duplicate reservation is not a grant');
select is(pg_temp.reserve_fixture(1,'85858585-8585-4585-8585-858585858585'),'IDEMPOTENCY_CONFLICT','same request different credential blocked');
select is((select quota_used from public.ai_free_accounts where id='83838383-8383-4383-8383-838383838383'),1,'duplicate calls count once');
select is(pg_temp.transition_fixture(1,'expire'),'NOT_DUE','fresh reservation cannot expire prematurely');
update public.ai_model_free_evidence set terms_approved=false where account_id='83838383-8383-4383-8383-838383838383';
select is(pg_temp.transition_fixture(1,'claim'),'FREE_PROVIDER_NOT_VERIFIED','claim rechecks revoked terms');
update public.ai_model_free_evidence set terms_approved=true where account_id='83838383-8383-4383-8383-838383838383';
select is(pg_temp.transition_fixture(1,'claim'),'CLAIMED','one bookkeeping claim');
select is(pg_temp.transition_fixture(1,'claim'),'ALREADY_CLAIMED','second claim cannot execute twice');
select is(pg_temp.transition_fixture(1,'cancel'),'AMBIGUOUS','post-claim cancellation is conservative');
select is(pg_temp.transition_fixture(1,'claim'),'INVALID_STATE','ambiguous claim cannot retry');
select is(pg_temp.transition_fixture(1,'reconcile',3,2,5,'unknown','86868686-8686-4686-8686-868686868686'),'INVALID_REQUEST','unknown cost cannot reconcile as settled');
select is(pg_temp.transition_fixture(1,'reconcile',3,2,5,'zero_reported','86868686-8686-4686-8686-868686868686'),'SETTLED','trusted reconciliation records observed usage');
select is(pg_temp.transition_fixture(1,'reconcile',3,2,5,'zero_reported','86868686-8686-4686-8686-868686868686'),'ALREADY_SETTLED','reconciliation idempotent');
select is(pg_temp.transition_fixture(1,'reconcile',3,3,6,'zero_reported','86868686-8686-4686-8686-868686868686'),'IDEMPOTENCY_CONFLICT','conflicting settlement cannot overwrite');
select is(pg_temp.reserve_fixture(2),'RESERVED','second reservation');
update public.ai_free_quota_reservations set reserved_until=clock_timestamp()-interval '1 second' where request_id='85000000-0000-4000-8000-000000000002';
select is(pg_temp.transition_fixture(2,'claim'),'EXPIRED','expired reservation cannot be claimed');
select is(pg_temp.reserve_fixture(3),'RESERVED','third reservation');
select is(pg_temp.transition_fixture(3,'cancel'),'CANCELLED','pre-claim cancellation terminal');
select is(pg_temp.transition_fixture(3,'claim'),'INVALID_STATE','cancelled request cannot restart');
select is(pg_temp.reserve_fixture(4),'RESERVED','fourth reservation');
select is(pg_temp.transition_fixture(4,'claim'),'CLAIMED','claim fourth fixture');
select is(pg_temp.transition_fixture(4,'settle',2,1,3,'unknown'),'AMBIGUOUS','unknown cost stays ambiguous');
select is(pg_temp.reserve_fixture(5),'FREE_CAPACITY_EXHAUSTED','cancelled and ambiguous requests do not refund capacity');
select is((select quota_used from public.ai_free_accounts where id='83838383-8383-4383-8383-838383838383'),4,'exactly four durable reservations charged to local cap');
reset role;
select * from finish();
rollback;
