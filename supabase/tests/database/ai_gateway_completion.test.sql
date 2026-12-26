begin;
create extension if not exists pgtap with schema extensions;
select plan(45);

select ok((select relrowsecurity and relforcerowsecurity from pg_class
  where oid='private.ai_provider_vault_bindings'::regclass),'vault references force RLS');
select ok(not has_table_privilege('authenticated','private.ai_provider_vault_bindings','select'),'user cannot read vault references');
select ok(not has_table_privilege('service_role','private.ai_provider_vault_bindings','select'),'Data API service role cannot read bindings');
select ok(not has_function_privilege('service_role','private.read_ai_vault_credential(uuid,uuid,text)','execute'),'Data API role cannot decrypt bound key');
select ok(not has_function_privilege('authenticated','private.bind_ai_vault_credential(uuid,uuid)','execute'),'user cannot bind credentials');
select ok(not has_function_privilege('anon','public.store_ai_direct_catalog_snapshot(jsonb)','execute'),'anonymous cannot publish');
select ok(not has_function_privilege('authenticated','public.read_ai_direct_catalog_snapshot(text)','execute'),'user cannot read private direct catalog');
select ok(to_regprocedure('public.read_ai_workspace_usage(uuid,uuid,timestamptz,timestamptz)') is null,'no arbitrary actor overload exists');

insert into public.ai_free_accounts(id,provider_id,enabled,free_only_confirmed,no_payment_required,paid_overage_disabled,auto_topup_disabled,verified_at,expires_at)
values('a1a1a1a1-a1a1-41a1-81a1-a1a1a1a1a1a1','openrouter',true,true,true,true,true,now(),now()+interval '1 hour');
create temp table gateway_credentials(name text primary key,credential_id uuid);
insert into gateway_credentials values ('first',private.bind_ai_vault_credential(
 'a1a1a1a1-a1a1-41a1-81a1-a1a1a1a1a1a1',vault.create_secret('synthetic-test-only-one')));
select ok(not (select enabled from public.ai_free_accounts where id='a1a1a1a1-a1a1-41a1-81a1-a1a1a1a1a1a1'),'binding disables previously enabled account');
select is(private.read_ai_vault_credential('a1a1a1a1-a1a1-41a1-81a1-a1a1a1a1a1a1',(select credential_id from gateway_credentials where name='first'),'openrouter'),null::text,'unverified binding does not decrypt');
select ok(private.verify_ai_vault_credential('a1a1a1a1-a1a1-41a1-81a1-a1a1a1a1a1a1',(select credential_id from gateway_credentials where name='first'),clock_timestamp(),clock_timestamp()+interval '1 hour'),'operator can record verification');
select ok(not (select enabled from public.ai_free_accounts where id='a1a1a1a1-a1a1-41a1-81a1-a1a1a1a1a1a1'),'verification does not enable execution');
update public.ai_free_accounts set enabled=true,free_only_confirmed=true,no_payment_required=true,paid_overage_disabled=true,auto_topup_disabled=true,verified_at=now(),expires_at=now()+interval '1 hour' where id='a1a1a1a1-a1a1-41a1-81a1-a1a1a1a1a1a1';
select ok(private.read_ai_vault_credential('a1a1a1a1-a1a1-41a1-81a1-a1a1a1a1a1a1',(select credential_id from gateway_credentials where name='first'),'openrouter')='synthetic-test-only-one','private operator reads correct synthetic key');
select is(private.read_ai_vault_credential('a1a1a1a1-a1a1-41a1-81a1-a1a1a1a1a1a1',(select credential_id from gateway_credentials where name='first'),'groq'),null::text,'wrong provider cannot decrypt');
insert into gateway_credentials values ('second',private.bind_ai_vault_credential(
 'a1a1a1a1-a1a1-41a1-81a1-a1a1a1a1a1a1',vault.create_secret('synthetic-test-only-two')));
