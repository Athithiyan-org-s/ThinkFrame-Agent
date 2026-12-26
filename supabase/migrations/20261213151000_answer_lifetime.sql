begin;
-- Keep the historical UUID for display, but lose authorization permanently
-- when the underlying job is forgotten. Never infer a binding retrospectively.
alter table private.workflow_trigger_receipts add column retained_objective uuid
  references private.durable_jobs(id) on delete set null;
create index live_schedule_objective on private.workflow_trigger_receipts(retained_objective)
  where retained_objective is not null;
create index schedule_result_job on private.workflow_trigger_receipts(answer_job)
  where answer_job is not null;

create function private.bind_follow_up() returns trigger
language plpgsql security invoker set search_path='' as $$
begin
  if old.objective_job is null and new.objective_job is not null then
    new.retained_objective:=new.objective_job;
  end if;
  return new;
end $$;
revoke all on function private.bind_follow_up() from public,anon,authenticated,service_role;
create trigger bind_follow_up before update of objective_job on private.workflow_trigger_receipts
  for each row execute function private.bind_follow_up();

create or replace function private.dispatch_answer_tool_impl() returns text
language plpgsql security definer set search_path='' as $$
declare event record; outcome text; child uuid;
begin
  select s.actor_id,s.workspace_id,s.state,s.expires_at,s.answer_tool,r.job_id,r.created_at,r.objective_job,
      j.state as job_state,octet_length(j.result->>'text') as bytes
    into event from private.workflow_trigger_receipts r join private.workflow_schedules s on s.id=r.schedule_id
    left join private.durable_jobs j on j.id=r.objective_job and j.id=r.retained_objective and j.actor_id=s.actor_id and j.workspace_id=s.workspace_id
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

create or replace function private.read_tool_workflow_context_impl(p_id uuid,p_worker uuid,p_fence bigint)
returns jsonb language plpgsql security definer set search_path='' as $$
declare context jsonb; source_id uuid; answer text;
begin
  context:=private.read_workflow_lease(p_id,p_worker,p_fence);
  select answer_source into source_id from private.tool_workflow_runs where id=p_id;
  if source_id is null then return context; end if;
  select j.result->>'text' into answer from private.durable_jobs j join private.local_ai_runs r using(id)
    join private.workflow_trigger_receipts receipt
      on receipt.answer_job=p_id and receipt.retained_objective=j.id and receipt.objective_job=j.id
    join private.workflow_schedules s on s.id=receipt.schedule_id
      and s.state in ('active','finished') and s.expires_at>clock_timestamp()
      and s.actor_id=j.actor_id and s.workspace_id=j.workspace_id and s.answer_tool=context#>>'{plan,0,tool}'
    where j.id=source_id and j.resource_id=j.id and j.workspace_id=(context->>'workspace_id')::uuid
      and j.actor_id=(context->>'actor_id')::uuid and j.kind='local_chat' and j.state='succeeded'
      and r.expires_at>clock_timestamp() and jsonb_typeof(j.result->'text')='string';
  if answer is null or octet_length(answer) not between 1 and 8192 then
    raise exception 'Answer unavailable' using errcode='42501';
  end if;
  return jsonb_set(context,'{plan,0,input}',to_jsonb(answer));
end $$;

commit;
