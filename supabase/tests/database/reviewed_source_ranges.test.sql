begin;
create extension if not exists pgtap with schema extensions;
select plan(1);

insert into auth.users(id,email,email_confirmed_at,raw_user_meta_data) values
  ('bd910000-0000-4000-8000-000000000001','excerpt-owner@example.test',now(),'{}'),
  ('bd910000-0000-4000-8000-000000000002','excerpt-reader@example.test',now(),'{}');

do $excerpts$
declare
  owner_id constant uuid := 'bd910000-0000-4000-8000-000000000001';
  other_id constant uuid := 'bd910000-0000-4000-8000-000000000002';
  workspace uuid;
  doc uuid; memory_id uuid;
  body text := 'excluded prefix'||repeat(repeat('🌏',480)||' ',2)||repeat('🌏',8)||'தமிழ்'||'excluded suffix';
  part text;
  src jsonb;
  span jsonb;
  result jsonb;
  changed jsonb; fragment jsonb;
  target uuid; proposal uuid; req uuid; fence uuid; proof text;
begin
  select id into strict workspace from public.workspaces where created_by=owner_id and kind='personal';
  perform set_config('request.jwt.claim.sub',owner_id::text,true);
  perform set_config('request.jwt.claim.role','authenticated',true);
  doc:=public.register_knowledge_document(workspace,'Reviewed range','private','text/plain',array[body]);
  src:=jsonb_build_object('kind','document','id',doc,'ordinal',0,
    'version',encode(sha256(convert_to(body,'UTF8')),'hex'),'digest',encode(sha256(convert_to(body,'UTF8')),'hex'));
  part:=substring(body from 981 for 10);
  span:=jsonb_build_object('start',980,'end',990,'digest',encode(sha256(convert_to(part,'UTF8')),'hex'));
  begin
    perform private.objective_local_knowledge(workspace,owner_id,jsonb_build_array(src),'');
    raise exception 'Whole reference exceeded its budget';
  exception when invalid_parameter_value then null;
  end;
  src:=src||jsonb_build_object('excerpt',span);
  result:=private.objective_local_knowledge(workspace,owner_id,jsonb_build_array(src),'Read');
  if position(part in result->>'input')=0 or position('excluded' in result::text)>0
     or result ? 'references' or octet_length(result->>'input')>2000 then
    raise exception 'Unexpected excerpt';
  end if;
  -- Count the canonical operation fragment, including JSON escapes,
  -- without returning any of its content to the coordinator.
  fragment:=jsonb_build_object('assigned_evidence',
    private.objective_group_context(workspace,owner_id,jsonb_build_array(src),'')->>'input',
    'group_digest',private.graph_model_payload_digest(jsonb_build_array(src)));
  result:=private.objective_local_knowledge(workspace,owner_id,
    jsonb_build_array(src||jsonb_build_object('assigned_to','work_1')),'Read');
  if result->>'input' is distinct from 'Read' or position(part in result::text)>0
    or result->'assigned_groups' is distinct from jsonb_build_object('work_1',
      jsonb_build_object('positions',jsonb_build_array(1),
        'bytes',octet_length(private.graph_model_canonical_json(fragment)))) then
    raise exception 'Missing or unsafe group size';
  end if;
  for changed in select value from jsonb_array_elements(jsonb_build_array(
    src||jsonb_build_object('digest',repeat('a',64)),
    src||jsonb_build_object('version',repeat('a',64)),
    src||jsonb_build_object('ordinal',1),
    jsonb_set(src,'{excerpt,digest}',to_jsonb(repeat('a',64))),
    jsonb_set(src,'{excerpt,end}','991'::jsonb)
  )) loop
    begin
      perform private.objective_local_knowledge(workspace,owner_id,jsonb_build_array(changed),'');
      raise exception 'Changed source was accepted';
    exception when insufficient_privilege then null;
    end;
  end loop;
  insert into public.workspace_members(workspace_id,user_id,role,status,joined_at)
    values(workspace,other_id,'viewer','active',now());
  begin
    perform private.objective_local_knowledge(workspace,other_id,jsonb_build_array(src),'');
    raise exception 'Another member read private text';
  exception when insufficient_privilege then null;
  end;
  begin
    perform private.objective_local_knowledge(workspace,owner_id,jsonb_build_array(src),repeat('a',1900));
    raise exception 'Oversized assembled prompt';
  exception when invalid_parameter_value then null;
  end;
  begin
    perform private.objective_local_knowledge(workspace,owner_id,
      jsonb_build_array(jsonb_set(src,'{excerpt,end}','1025'::jsonb)),'');
    raise exception 'Out of bounds excerpt was accepted';
  exception when invalid_parameter_value then null;
  end;
  if has_function_privilege('authenticated','private.objective_before_media(uuid,uuid,jsonb,text)','execute') then
    raise exception 'Private renderer exposed';
  end if;
  memory_id:=public.remember_preference(workspace,body,'private',1);
  select jsonb_build_object('kind','memory','id',memory_id,'version',created_at,
    'digest',src->>'digest','excerpt',span) into strict changed
    from private.knowledge_memories where id=memory_id;
  result:=private.objective_local_knowledge(workspace,owner_id,jsonb_build_array(changed),'Read');
  if position(part in result->>'input')=0 or position('excluded' in result::text)>0 then
    raise exception 'Unexpected memory excerpt';
  end if;
  begin
    perform private.objective_local_knowledge(workspace,owner_id,jsonb_build_array(
      changed||jsonb_build_object('version',now()-interval '1 minute')),'');
    raise exception 'Changed memory version accepted';
  exception when insufficient_privilege then null;
  end;
  insert into private.knowledge_memories(workspace_id,author_id,visibility,content,created_at,expires_at)
    values(workspace,owner_id,'private',body,now()-interval '2 days',now()-interval '1 day')
    returning changed||jsonb_build_object('id',id,'version',created_at) into changed;
  begin
    perform private.objective_local_knowledge(workspace,owner_id,jsonb_build_array(changed),'');
    raise exception 'Expired memory accepted';
  exception when insufficient_privilege then null;
  end;

  -- A prefix proposal can be committed once and safely read again.
  -- A stale source must not consume the revision or create a job.
  span:=jsonb_build_object('start',0,'end',8,'digest',encode(sha256(convert_to(left(body,8),'UTF8')),'hex'));
  src:=src-'excerpt';
  for fail in 0..1 loop
    target:=gen_random_uuid();
    proposal:=gen_random_uuid();
    req:=gen_random_uuid();
    if fail=1 then src:=src||jsonb_build_object('digest',repeat('a',64)); end if;
    perform public.objective_intake(workspace,target,'submit',jsonb_build_object(
      'surface','knowledge','privacy','local_only','instructions','Review the excerpt',
      'deliverables','[]'::jsonb,'missing_inputs','[]'::jsonb,'sources',jsonb_build_array(src)),null,null);
    fence:=gen_random_uuid();
    perform public.objective_planning_attempt(workspace,target,proposal,1,fence,'begin');
    result:=public.objective_plan_review(workspace,target,'propose',proposal,1,jsonb_build_object(
        'planning_fence',fence,'objective_id',target,'strategy','direct','execution_authorized',false,
        'requirements','[{"id":"review","required":true,"after":[],"outcome":"Review","completion":"Identify gaps"}]'::jsonb,
        'tasks','[{"id":"answer","action":"local","after":[],"deliverables":["review"]}]'::jsonb,
        'blockers',jsonb_build_array('exact_source_review_required'),
        'sources',jsonb_build_array(src||jsonb_build_object('state','retained_exact_reference',
          'suggestion',span,'characters',length(body))),
        'compaction',jsonb_build_object('method','utf8_prefix_review_v1','requires_revision',true)),null);
    proof:=result#>>'{proposals,0,digest}';
    begin
      result:=public.objective_apply_compaction(workspace,target,1,proposal,proof,req,
        jsonb_build_array(src||jsonb_build_object('excerpt',span)));
      if fail=1 or result->>'version' is distinct from '2'
         or result#>'{intake,sources,0,excerpt}' is distinct from span
         or result->'execution_authorized' is distinct from 'false'::jsonb then
        raise exception 'Incorrect source revision';
      end if;
      result:=public.objective_apply_compaction(workspace,target,1,proposal,proof,req,null);
      if result->>'version' is distinct from '2' then raise exception 'Replayed source revision'; end if;
    exception when insufficient_privilege then
      if fail=0 then raise; end if;
    end;
    if (select count(*) from private.objective_intake_revisions where objective_id=target)<>1-fail
      or exists(select from private.durable_jobs where resource_id=target) then
      raise exception 'Unexpected revision or job';
    end if;
  end loop;
end
$excerpts$;
select pass('Reviewed text ranges preserve exact private references');
select * from finish();
rollback;
