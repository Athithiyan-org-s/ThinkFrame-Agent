begin;
-- Follow-up tools are selected by the human at schedule creation.
alter table private.workflow_schedules add column answer_tool text check(answer_tool in ('sha256','text_stats'));
alter table private.workflow_trigger_receipts add column answer_job uuid, add column answer_outcome text;
alter table private.tool_workflow_runs add column answer_source uuid;
create index workflow_pending_answer on private.workflow_trigger_receipts(created_at)
  where objective_job is not null and answer_outcome is null;

create or replace function private.workflow_schedule_projection(s private.workflow_schedules)
returns jsonb language sql stable security invoker set search_path='' as $$
  select jsonb_build_object('id',(s).id,'workspace_id',(s).workspace_id,'actor_id',(s).actor_id,
    'title',(s).title,'plan',(s).plan,'trigger_kind',(s).trigger_kind,'interval_minutes',(s).interval_minutes,
    'max_runs',(s).max_runs,'runs_created',(s).runs_created,
    'state',case when (s).state in ('active','paused') and (s).expires_at<=now() then 'expired' else (s).state end,
    'revision',(s).revision,'next_at',(s).next_at,'last_job_id',(s).last_job_id,'last_outcome',(s).last_outcome,
    'objective_node',(s).objective_node,'objective',(s).objective,
    'objective_job',r.objective_job,'objective_outcome',r.objective_outcome,
    'answer_tool',(s).answer_tool,'answer_job',r.answer_job,'answer_outcome',r.answer_outcome,
    'created_at',(s).created_at,'expires_at',(s).expires_at)
  from (select 1) seed left join private.workflow_trigger_receipts r on r.job_id=(s).last_job_id
$$;