select is(private.read_ai_vault_credential('a1a1a1a1-a1a1-41a1-81a1-a1a1a1a1a1a1',(select credential_id from gateway_credentials where name='first'),'openrouter'),null::text,'rotation revokes old credential');
select ok(not private.verify_ai_vault_credential('a1a1a1a1-a1a1-41a1-81a1-a1a1a1a1a1a1',(select credential_id from gateway_credentials where name='first'),clock_timestamp(),clock_timestamp()+interval '1 hour'),'revoked binding cannot reactivate');
select ok(private.revoke_ai_vault_credential('a1a1a1a1-a1a1-41a1-81a1-a1a1a1a1a1a1',(select credential_id from gateway_credentials where name='second')),'operator revokes current reference');
select is((select count(*) from public.audit_events where event_type in ('ai.credential_bound','ai.credential_verified','ai.credential_revoked') and metadata->>'accountId'='a1a1a1a1-a1a1-41a1-81a1-a1a1a1a1a1a1'),4::bigint,'credential lifecycle audited without secret');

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
insert into auth.users(id,email,raw_user_meta_data) values
 ('a2a2a2a2-a2a2-42a2-82a2-a2a2a2a2a2a2','gateway-owner@example.test','{}'),
 ('a3a3a3a3-a3a3-43a3-83a3-a3a3a3a3a3a3','gateway-other@example.test','{}');

set local role service_role;
select is(public.read_ai_direct_catalog_snapshot('groq'),null::jsonb,'missing direct snapshot unavailable');
select throws_ok($q$select public.store_ai_direct_catalog_snapshot(pg_temp.direct_fixture('groq','fixture-model')||'{"verifiedHostedFree":1}'::jsonb)$q$,'22023',null,'catalog cannot claim entitlement');
select throws_ok($q$select public.store_ai_direct_catalog_snapshot(jsonb_set(pg_temp.direct_fixture('groq','fixture-model'),'{models,0,freeEligible}','true'))$q$,'22023',null,'model cannot claim entitlement');
select throws_ok($q$select public.store_ai_direct_catalog_snapshot(pg_temp.direct_fixture('gemini','https://elsewhere.test'))$q$,'22023',null,'wrong model identity rejected');
select lives_ok($q$select public.store_ai_direct_catalog_snapshot(pg_temp.direct_fixture('gemini','models/fixture'))$q$,'Gemini metadata stored');
select lives_ok($q$select public.store_ai_direct_catalog_snapshot(pg_temp.direct_fixture('groq','fixture-model'))$q$,'Groq metadata stored independently');
select is(public.read_ai_direct_catalog_snapshot('groq'),pg_temp.direct_fixture('groq','fixture-model'),'direct snapshot round trip');
select throws_ok($q$select public.store_ai_direct_catalog_snapshot(pg_temp.direct_fixture('groq','fixture-model'))$q$,'PT429',null,'per-provider refresh cooldown');
select is(public.read_ai_catalog_snapshot(),null::jsonb,'direct metadata does not pollute OpenRouter registry');
reset role;
select set_config('gateway.workspace_id',(select id::text from public.workspaces
  where created_by='a2a2a2a2-a2a2-42a2-82a2-a2a2a2a2a2a2' and kind='personal'),true);
set local role authenticated;
select set_config('request.jwt.claim.sub','a2a2a2a2-a2a2-42a2-82a2-a2a2a2a2a2a2',true);
select is((public.read_ai_workspace_usage(current_setting('gateway.workspace_id')::uuid,null,
  now()-interval '1 hour',now(),10,null,null)->'counts'->>'total')::bigint,0::bigint,'owner reads empty usage summary');
select set_config('request.jwt.claim.sub','a3a3a3a3-a3a3-43a3-83a3-a3a3a3a3a3a3',true);
select throws_ok($q$select public.read_ai_workspace_usage(current_setting('gateway.workspace_id')::uuid,null,now()-interval '1 hour',now(),10,null,null)$q$,'42501','Forbidden','other tenant cannot read usage');
select set_config('request.jwt.claim.sub','a2a2a2a2-a2a2-42a2-82a2-a2a2a2a2a2a2',true);
select throws_ok($q$select public.read_ai_workspace_usage(current_setting('gateway.workspace_id')::uuid,null,now()-interval '32 days',now(),10,null,null)$q$,'22023','Invalid usage filters','unbounded usage scan refused');
reset role;

