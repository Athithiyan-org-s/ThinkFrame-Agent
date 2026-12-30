begin;
select plan(5);
select ok(has_function_privilege('authenticated','public.queue_knowledge_ingest(uuid,uuid,text,text,text,text[])','EXECUTE'),'authenticated can queue bounded ingestion');
select ok(not has_function_privilege('anon','public.queue_knowledge_ingest(uuid,uuid,text,text,text,text[])','EXECUTE'),'anonymous cannot queue ingestion');
select ok(not has_function_privilege('authenticated','public.read_knowledge_ingest(uuid,uuid,bigint)','EXECUTE'),'user cannot read service job context');
select ok(not has_function_privilege('authenticated','public.finish_knowledge_ingest(uuid,uuid,bigint,text,jsonb)','EXECUTE'),'user cannot write embeddings');
select ok(has_function_privilege('service_role','public.finish_knowledge_ingest(uuid,uuid,bigint,text,jsonb)','EXECUTE'),'worker can commit fenced embeddings');
select * from finish();
rollback;