create function private.schedule_answer_tool_impl(p_id uuid,p_workspace uuid,p_title text,p_plan jsonb,
  p_trigger text,p_interval integer,p_max_runs integer,p_consent boolean,p_node text,p_objective text,p_tool text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare existing boolean; s private.workflow_schedules%rowtype;
begin
  if p_tool is null or p_tool not in ('sha256','text_stats') or p_consent is distinct from true
    or jsonb_array_length(p_plan)>7 then raise exception 'Invalid continuation' using errcode='22023'; end if;
  perform pg_advisory_xact_lock(hashtextextended(p_id::text,13));
  existing:=exists(select from private.workflow_schedules where id=p_id);
  perform private.schedule_objective_impl(p_id,p_workspace,p_title,p_plan,p_trigger,p_interval,
    p_max_runs,p_consent,p_node,p_objective);
  if not existing then
    update private.workflow_schedules set answer_tool=p_tool where id=p_id;
    insert into public.audit_events(actor_user_id,workspace_id,event_type,metadata)
      values(auth.uid(),p_workspace,'workflow.answer_tool.authorized',jsonb_build_object('schedule_id',p_id,'tool',p_tool));
  end if;
  select * into strict s from private.workflow_schedules where id=p_id;
  if s.answer_tool is distinct from p_tool then raise exception 'Schedule conflict' using errcode='23505'; end if;
  return private.workflow_schedule_projection(s);
end $$;
create function public.schedule_answer_tool(p_id uuid,p_workspace uuid,p_title text,p_plan jsonb,
  p_trigger text,p_interval integer,p_max_runs integer,p_consent boolean,p_node text,p_objective text,p_tool text)
returns jsonb language sql security invoker set search_path='' as $$
  select private.schedule_answer_tool_impl(p_id,p_workspace,p_title,p_plan,p_trigger,p_interval,
    p_max_runs,p_consent,p_node,p_objective,p_tool)
$$;
revoke all on function private.schedule_answer_tool_impl(uuid,uuid,text,jsonb,text,integer,integer,boolean,text,text,text),
  public.schedule_answer_tool(uuid,uuid,text,jsonb,text,integer,integer,boolean,text,text,text)
  from public,anon,authenticated,service_role;
grant execute on function private.schedule_answer_tool_impl(uuid,uuid,text,jsonb,text,integer,integer,boolean,text,text,text),
  public.schedule_answer_tool(uuid,uuid,text,jsonb,text,integer,integer,boolean,text,text,text) to authenticated;

create function private.dispatch_answer_tool_impl() returns text
language plpgsql security definer set search_path='' as $$
declare event record; outcome text; child uuid;
begin
  select s.actor_id,s.workspace_id,s.state,s.expires_at,s.answer_tool,r.job_id,r.created_at,r.objective_job,
      j.state as job_state,octet_length(j.result->>'text') as bytes
    into event from private.workflow_trigger_receipts r join private.workflow_schedules s on s.id=r.schedule_id
    left join private.durable_jobs j on j.id=r.objective_job and j.actor_id=s.actor_id and j.workspace_id=s.workspace_id
      and j.kind='local_chat' and j.resource_id=j.id
    where r.answer_outcome is null and s.answer_tool is not null and r.objective_job is not null
      and (j.state is null or j.state not in ('queued','running'))
    order by r.created_at,r.job_id limit 1 for update of s,r skip locked;
  if not found then return 'idle'; end if;
  if event.state not in ('active','finished') or event.expires_at<=clock_timestamp()
    or event.created_at<clock_timestamp()-interval '20 minutes'
    or not private.job_actor_allowed(event.workspace_id,event.actor_id) then
    outcome:='authorization_expired';
  elsif event.job_state is distinct from 'succeeded' or event.bytes is null or event.bytes not between 1 and 8192
    or not exists(select from private.local_ai_runs where id=event.objective_job and expires_at>clock_timestamp()) then
    outcome:='answer_unavailable';
  else
    begin
      child:=gen_random_uuid();
      perform private.enqueue_tool_workflow_for_actor(child,event.workspace_id,event.actor_id,
        jsonb_build_array(jsonb_build_object('id','answer_result','tool',event.answer_tool,'input','')));
      update private.tool_workflow_runs set answer_source=event.objective_job where id=child;
      outcome:='queued';
    exception
      when sqlstate '22023' then child:=null; outcome:='capacity_skipped';
      when sqlstate '42501' then child:=null; outcome:='authorization_expired';
    end;
  end if;
  update private.workflow_trigger_receipts set answer_job=child,answer_outcome=outcome where job_id=event.job_id;
  return outcome;
end $$;
create function public.dispatch_answer_tool() returns text language sql security invoker set search_path='' as $$
  select private.dispatch_answer_tool_impl()
$$;
revoke all on function private.dispatch_answer_tool_impl(),public.dispatch_answer_tool()
  from public,anon,authenticated,service_role;
grant execute on function private.dispatch_answer_tool_impl(),public.dispatch_answer_tool() to service_role;

-- Keep only a reference. Re-resolve it on each pre/post authorization check.
alter function private.read_tool_workflow_context_impl(uuid,uuid,bigint) rename to read_workflow_lease;
revoke execute on function private.read_workflow_lease(uuid,uuid,bigint) from service_role;
create function private.read_tool_workflow_context_impl(p_id uuid,p_worker uuid,p_fence bigint)
returns jsonb language plpgsql security definer set search_path='' as $$
declare context jsonb; source_id uuid; answer text;
begin
  context:=private.read_workflow_lease(p_id,p_worker,p_fence);
  select answer_source into source_id from private.tool_workflow_runs where id=p_id;
  if source_id is null then return context; end if;
  select j.result->>'text' into answer from private.durable_jobs j join private.local_ai_runs r using(id)
    where j.id=source_id and j.resource_id=j.id and j.workspace_id=(context->>'workspace_id')::uuid
      and j.actor_id=(context->>'actor_id')::uuid and j.kind='local_chat' and j.state='succeeded'
      and r.expires_at>clock_timestamp() and jsonb_typeof(j.result->'text')='string';
  if answer is null or octet_length(answer) not between 1 and 8192 then
    raise exception 'Answer unavailable' using errcode='42501';
  end if;
  return jsonb_set(context,'{plan,0,input}',to_jsonb(answer));
end $$;
create or replace function public.read_tool_workflow_context(p_id uuid,p_worker uuid,p_fence bigint)
returns jsonb language sql security invoker set search_path='' as $$
  select private.read_tool_workflow_context_impl(p_id,p_worker,p_fence)
$$;
revoke all on function private.read_tool_workflow_context_impl(uuid,uuid,bigint) from public,anon,authenticated,service_role;
grant execute on function private.read_tool_workflow_context_impl(uuid,uuid,bigint) to service_role;
commit;