-- Real stored secret values are never used; only rollback-scoped fixtures.
select ok(not has_function_privilege('service_role','private.read_ai_catalog_vault_credential(uuid,uuid,text)','execute'),'Data API role cannot read catalog key');
select ok(not has_function_privilege('authenticated','private.read_ai_catalog_vault_credential(uuid,uuid,text)','execute'),'ordinary user cannot read catalog key');
select ok(has_function_privilege('thinkframe_catalog_reader','private.read_ai_catalog_vault_credential(uuid,uuid,text)','execute'),'dedicated role may call narrow resolver');
select ok(not has_table_privilege('thinkframe_catalog_reader','vault.decrypted_secrets','select'),'reader cannot enumerate decrypted secrets');
insert into public.ai_free_accounts(id,provider_id) values
 ('a4a4a4a4-a4a4-44a4-84a4-a4a4a4a4a4a4','deepseek'),
 ('a5a5a5a5-a5a5-45a5-85a5-a5a5a5a5a5a5','gemini');
select throws_ok($q$update public.ai_free_accounts set enabled=true where id='a4a4a4a4-a4a4-44a4-84a4-a4a4a4a4a4a4'$q$,'23514',null,'DeepSeek remains disabled for execution');
select throws_ok($q$update public.ai_free_accounts set enabled=true where id='a5a5a5a5-a5a5-45a5-85a5-a5a5a5a5a5a5'$q$,'23514',null,'Gemini cannot enable without credential and account evidence');
insert into gateway_credentials values ('catalog',private.bind_ai_vault_credential(
 'a4a4a4a4-a4a4-44a4-84a4-a4a4a4a4a4a4',vault.create_secret('synthetic-catalog-test-only')));
select is(private.read_ai_catalog_vault_credential('a4a4a4a4-a4a4-44a4-84a4-a4a4a4a4a4a4',(select credential_id from gateway_credentials where name='catalog'),'deepseek'),null::text,'unverified catalog binding denied');
select ok(private.verify_ai_vault_credential('a4a4a4a4-a4a4-44a4-84a4-a4a4a4a4a4a4',(select credential_id from gateway_credentials where name='catalog'),clock_timestamp(),clock_timestamp()+interval '1 hour'),'catalog binding verified by operator');
select ok(private.read_ai_catalog_vault_credential('a4a4a4a4-a4a4-44a4-84a4-a4a4a4a4a4a4',(select credential_id from gateway_credentials where name='catalog'),'deepseek')='synthetic-catalog-test-only','narrow reader resolves matching verified binding');
select is(private.read_ai_catalog_vault_credential('a4a4a4a4-a4a4-44a4-84a4-a4a4a4a4a4a4',(select credential_id from gateway_credentials where name='catalog'),'gemini'),null::text,'wrong provider denied by broker');
set local role service_role;
select lives_ok($q$select public.store_ai_direct_catalog_snapshot(
 pg_temp.direct_fixture('deepseek','fixture-1')||jsonb_build_object(
 'totalDiscovered',1000,'models',(select jsonb_agg(pg_temp.direct_fixture('deepseek','fixture-'||n)->'models'->0) from generate_series(1,1000) n)))$q$,'1000 direct-model metadata rows persist');
select is((public.read_ai_direct_catalog_snapshot('deepseek')->>'totalDiscovered')::integer,1000,'1000-model snapshot round trips');
select is((public.read_ai_direct_catalog_snapshot('deepseek')->>'verifiedHostedFree')::integer,0,'registry capacity does not grant free access');
select is(public.expire_due_ai_free_executions(100),'{"expired":0,"ambiguous":0,"skipped":0,"replayed":0}'::jsonb,'empty recovery batch is safe');
select throws_ok($q$select public.expire_due_ai_free_executions(101)$q$,'22023','invalid recovery batch','recovery is bounded');
reset role;

select * from finish();
rollback;
