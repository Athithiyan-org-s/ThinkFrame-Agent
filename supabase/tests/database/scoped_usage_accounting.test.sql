begin;
create extension if not exists pgtap with schema extensions;
select plan(30);

select ok(not has_table_privilege('authenticated','public.ai_free_quota_reservations','select'),'quota rows remain service-only');
select ok(not has_table_privilege('authenticated','public.ai_free_accounts','select'),'account evidence remains service-only');
select ok(not has_function_privilege('anon','public.read_ai_workspace_usage(uuid,uuid,timestamptz,timestamptz,integer,timestamptz,uuid)','execute'),'anon cannot read usage RPC');
select ok(not has_function_privilege('anon','private.read_ai_workspace_usage_impl(uuid,uuid,timestamptz,timestamptz,integer,timestamptz,uuid)','execute'),'private helper not granted to anon');
select ok(not (select prosecdef from pg_proc where oid='public.read_ai_workspace_usage(uuid,uuid,timestamptz,timestamptz,integer,timestamptz,uuid)'::regprocedure),'public usage RPC is invoker');
select ok((select prosecdef from pg_proc where oid='private.read_ai_workspace_usage_impl(uuid,uuid,timestamptz,timestamptz,integer,timestamptz,uuid)'::regprocedure),'private projection is definer');

-- Synthetic transaction-local rows only. No provider request or execution.
insert into auth.users(id,email,raw_user_meta_data) values
 ('91000000-0000-4000-8000-000000000001','usage-owner@test.local','{}'),
 ('91000000-0000-4000-8000-000000000002','usage-admin@test.local','{}'),
 ('91000000-0000-4000-8000-000000000003','usage-member@test.local','{}'),
 ('91000000-0000-4000-8000-000000000004','usage-foreign@test.local','{}');

insert into public.organizations(id,name,slug,created_by) values
 ('92000000-0000-4000-8000-000000000001','Usage org','usage-fixture-org','91000000-0000-4000-8000-000000000001'),
 ('92000000-0000-4000-8000-000000000002','Other org','usage-fixture-other','91000000-0000-4000-8000-000000000004');
insert into public.workspaces(id,organization_id,name,kind,created_by) values
 ('93000000-0000-4000-8000-000000000001','92000000-0000-4000-8000-000000000001','Usage workspace','organization','91000000-0000-4000-8000-000000000001'),
 ('93000000-0000-4000-8000-000000000002','92000000-0000-4000-8000-000000000002','Other workspace','organization','91000000-0000-4000-8000-000000000004');
insert into public.workspace_members(workspace_id,user_id,role,status,joined_at) values
 ('93000000-0000-4000-8000-000000000001','91000000-0000-4000-8000-000000000002','admin','active',now()),
 ('93000000-0000-4000-8000-000000000001','91000000-0000-4000-8000-000000000003','member','active',now());

set local role service_role;
select lives_ok($q$select public.store_ai_catalog_snapshot(jsonb_build_object(
 'discoveredAt',now(),'totalDiscovered',1,'zeroPriceCandidates',1,'verifiedHostedFree',0,
 'models',jsonb_build_array(jsonb_build_object('providerId','openrouter','providerModelId','fixture/usage:free',
 'displayName','Synthetic usage','inputModalities',array['text'],'outputModalities',array['text'],'contextWindow',8192,
 'accessClass','unknown','catalogZeroPriceCandidate',true,'discoveredAt',now(),'evidenceUrl','https://openrouter.ai/api/v1/models',
 'verificationStatus','unknown','freeEligible',false,'commercialUse','unknown','paymentMethodRequired','unknown'))))$q$,'store synthetic usage catalog');
