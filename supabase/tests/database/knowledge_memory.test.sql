begin;
create extension if not exists pgtap with schema extensions;
select plan(23);

insert into auth.users(id,email,raw_user_meta_data) values
('00000000-8a00-4000-8000-000000000001','knowledge-owner@test.local','{}'),
('00000000-8a00-4000-8000-000000000002','knowledge-viewer@test.local','{}'),
('00000000-8a00-4000-8000-000000000003','knowledge-outsider@test.local','{}');
select set_config('test.knowledge_workspace',id::text,true) from public.workspaces
where created_by='00000000-8a00-4000-8000-000000000001' and kind='personal';
insert into public.workspace_members(workspace_id,user_id,role,status,joined_at)
values(current_setting('test.knowledge_workspace')::uuid,'00000000-8a00-4000-8000-000000000002','viewer','active',now());

select ok(not has_function_privilege('anon','public.search_knowledge_documents(uuid,text,integer)','EXECUTE'),'anonymous access denied');
select ok(not has_column_privilege('authenticated','private.knowledge_chunks','embedding','UPDATE'),'caller cannot write trusted vector');
set local role authenticated;
set local request.jwt.claims='{"sub":"00000000-8a00-4000-8000-000000000001","role":"authenticated"}';
select set_config('test.shared_doc',public.register_knowledge_document(current_setting('test.knowledge_workspace')::uuid,'Guide','workspace','text/plain',array['blue ', 'blue tea'])::text,true);
select set_config('test.private_doc',public.register_knowledge_document(current_setting('test.knowledge_workspace')::uuid,'Diary','private','text/plain',array['private blue tea'])::text,true);
select set_config('test.private_pref',public.remember_preference(current_setting('test.knowledge_workspace')::uuid,'private preference','private',1)::text,true);
select set_config('test.shared_pref',public.remember_preference(current_setting('test.knowledge_workspace')::uuid,'shared preference','workspace',1)::text,true);

reset role;
update private.knowledge_chunks set embedding=array_fill(1.0::real,array[256])::extensions.vector,
  embedding_version='synthetic' where ordinal=0;
set local role authenticated;
select is((select count(*) from public.match_knowledge_chunks(current_setting('test.knowledge_workspace')::uuid,array_fill(1.0::real,array[256]),'synthetic',5)),2::bigint,'exact same-space vector retrieval finds positive matches');
select is((select count(*) from public.match_knowledge_chunks(current_setting('test.knowledge_workspace')::uuid,array_fill(1.0::real,array[256]),'other',5)),0::bigint,'embedding version mismatch is excluded');
select is((select count(*) from public.list_knowledge_documents(current_setting('test.knowledge_workspace')::uuid)),2::bigint,'author sees both documents');
select is((select start_character from public.search_knowledge_documents(current_setting('test.knowledge_workspace')::uuid,'tea',20) where document_id=current_setting('test.shared_doc')::uuid),5,'citation offsets match the source');
select is((select count(*) from public.search_knowledge_documents(current_setting('test.knowledge_workspace')::uuid,'blue tea',20)),2::bigint,'multi-term search requires both terms');
select is((select count(*) from public.search_knowledge_documents(current_setting('test.knowledge_workspace')::uuid,'nonexistent',20)),0::bigint,'unmatched terms return no chunks');
select throws_ok($q$select public.search_knowledge_documents(current_setting('test.knowledge_workspace')::uuid,'tea',21)$q$,'22023',null,'oversized result limit rejected');
select throws_ok($q$select public.register_knowledge_document(current_setting('test.knowledge_workspace')::uuid,'Large','private','text/plain',array_fill(repeat('t',1024),array[257]))$q$,'22023',null,'document byte cap enforced');
select throws_ok($q$select public.remember_preference(current_setting('test.knowledge_workspace')::uuid,'forever','private',91)$q$,'22023',null,'memory retention cap enforced');

set local request.jwt.claims='{"sub":"00000000-8a00-4000-8000-000000000002","role":"authenticated"}';
select is((select count(*) from public.list_knowledge_documents(current_setting('test.knowledge_workspace')::uuid)),1::bigint,'viewer sees shared documents only');
select is((select count(*) from public.search_knowledge_documents(current_setting('test.knowledge_workspace')::uuid,'private',5)),0::bigint,'search hides private text');
select is((select count(*) from public.list_knowledge_memories(current_setting('test.knowledge_workspace')::uuid)),1::bigint,'viewer sees shared memories only');
select ok(not public.forget_preference(current_setting('test.knowledge_workspace')::uuid,current_setting('test.shared_pref')::uuid),'other member cannot delete shared memory');
select throws_ok($q$select public.remember_preference(current_setting('test.knowledge_workspace')::uuid,'write','workspace',1)$q$,'42501',null,'viewer cannot publish memory');
set local request.jwt.claims='{"sub":"00000000-8a00-4000-8000-000000000003","role":"authenticated"}';
select is((select count(*) from public.match_knowledge_chunks(current_setting('test.knowledge_workspace')::uuid,array_fill(1.0::real,array[256]),'synthetic',5)),0::bigint,'other tenant cannot retrieve vectors');
select is((select count(*) from public.search_knowledge_documents(current_setting('test.knowledge_workspace')::uuid,'blue',5)),0::bigint,'other tenant cannot search shared documents');
select is((select count(*) from public.list_knowledge_memories(current_setting('test.knowledge_workspace')::uuid)),0::bigint,'other tenant cannot list shared memories');

set local request.jwt.claims='{"sub":"00000000-8a00-4000-8000-000000000001","role":"authenticated"}';
select ok(public.forget_knowledge_document(current_setting('test.knowledge_workspace')::uuid,current_setting('test.shared_doc')::uuid),'author deletes document');
select ok(public.forget_preference(current_setting('test.knowledge_workspace')::uuid,current_setting('test.private_pref')::uuid),'author deletes memory');
reset role;
select is((select count(*) from private.knowledge_chunks where document_id=current_setting('test.shared_doc')::uuid),0::bigint,'deletion removes stored chunks');
update private.knowledge_memories set created_at=now()-interval '2 days',expires_at=now()-interval '1 day' where id=current_setting('test.shared_pref')::uuid;
set local role authenticated;
select is((select count(*) from public.list_knowledge_memories(current_setting('test.knowledge_workspace')::uuid)),0::bigint,'expired memory cannot be retrieved');
select * from finish();
rollback;
