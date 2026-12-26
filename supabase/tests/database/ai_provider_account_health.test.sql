begin;
create extension if not exists pgtap with schema extensions;
select plan(30);

select ok((select relrowsecurity and relforcerowsecurity from pg_class
  where oid='public.ai_provider_account_health'::regclass),'health table forces RLS');
select ok(not has_table_privilege('anon','public.ai_provider_account_health','select'),'anon cannot read health');
select ok(not has_table_privilege('authenticated','public.ai_provider_account_health','select'),'authenticated cannot read health');
select ok(not has_table_privilege('authenticated','public.ai_provider_account_health','insert,update,delete'),'authenticated cannot mutate health');
select ok(not has_table_privilege('service_role','public.ai_provider_account_health','delete,truncate'),'runtime cannot reset health history');
select ok(not has_function_privilege('anon','public.read_ai_account_health(uuid,text)','execute'),'anon cannot call health reader');
select ok(not has_function_privilege('authenticated','public.compare_and_swap_ai_account_health(uuid,bigint,jsonb)','execute'),'authenticated cannot call health writer');
select is((select count(*) from pg_proc where oid in (
  'public.read_ai_account_health(uuid,text)'::regprocedure,
  'public.compare_and_swap_ai_account_health(uuid,bigint,jsonb)'::regprocedure
) and not prosecdef),2::bigint,'health RPCs use invoker security');

-- Synthetic accounts only, never enabled for inference. Fixture timestamps
-- are relative to transaction start and inside the short observation window.
set local role service_role;
insert into public.ai_free_accounts(id,provider_id,credential_id,credential_verified_at,credential_expires_at)
values ('91919191-9191-4191-8191-919191919191','openrouter','92929292-9292-4292-8292-929292929292',now(),now()+interval '1 hour');
reset role;
create function pg_temp.health_fixture(rev bigint, seconds integer, healthy boolean,
  rate_until timestamptz default null, reason text default null, unknown_reset boolean default false,
  credential uuid default '92929292-9292-4292-8292-929292929292') returns jsonb language sql stable security invoker as $$
  select jsonb_build_object('account_id','91919191-9191-4191-8191-919191919191',
    'provider_id','openrouter','credential_id',credential,'revision',rev,
    'observed_at',now()+make_interval(secs=>seconds),'last_successful',healthy,'failures',0,
    'circuit_until',null,'rate_limit_until',rate_until,'rate_limit_unknown',unknown_reset,'review_reason',reason)
$$;

