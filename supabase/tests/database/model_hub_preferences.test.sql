begin;
create extension if not exists pgtap with schema extensions;
select plan(15);
select ok(not has_table_privilege('authenticated','private.model_hub_preferences','select'),'no raw preferences access');
select ok(not has_function_privilege('anon','public.read_model_hub_preferences()','execute'),'anonymous denied');
select ok(not has_function_privilege('service_role','public.update_model_hub_preferences(text,text,text,boolean)','execute'),'no service impersonation');
select ok(not (select prosecdef from pg_proc where oid='public.update_model_hub_preferences(text,text,text,boolean)'::regprocedure),'public writer invoker');
insert into auth.users(id,email,email_confirmed_at,raw_user_meta_data) values
 ('a1a1a1a1-a1a1-4a1a-8a1a-a1a1a1a1a1a1','hub-pref-one@example.test',now(),'{}'),
 ('b1b1b1b1-b1b1-4b1b-8b1b-b1b1b1b1b1b1','hub-pref-two@example.test',now(),'{}');
set local role service_role;
select lives_ok($q$select public.store_ai_catalog_snapshot(jsonb_build_object(
 'discoveredAt',now(),'totalDiscovered',1,'zeroPriceCandidates',1,'verifiedHostedFree',0,
 'models',jsonb_build_array(jsonb_build_object('providerId','openrouter','providerModelId','fixture/preference:free',
 'displayName','Synthetic Preference','inputModalities',array['text'],'outputModalities',array['text'],'contextWindow',8192,
 'accessClass','unknown','catalogZeroPriceCandidate',true,'discoveredAt',now(),'evidenceUrl','https://openrouter.ai/api/v1/models',
 'verificationStatus','unknown','freeEligible',false,'commercialUse','unknown','paymentMethodRequired','unknown'))))$q$,'seed registry metadata');
reset role;
set local role authenticated;
select set_config('request.jwt.claim.sub','a1a1a1a1-a1a1-4a1a-8a1a-a1a1a1a1a1a1',true);
select is(public.read_model_hub_preferences(),'{"favorites":[],"recent":[]}'::jsonb,'initially empty');
select is(jsonb_array_length(public.update_model_hub_preferences('openrouter','fixture/preference:free','favorite',true)->'favorites'),1,'favorite persisted');
select is(jsonb_array_length(public.update_model_hub_preferences('openrouter','fixture/preference:free','favorite',true)->'favorites'),1,'favorite idempotent');
select is(jsonb_array_length(public.update_model_hub_preferences('openrouter','fixture/preference:free','view',null)->'recent'),1,'view persisted');
select throws_ok($q$select public.update_model_hub_preferences('openrouter','missing','view',null)$q$,'22023','Model unavailable','unknown model denied');
select throws_ok($q$select public.update_model_hub_preferences('openrouter','https://example.test','view',null)$q$,'22023','Invalid preference','no endpoint input');
select set_config('request.jwt.claim.sub','b1b1b1b1-b1b1-4b1b-8b1b-b1b1b1b1b1b1',true);
select is(public.read_model_hub_preferences(),'{"favorites":[],"recent":[]}'::jsonb,'other account isolated');
select set_config('request.jwt.claim.sub','a1a1a1a1-a1a1-4a1a-8a1a-a1a1a1a1a1a1',true);
select is(jsonb_array_length(public.update_model_hub_preferences('openrouter','fixture/preference:free','favorite',false)->'favorites'),0,'favorite removed');
select is(jsonb_array_length(public.read_model_hub_preferences()->'recent'),1,'view retained');
reset role;
select set_config('request.jwt.claim.sub','',true);
update public.workspace_members set status='revoked' where user_id='a1a1a1a1-a1a1-4a1a-8a1a-a1a1a1a1a1a1';
set local role authenticated;
select set_config('request.jwt.claim.sub','a1a1a1a1-a1a1-4a1a-8a1a-a1a1a1a1a1a1',true);
select throws_ok($q$select public.read_model_hub_preferences()$q$,'42501','Forbidden','membership removal enforced');
reset role;
select * from finish();
rollback;