insert into public.ai_free_accounts(id,provider_id,enabled,free_only_confirmed,no_payment_required,paid_overage_disabled,auto_topup_disabled,verified_at,expires_at,quota_start,quota_end,quota_limit,credential_id,credential_verified_at,credential_expires_at)
values ('94000000-0000-4000-8000-000000000001','openrouter',true,true,true,true,true,now(),now()+interval '1 hour',now()-interval '1 hour',now()+interval '1 hour',20,'95000000-0000-4000-8000-000000000001',now(),now()+interval '1 hour');
insert into public.ai_model_free_evidence(account_id,model_id,access_class,enabled,callable_verified,pricing_zero,terms_approved,data_policy_approved,endpoint,evidence_url,verified_at,expires_at)
values ('94000000-0000-4000-8000-000000000001','fixture/usage:free','limited_free',true,true,true,true,true,'https://openrouter.ai/api/v1/chat/completions','https://openrouter.ai/collections/free-models',now(),now()+interval '1 hour');
reset role;

-- Direct fixture insertion as test administrator, not as a caller.
with sample(n, state, workspace_id, user_id, reserved) as (
  select n, state, '93000000-0000-4000-8000-000000000001'::uuid,
    '91000000-0000-4000-8000-000000000001'::uuid, now()
  from (values (1,'legacy_reserved'),(2,'reserved'),(3,'claimed'),(4,'cancelled'),
               (5,'expired'),(6,'ambiguous'),(7,'settled')) s(n,state)
  union all select 8,'settled','93000000-0000-4000-8000-000000000002'::uuid,
    '91000000-0000-4000-8000-000000000004'::uuid,now()
  union all select 9,'reserved','93000000-0000-4000-8000-000000000001'::uuid,
    '91000000-0000-4000-8000-000000000001'::uuid,now()-interval '2 days'
)
insert into public.ai_free_quota_reservations(
 request_id,account_id,evidence_id,snapshot_id,model_id,workspace_id,user_id,
 window_start,window_end,reserved_at,credential_id,execution_state,reserved_until,
 lifecycle_updated_at,input_tokens,output_tokens,total_tokens,cost_status)
select ('96000000-0000-4000-8000-'||lpad(n::text,12,'0'))::uuid,
 '94000000-0000-4000-8000-000000000001',
 (select id from public.ai_model_free_evidence where account_id='94000000-0000-4000-8000-000000000001'),
 (select snapshot_id from public.ai_model_registry where model_id='fixture/usage:free'),
 'fixture/usage:free',workspace_id,user_id,
 reserved-interval '1 hour',reserved+interval '1 hour',reserved,
 case when state<>'legacy_reserved' then '95000000-0000-4000-8000-000000000001'::uuid end,
 state,case when state<>'legacy_reserved' then reserved+interval '5 minutes' end,
 case when state<>'legacy_reserved' then reserved end,
 case when state in ('settled','ambiguous') then 3 end,
 case when state in ('settled','ambiguous') then 2 end,
 case when state in ('settled','ambiguous') then 5 end,
 case when state='settled' then 'zero_reported' else 'unknown' end
from sample;

create function pg_temp.usage_page(
  workspace uuid default '93000000-0000-4000-8000-000000000001',
  org uuid default '92000000-0000-4000-8000-000000000001',
  page_size integer default 2,
  before_time timestamptz default null, before_id uuid default null
) returns jsonb language sql security invoker as $$
  select public.read_ai_workspace_usage(workspace,org,now()-interval '1 day',now()+interval '1 day',
    page_size,before_time,before_id)
$$;