set local role service_role;
select is(public.read_ai_account_health('91919191-9191-4191-8191-919191919191','openrouter'),null::jsonb,'new account has no observation');
select is(public.compare_and_swap_ai_account_health('91919191-9191-4191-8191-919191919191',0,pg_temp.health_fixture(1,-15,true)),'SAVED','initial atomic insert');
select is(public.compare_and_swap_ai_account_health('91919191-9191-4191-8191-919191919191',0,pg_temp.health_fixture(1,-14,true)),'CONFLICT','repeated initial write cannot overwrite');
select is((public.read_ai_account_health('91919191-9191-4191-8191-919191919191','openrouter')->>'revision')::bigint,1::bigint,'read durable revision');
select throws_ok($q$select public.compare_and_swap_ai_account_health('91919191-9191-4191-8191-919191919191',1,pg_temp.health_fixture(2,-15,true))$q$,'22023','health revision invalid','same observation rejected');
select throws_ok($q$select public.compare_and_swap_ai_account_health('91919191-9191-4191-8191-919191919191',1,pg_temp.health_fixture(2,-60,true))$q$,'22023','health observation stale','old observation rejected');
select throws_ok($q$select public.compare_and_swap_ai_account_health('91919191-9191-4191-8191-919191919191',1,pg_temp.health_fixture(2,-14,true)||'{"revision":"2"}'::jsonb)$q$,'22023','invalid health snapshot','strict numeric revision');
select is(public.compare_and_swap_ai_account_health('91919191-9191-4191-8191-919191919191',1,pg_temp.health_fixture(2,-14,false,now()+interval '1 hour')),'SAVED','rate limit persisted');
select throws_ok($q$select public.compare_and_swap_ai_account_health('91919191-9191-4191-8191-919191919191',2,pg_temp.health_fixture(3,-13,false,now()+interval '1 minute'))$q$,'22023','health cooldown cannot shorten','shorter rate limit refused');
select throws_ok($q$select public.compare_and_swap_ai_account_health('91919191-9191-4191-8191-919191919191',2,pg_temp.health_fixture(3,-13,true))$q$,'22023','health recovery blocked','cooldown blocks health recovery');
update public.ai_free_accounts set credential_id='93939393-9393-4393-8393-939393939393' where id='91919191-9191-4191-8191-919191919191';
select throws_ok($q$select public.compare_and_swap_ai_account_health('91919191-9191-4191-8191-919191919191',2,pg_temp.health_fixture(3,-13,false,now()+interval '1 hour'))$q$,'22023','health account binding invalid','rotated credential cannot write');
select is(public.compare_and_swap_ai_account_health('91919191-9191-4191-8191-919191919191',2,pg_temp.health_fixture(3,-13,false,now()+interval '1 hour','cost',true,'93939393-9393-4393-8393-939393939393')),'SAVED','cost and unknown reset locks survive rotation');
select throws_ok($q$select public.compare_and_swap_ai_account_health('91919191-9191-4191-8191-919191919191',3,pg_temp.health_fixture(4,-12,false,now()+interval '1 hour','credential',true,'93939393-9393-4393-8393-939393939393'))$q$,'22023','health review required','cost review cannot be downgraded');
select throws_ok($q$update public.ai_provider_account_health set revision=4,observed_at=now()-interval '12 seconds',rate_limit_unknown=false where account_id='91919191-9191-4191-8191-919191919191'$q$,'22023','health review required','direct trusted write cannot clear unknown reset');
select is((public.read_ai_account_health('91919191-9191-4191-8191-919191919191','openrouter')->>'revision')::bigint,3::bigint,'failed writes do not advance revision');
reset role;
set local role authenticated;
select throws_ok($q$select public.read_ai_account_health('91919191-9191-4191-8191-919191919191','openrouter')$q$,'42501',null,'ordinary client read denied');
reset role;

-- Same durable CAS and account binding for a second provider.
set local role service_role;
insert into public.ai_free_accounts(id,provider_id,credential_id,credential_verified_at,credential_expires_at)
values ('94949494-9494-4494-8494-949494949494','gemini','95959595-9595-4595-8595-959595959595',now(),now()+interval '1 hour');
select is(public.read_ai_account_health('94949494-9494-4494-8494-949494949494','gemini'),null::jsonb,'new Gemini health is unknown');
select is(public.compare_and_swap_ai_account_health('94949494-9494-4494-8494-949494949494',0,
 pg_temp.health_fixture(1,-15,true)||'{"account_id":"94949494-9494-4494-8494-949494949494","provider_id":"gemini","credential_id":"95959595-9595-4595-8595-959595959595"}'::jsonb),'SAVED','Gemini health snapshot persisted');
select is(public.read_ai_account_health('94949494-9494-4494-8494-949494949494','openrouter'),null::jsonb,'health reader isolates provider scope');
select is((public.read_ai_account_health('94949494-9494-4494-8494-949494949494','gemini')->>'revision')::bigint,1::bigint,'Gemini health revision retained');
select throws_ok($q$select public.compare_and_swap_ai_account_health('94949494-9494-4494-8494-949494949494',1,
 pg_temp.health_fixture(2,-14,true)||'{"account_id":"94949494-9494-4494-8494-949494949494","provider_id":"deepseek","credential_id":"95959595-9595-4595-8595-959595959595"}'::jsonb)$q$,'22023','health account binding invalid','wrong provider observation denied');
select ok(not (select enabled from public.ai_free_accounts where id='94949494-9494-4494-8494-949494949494'),'health observation cannot enable inference');
reset role;

select * from finish();
rollback;
