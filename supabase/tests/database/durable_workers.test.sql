begin;
create extension if not exists pgtap with schema extensions;
select plan(28);

select ok((select bool_and(relrowsecurity and relforcerowsecurity) from pg_class
  where oid in ('private.durable_jobs'::regclass,'private.durable_job_events'::regclass)),'queue tables force RLS');
select ok(not has_table_privilege('authenticated','private.durable_jobs','select'),'caller cannot enumerate jobs');
select ok(not has_table_privilege('service_role','private.durable_jobs','update'),'worker cannot bypass fenced RPC');
select ok(not has_function_privilege('authenticated','public.enqueue_durable_job(uuid,uuid,uuid,text,uuid,timestamptz,integer)','execute'),'caller cannot enqueue generic jobs');
select ok(not has_function_privilege('authenticated','public.claim_durable_job(uuid,integer,text[])','execute'),'caller cannot claim jobs');
select ok(not has_function_privilege('anon','public.cancel_durable_job(uuid,uuid)','execute'),'anonymous cannot cancel jobs');

insert into auth.users(id,email,email_confirmed_at,raw_user_meta_data) values
 ('a8100000-0000-4000-8000-000000000001','worker-owner@example.test',now(),'{}'),
 ('a8100000-0000-4000-8000-000000000002','worker-other@example.test',now(),'{}');
select set_config('worker.workspace',(select id::text from public.workspaces
 where created_by='a8100000-0000-4000-8000-000000000001' and kind='personal'),true);
select set_config('worker.deadline',(clock_timestamp()+interval '3 minutes')::text,true);
create function pg_temp.enqueue(n integer, actor uuid default 'a8100000-0000-4000-8000-000000000001')
returns jsonb language sql security invoker as $$
 select public.enqueue_durable_job(
 ('a8200000-0000-4000-8000-'||lpad(n::text,12,'0'))::uuid,
 current_setting('worker.workspace')::uuid,actor,'chat_response',
 ('a8300000-0000-4000-8000-'||lpad(n::text,12,'0'))::uuid,
 current_setting('worker.deadline')::timestamptz,3)
$$;
set local role service_role;
select throws_ok($q$select pg_temp.enqueue(1,'a8100000-0000-4000-8000-000000000002')$q$,'42501','Forbidden','cross tenant enqueue denied');
select is(pg_temp.enqueue(1)->>'state','queued','durable job queued');
select is(pg_temp.enqueue(1)->>'attempt','0','same request is idempotent');
select throws_ok($q$select public.enqueue_durable_job('a8200000-0000-4000-8000-000000000001',
 current_setting('worker.workspace')::uuid,'a8100000-0000-4000-8000-000000000001','agent_run',
 'a8300000-0000-4000-8000-000000000001',current_setting('worker.deadline')::timestamptz,3)$q$,
 '23505','Job idempotency conflict','changed bound kind denied');
select is(public.claim_durable_job('a8400000-0000-4000-8000-000000000001',20,array['chat_response'])->>'fence','1','first claim has fence one');
select is(public.claim_durable_job('a8400000-0000-4000-8000-000000000002',20,array['chat_response']),null::jsonb,'second worker cannot claim running job');
select is(public.heartbeat_durable_job('a8200000-0000-4000-8000-000000000001','a8400000-0000-4000-8000-000000000002',1,20),'LOST','wrong worker cannot renew lease');
select is(public.heartbeat_durable_job('a8200000-0000-4000-8000-000000000001','a8400000-0000-4000-8000-000000000001',1,20),'RENEWED','current fence renews lease');
reset role;

-- Test-only expired lease simulation; no production mutation.
update private.durable_jobs set lease_until=clock_timestamp()-interval '1 second'
 where id='a8200000-0000-4000-8000-000000000001';
set local role service_role;
select is(public.reap_durable_jobs(10),1,'expired lease requeued once');
select is(public.finish_durable_job('a8200000-0000-4000-8000-000000000001','a8400000-0000-4000-8000-000000000001',1,'succeeded','{"ok":true}',null),'LOST','stale worker cannot finish requeued job');
reset role;
update private.durable_jobs set available_at=clock_timestamp()-interval '1 second'
 where id='a8200000-0000-4000-8000-000000000001';
set local role service_role;
select is(public.claim_durable_job('a8400000-0000-4000-8000-000000000002',20,array['chat_response'])->>'fence','2','recovered claim increments fence');
select is(public.finish_durable_job('a8200000-0000-4000-8000-000000000001','a8400000-0000-4000-8000-000000000001',1,'succeeded','{"ok":true}',null),'LOST','stale fence cannot overwrite successor');
select is(public.finish_durable_job('a8200000-0000-4000-8000-000000000001','a8400000-0000-4000-8000-000000000002',2,'succeeded','{"ok":true}',null),'SUCCEEDED','current worker durably completes');
select is(public.read_durable_job('a8200000-0000-4000-8000-000000000001')->'result','{"ok":true}'::jsonb,'result persisted');
select is(pg_temp.enqueue(2)->>'state','queued','second job queued');
select is(public.claim_durable_job('a8400000-0000-4000-8000-000000000001',20,array['chat_response'])->>'fence','1','effect job claimed');
select is(public.mark_durable_job_effect('a8200000-0000-4000-8000-000000000002','a8400000-0000-4000-8000-000000000001',1),'MARKED','effect barrier written');
select is(public.mark_durable_job_effect('a8200000-0000-4000-8000-000000000002','a8400000-0000-4000-8000-000000000001',1),'ALREADY_MARKED','barrier cannot authorize repeated dispatch');
select is(public.finish_durable_job('a8200000-0000-4000-8000-000000000002','a8400000-0000-4000-8000-000000000001',1,'retry',null,'TRANSIENT'),'RECONCILIATION_REQUIRED','ambiguous effect cannot retry');
select is(pg_temp.enqueue(3)->>'state','queued','cancellation fixture queued');
reset role;
set local role authenticated;
select set_config('request.jwt.claim.sub','a8100000-0000-4000-8000-000000000002',true);
select throws_ok($q$select public.cancel_durable_job('a8200000-0000-4000-8000-000000000003',current_setting('worker.workspace')::uuid)$q$,'42501','Forbidden','foreign caller cannot cancel job');
select set_config('request.jwt.claim.sub','a8100000-0000-4000-8000-000000000001',true);
select is(public.cancel_durable_job('a8200000-0000-4000-8000-000000000003',current_setting('worker.workspace')::uuid),'CANCELLED','creator cancels queued job');
reset role;
select set_config('request.jwt.claim.sub','',true);
select * from finish();
rollback;