set local role authenticated;
set local request.jwt.claims = '{"sub":"91000000-0000-4000-8000-000000000001","role":"authenticated"}';
select is(pg_temp.usage_page()->'counts', '{"total":7,"legacy_reserved":1,"reserved":1,"claimed":1,"cancelled":1,"expired":1,"ambiguous":1,"settled":1}'::jsonb,'distinct exact states exclude other workspace and old cohort');
select is(pg_temp.usage_page()->'settled_usage','{"input_tokens":"3","output_tokens":"2","total_tokens":"5","cost_status":"zero_reported"}'::jsonb,'only settled usage totals, not ambiguous usage');
select is(pg_temp.usage_page()->'quota_limit','null'::jsonb,'no workspace quota is invented from shared account');
select is(jsonb_array_length(pg_temp.usage_page()->'history'),2,'page is bounded');
select is(pg_temp.usage_page()#>>'{history,0,request_id}','96000000-0000-4000-8000-000000000007','stable descending ID tie break');
select is(pg_temp.usage_page()#>>'{history,1,execution_state}','ambiguous','ambiguous history preserved');
select is(pg_temp.usage_page()#>'{history,1,total_tokens}','null'::jsonb,'ambiguous usage is unknown');
select is(pg_temp.usage_page()#>>'{history,1,cost_status}','unknown','unknown cost remains unknown');
select ok(not (pg_temp.usage_page()#>'{history,0}' ?| array['account_id','credential_id','evidence_id','snapshot_id','user_id','model_id','reconciliation_id']),'history excludes private references');
select is(pg_temp.usage_page(before_time=>now(),before_id=>'96000000-0000-4000-8000-000000000006')#>>'{history,0,request_id}','96000000-0000-4000-8000-000000000005','keyset resumes below prior cursor');
select is(pg_temp.usage_page(page_size=>100)->'next_cursor','null'::jsonb,'final page has no cursor');
select is(pg_temp.usage_page(org=>null)->'counts',pg_temp.usage_page()->'counts','workspace scope matches its authorized organization cohort');
select throws_ok($q$select pg_temp.usage_page(org=>'92000000-0000-4000-8000-000000000002')$q$,'42501',null,'wrong organization denied');
select throws_ok($q$select pg_temp.usage_page(workspace=>'93000000-0000-4000-8000-000000000002',org=>null)$q$,'42501',null,'foreign workspace denied');
select throws_ok($q$select pg_temp.usage_page(page_size=>101)$q$,'22023',null,'oversized page denied');
select throws_ok($q$select pg_temp.usage_page(before_time=>now())$q$,'22023',null,'partial cursor denied');
select throws_ok($q$select public.read_ai_workspace_usage('93000000-0000-4000-8000-000000000001',null,now()-interval '32 days',now(),25,null,null)$q$,'22023',null,'oversized range denied');
select is(public.read_ai_workspace_usage('93000000-0000-4000-8000-000000000001',null,now()-interval '10 days',now()-interval '9 days',25,null,null)->'settled_usage','null'::jsonb,'no settled rows is explicitly unavailable, not fabricated tokens');
reset role;

set local role authenticated;
set local request.jwt.claims = '{"sub":"91000000-0000-4000-8000-000000000002","role":"authenticated"}';
select is(pg_temp.usage_page()#>>'{counts,total}','7','current admin can read scoped usage');
set local request.jwt.claims = '{"sub":"91000000-0000-4000-8000-000000000001","role":"authenticated"}';
update public.workspace_members set role='viewer'
  where workspace_id='93000000-0000-4000-8000-000000000001'
    and user_id='91000000-0000-4000-8000-000000000002';
set local request.jwt.claims = '{"sub":"91000000-0000-4000-8000-000000000002","role":"authenticated"}';
select throws_ok($q$select pg_temp.usage_page()$q$,'42501',null,'stale admin token cannot read after demotion');
set local request.jwt.claims = '{"sub":"91000000-0000-4000-8000-000000000003","role":"authenticated"}';
select throws_ok($q$select pg_temp.usage_page()$q$,'42501',null,'member cannot aggregate usage');
set local request.jwt.claims = '{"sub":"91000000-0000-4000-8000-000000000004","role":"authenticated"}';
select throws_ok($q$select pg_temp.usage_page()$q$,'42501',null,'other tenant cannot aggregate usage');
select is(pg_temp.usage_page(workspace=>'93000000-0000-4000-8000-000000000002',org=>'92000000-0000-4000-8000-000000000002')#>>'{counts,total}','1','other owner sees only own usage');
reset role;
select * from finish();
rollback;
