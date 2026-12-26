begin;
create extension if not exists pgtap with schema extensions;
select plan(27);

select ok(not has_function_privilege('authenticated','public.reserve_ai_scoped_execution(uuid,uuid,uuid,text,uuid,uuid,bigint)','execute'),'ordinary users cannot reserve scoped quota');
select ok(not has_function_privilege('anon','public.claim_ai_scoped_execution(uuid,uuid,uuid,text,uuid,uuid,bigint)','execute'),'anonymous cannot claim scoped quota');
select ok(not has_table_privilege('authenticated','private.ai_scoped_quota_windows','select'),'ordinary user cannot read quota windows');
select ok(not has_column_privilege('service_role','private.ai_scoped_quota_windows','request_limit','update'),'backend cannot change configured request caps');
select ok(not has_table_privilege('service_role','private.ai_scoped_quota_charges','delete'),'backend cannot erase scoped charge');
select ok((select bool_and(relrowsecurity and relforcerowsecurity) from pg_class where oid in ('private.ai_scoped_quota_windows'::regclass,'private.ai_scoped_quota_charges'::regclass)),'private quota tables force RLS');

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


update public.ai_free_accounts set credential_id='84848484-8484-4484-8484-848484848484',
  credential_verified_at=now(),credential_expires_at=now()+interval '1 hour'
  where id='83838383-8383-4383-8383-838383838383';

create function pg_temp.scoped_fixture(n integer, ceiling bigint default 100, actor uuid default '81818181-8181-4181-8181-818181818181',claim boolean default false)
returns text language plpgsql security invoker as $$
declare
  r uuid := ('87000000-0000-4000-8000-'||lpad(n::text,12,'0'))::uuid;
  w uuid;
begin
  select id into w from public.workspaces where created_by='81818181-8181-4181-8181-818181818181' and kind='personal';
  if claim then
    return public.claim_ai_scoped_execution(r,'83838383-8383-4383-8383-838383838383',
      '84848484-8484-4484-8484-848484848484','fixture/lifecycle:free',w,actor,ceiling);
  end if;
  return public.reserve_ai_scoped_execution(r,'83838383-8383-4383-8383-838383838383',
    '84848484-8484-4484-8484-848484848484','fixture/lifecycle:free',w,actor,ceiling);
end;
$$;

set local role service_role;
select is(pg_temp.scoped_fixture(1),'SCOPED_QUOTA_NOT_CONFIGURED','missing scope limits deny reservation');
select is((select quota_used from public.ai_free_accounts where id='83838383-8383-4383-8383-838383838383'),0,'denial does not charge account');
select is(pg_temp.scoped_fixture(1,0),'INVALID_REQUEST','zero token ceiling denied');
select is(pg_temp.scoped_fixture(1,100,'82828282-8282-4282-8282-828282828282'),'FORBIDDEN','cross tenant reservation denied');
reset role;

insert into private.ai_scoped_quota_windows(scope_kind,scope_key,window_start,window_end,request_limit,token_limit)
values ('provider','openrouter',now()-interval '1 minute',now()+interval '1 hour',4,400),
 ('model','openrouter:fixture/lifecycle:free',now()-interval '1 minute',now()+interval '1 hour',3,250),
 ('user','81818181-8181-4181-8181-818181818181',now()-interval '1 minute',now()+interval '1 hour',3,500);
insert into private.ai_scoped_quota_windows(scope_kind,scope_key,window_start,window_end,request_limit,token_limit)
select 'workspace',id::text,now()-interval '1 minute',now()+interval '1 hour',2,500
  from public.workspaces where created_by='81818181-8181-4181-8181-818181818181' and kind='personal';

set local role service_role;
select is(pg_temp.scoped_fixture(1),'RESERVED','four configured scopes reserve atomically');
select is(pg_temp.scoped_fixture(1),'ALREADY_RESERVED','same token bound is idempotent');
select is(pg_temp.scoped_fixture(1,101),'IDEMPOTENCY_CONFLICT','changed ceiling rejected');
select is((select count(*) from private.ai_scoped_quota_charges),4::bigint,'four durable charges written once');
select ok((select bool_and(requests_used=1 and tokens_reserved=100) from private.ai_scoped_quota_windows),'all counters charged exactly once');
select is(pg_temp.scoped_fixture(1,101,'81818181-8181-4181-8181-818181818181',true),'SCOPED_QUOTA_NOT_CONFIGURED','claim cannot alter token ceiling');
select is(pg_temp.scoped_fixture(1,100,'81818181-8181-4181-8181-818181818181',true),'CLAIMED','scoped claim rechecks durable charges');
select is(pg_temp.scoped_fixture(1,100,'81818181-8181-4181-8181-818181818181',true),'ALREADY_CLAIMED','duplicate claim cannot execute twice');
select is(pg_temp.scoped_fixture(2,151),'FREE_CAPACITY_EXHAUSTED','model token budget enforced');
select is(pg_temp.scoped_fixture(2,100),'RESERVED','second request within all caps');
select is(pg_temp.scoped_fixture(3,1),'FREE_CAPACITY_EXHAUSTED','workspace request cap enforced');
select ok((select bool_and(requests_used=2 and tokens_reserved=200) from private.ai_scoped_quota_windows),'denials do not partially charge scope counters');
select is((select quota_used from public.ai_free_accounts where id='83838383-8383-4383-8383-838383838383'),2,'account counts only successful reservations');
reset role;

-- A replacement policy window does not resurrect a previously reserved request.
update private.ai_scoped_quota_windows set window_start=now()-interval '30 seconds'
  where scope_kind='user';
set local role service_role;
select is(pg_temp.scoped_fixture(2,100,'81818181-8181-4181-8181-818181818181',true),'SCOPED_QUOTA_NOT_CONFIGURED','replaced window denies claim');
update public.ai_free_quota_reservations set reserved_until=clock_timestamp()-interval '1 second'
  where request_id='87000000-0000-4000-8000-000000000002';
select is(public.expire_due_ai_free_executions(100)->>'expired','1','recovery expires unclaimed scoped reservation');
select ok((select bool_and(requests_used=2 and tokens_reserved=200) from private.ai_scoped_quota_windows),'recovery does not refund any scope');
reset role;
select * from finish();
rollback;
