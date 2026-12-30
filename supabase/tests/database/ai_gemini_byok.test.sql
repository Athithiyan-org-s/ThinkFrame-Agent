begin;
create extension if not exists pgtap with schema extensions;
select plan(24);
select ok(not has_function_privilege('authenticated','private.manage_ai_gemini_owner_connection(uuid,uuid,text,integer,text,text)','execute'),'browser role cannot call writer');
select ok(not has_function_privilege('service_role','private.manage_ai_gemini_owner_connection(uuid,uuid,text,integer,text,text)','execute'),'service role cannot call writer');
select ok(not has_table_privilege('thinkframe_byok_writer','vault.decrypted_secrets','select'),'writer cannot read decrypted values');
select ok(not has_function_privilege('thinkframe_runtime_reader','private.manage_ai_gemini_owner_connection(uuid,uuid,text,integer,text,text)','execute'),'runtime cannot replace user keys');
select ok(not has_table_privilege('authenticated','private.ai_gemini_owner_connections','select'),'no direct binding disclosure');
insert into auth.users(id,email,email_confirmed_at,raw_user_meta_data) values
 ('c1c1c1c1-c1c1-41c1-81c1-c1c1c1c1c1c1','byok-one@example.test',now(),'{}'),
 ('c2c2c2c2-c2c2-42c2-82c2-c2c2c2c2c2c2','byok-two@example.test',now(),'{}');

create function pg_temp.connection(action text,rev integer default null,model text default null,k text default null,
 actor uuid default 'c1c1c1c1-c1c1-41c1-81c1-c1c1c1c1c1c1') returns jsonb language sql as $$
 select private.manage_ai_gemini_owner_connection(actor,
  (select id from public.workspaces where created_by='c1c1c1c1-c1c1-41c1-81c1-c1c1c1c1c1c1' and kind='personal'),
  action,rev,model,k)
$$;
select is(pg_temp.connection('get')->>'state','disconnected','initial connection absent');
select is(pg_temp.connection('get',null,null,null,'c2c2c2c2-c2c2-42c2-82c2-c2c2c2c2c2c2'),null::jsonb,'cross workspace read denied');
select throws_ok($q$select pg_temp.connection('save',0,'models/fixture','short')$q$,'22023','invalid connection request','malformed key denied');
select is(pg_temp.connection('save',0,'models/fixture','synthetic-byok-one-key')->>'state','pending_verification','new key saved but not verified');
select is(pg_temp.connection('get')->>'revision','1','revision tracked');
select is(pg_temp.connection('get')->>'inference_enabled','false','no inference authorization');
select ok(not (pg_temp.connection('get') ?| array['secret','api_key','account_id','credential_id']),'status exposes no secret or binding IDs');
select ok((select not enabled and credential_id is null from public.ai_free_accounts where id=(select account_id from private.ai_gemini_owner_connections where user_id='c1c1c1c1-c1c1-41c1-81c1-c1c1c1c1c1c1')),'new account remains disabled');
create temp table first_binding as select c.account_id,c.credential_id,b.vault_secret_id,c.workspace_id
from private.ai_gemini_owner_connections c join private.ai_provider_vault_bindings b on b.id=c.credential_id
where c.user_id='c1c1c1c1-c1c1-41c1-81c1-c1c1c1c1c1c1';
select ok((select v.secret<>'synthetic-byok-one-key' from first_binding f join vault.secrets v on v.id=f.vault_secret_id),'encrypted at rest');
select ok((select private.ai_gemini_owner_matches(account_id,credential_id,'c1c1c1c1-c1c1-41c1-81c1-c1c1c1c1c1c1',workspace_id,'models/fixture') from first_binding),'exact owner bound');
select ok((select not private.ai_gemini_owner_matches(account_id,credential_id,'c2c2c2c2-c2c2-42c2-82c2-c2c2c2c2c2c2',workspace_id,'models/fixture') from first_binding),'peer cannot claim key');
select ok((select not private.ai_gemini_owner_matches(account_id,credential_id,'c1c1c1c1-c1c1-41c1-81c1-c1c1c1c1c1c1',workspace_id,'models/other') from first_binding),'different model cannot claim key');
select throws_ok($q$select pg_temp.connection('save',0,'models/fixture','synthetic-byok-two-key')$q$,'P0002','connection revision changed','stale write denied');
select throws_ok($q$select pg_temp.connection('save',1,'models/fixture','synthetic-byok-two-key')$q$,'P0003','connection write cooldown','immediate replacement rate limited');
update private.ai_gemini_owner_connections set updated_at=now()-interval '1 minute' where user_id='c1c1c1c1-c1c1-41c1-81c1-c1c1c1c1c1c1';
select is(pg_temp.connection('save',1,'models/fixture','synthetic-byok-two-key')->>'revision','2','replacement increments revision');
select ok(not exists(select 1 from first_binding f join vault.secrets v on v.id=f.vault_secret_id),'replacement deletes old encrypted value');
select ok((select b.revoked_at is not null from first_binding f join private.ai_provider_vault_bindings b on b.id=f.credential_id),'old binding revoked');
select is(pg_temp.connection('disconnect',2)->>'state','disconnected','disconnect retires key');
select is(pg_temp.connection('get')->>'revision','3','disconnect increments revision');
select * from finish();
rollback;
