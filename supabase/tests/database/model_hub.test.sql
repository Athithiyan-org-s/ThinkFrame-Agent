begin;
create extension if not exists pgtap with schema extensions;
select plan(14);
select ok(not has_function_privilege('anon','public.read_model_hub_snapshot(text)','execute'),'anonymous cannot read hub');
select ok(not has_function_privilege('service_role','public.read_model_hub_snapshot(text)','execute'),'service role cannot impersonate catalog caller');
select ok(has_function_privilege('authenticated','public.read_model_hub_snapshot(text)','execute'),'authenticated wrapper callable');
select ok(not (select prosecdef from pg_proc where oid='public.read_model_hub_snapshot(text)'::regprocedure),'public wrapper is invoker');
select ok(not has_function_privilege('authenticated','public.read_ai_catalog_snapshot()','execute'),'raw registry remains private');
select ok(not has_function_privilege('authenticated','public.read_ai_direct_catalog_snapshot(text)','execute'),'direct registry remains private');
select ok(not has_table_privilege('authenticated','public.ai_catalog_snapshots','select'),'snapshot table remains private');
insert into auth.users(id,email,email_confirmed_at,raw_user_meta_data) values
 ('dededede-dede-4ede-8ede-dededededede','hub-confirmed@example.test',now(),'{}'),
 ('aeaeaeae-aeae-4eae-8eae-aeaeaeaeaeae','hub-unconfirmed@example.test',null,'{}');
set local role authenticated;
select set_config('request.jwt.claim.sub','dededede-dede-4ede-8ede-dededededede',true);
select is(public.read_model_hub_snapshot('openrouter'),null::jsonb,'absent snapshot never refreshes');
reset role;
select set_config('request.jwt.claim.sub','',true);
set local role service_role;
select lives_ok($q$select public.store_ai_catalog_snapshot(jsonb_build_object(
 'discoveredAt',now(),'totalDiscovered',1,'zeroPriceCandidates',1,'verifiedHostedFree',0,
 'models',jsonb_build_array(jsonb_build_object('providerId','openrouter','providerModelId','fixture/hub:free',
 'displayName','Synthetic Hub','inputModalities',array['text'],'outputModalities',array['text'],'contextWindow',8192,
 'accessClass','unknown','catalogZeroPriceCandidate',true,'discoveredAt',now(),'evidenceUrl','https://openrouter.ai/api/v1/models',
 'verificationStatus','unknown','freeEligible',false,'commercialUse','unknown','paymentMethodRequired','unknown'))))$q$,'operator stores synthetic snapshot');
reset role;
set local role authenticated;
select set_config('request.jwt.claim.sub','dededede-dede-4ede-8ede-dededededede',true);
select is(public.read_model_hub_snapshot('openrouter')->'models'->0->>'providerModelId','fixture/hub:free','confirmed member reads metadata through narrow wrapper');
select throws_ok($q$select public.read_model_hub_snapshot('invalid')$q$,'22023','Invalid provider','provider allowlist');
select set_config('request.jwt.claim.sub','aeaeaeae-aeae-4eae-8eae-aeaeaeaeaeae',true);
select throws_ok($q$select public.read_model_hub_snapshot('openrouter')$q$,'42501','Forbidden','unconfirmed user denied');
reset role;
select set_config('request.jwt.claim.sub','',true);
update public.workspace_members set status='revoked' where user_id='dededede-dede-4ede-8ede-dededededede';
set local role authenticated;
select set_config('request.jwt.claim.sub','dededede-dede-4ede-8ede-dededededede',true);
select throws_ok($q$select public.read_model_hub_snapshot('openrouter')$q$,'42501','Forbidden','removed membership denied');
select throws_ok($q$select private.read_model_hub_snapshot_impl('groq')$q$,'42501','Forbidden','private wrapper cannot bypass current authorization');
reset role;
select * from finish();
rollback;
