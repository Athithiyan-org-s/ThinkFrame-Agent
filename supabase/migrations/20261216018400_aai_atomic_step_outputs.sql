-- The same RPC confirms both the outcome and the exact draft that it produced.
-- A lost response does not allow reissuing the operation or forging a draft.
begin;
alter table private.aai_bound_steps add column artifact uuid unique;

create or replace function public.record_execution_step(
  p_id uuid,p_workspace uuid,p_actor uuid,p_plan_id uuid,p_step_id text,p_agent_id text,
  p_capability text,p_arguments jsonb,p_status text,p_started_at timestamptz,p_completed_at timestamptz,
  p_result jsonb,p_error text,p_tokens_used integer,p_vram_used_mb integer,p_execution_time_ms integer,
  p_retry_count integer
) returns jsonb language plpgsql security definer set search_path='' as $$
declare
  a private.aai_bound_attempts%rowtype; acknowledgement jsonb; draft jsonb; info jsonb;
  objective uuid; title text; slot private.aai_bound_steps%rowtype;
begin
  if auth.role() is distinct from 'service_role' then raise exception 'Forbidden' using errcode='42501'; end if;
  acknowledgement:=private.record_execution_step_impl(p_id,p_workspace,p_actor,p_plan_id,p_step_id,p_agent_id,
    p_capability,p_arguments,p_status,p_started_at,p_completed_at,p_result,p_error,
    p_tokens_used,p_vram_used_mb,p_execution_time_ms,p_retry_count);
  select * into a from private.aai_bound_attempts where plan_id=p_plan_id;
  if not found then return acknowledgement; end if;
  select * into slot from private.aai_bound_steps where plan_id=p_plan_id and step_id=p_step_id
    and receipt=(acknowledgement->>'step_id')::uuid and artifact is null for update;
  if not found then raise exception 'Unconfirmed outcome' using errcode='23505'; end if;
  select objective_id,steps->(slot.position-1) into strict objective,info from private.aai_structured_plans
    where plan_id=p_plan_id and actor_id=p_actor and workspace_id=p_workspace;
  title:=coalesce(nullif(btrim(info->>'name'),''),p_step_id);
  while octet_length(title)>200 loop title:=left(title,-1); end loop;
  draft:=private.record_deliverable_artifact_impl(p_workspace,p_actor,p_plan_id,objective,p_step_id,p_step_id,
    'intermediate',title,jsonb_build_object('objective_version',a.objective_version,'required',info#>'{arguments,required}',
      'step_id',p_step_id,'success',p_status='completed','step_status',p_status,'result',p_result,'error',p_error),
    1,null,jsonb_build_object('plan_id',p_plan_id,'artifact_origin','execution_step',
      'execution_step_id',slot.receipt,'claim',jsonb_build_object('p_id',a.job_id,'p_worker',a.worker_id,'p_fence',a.job_fence)));
  if draft->>'status' is distinct from 'draft' or draft->>'artifact_id' is null then
    raise exception 'Missing step output' using errcode='23505'; end if;
  update private.aai_bound_steps set artifact=(draft->>'artifact_id')::uuid
    where plan_id=p_plan_id and step_id=p_step_id and receipt=slot.receipt and artifact is null;
  if not found then raise exception 'Step already saved' using errcode='23505'; end if;
  return acknowledgement||jsonb_build_object('artifact',draft);
end $$;
revoke all on function public.record_execution_step(uuid,uuid,uuid,uuid,text,text,text,jsonb,text,timestamptz,timestamptz,jsonb,text,integer,integer,integer,integer)
  from public,anon,authenticated,service_role;
grant execute on function public.record_execution_step(uuid,uuid,uuid,uuid,text,text,text,jsonb,text,timestamptz,timestamptz,jsonb,text,integer,integer,integer,integer)
  to service_role;

create function private.require_bound_output() returns trigger
language plpgsql security definer set search_path='' as $$
declare
  a private.aai_bound_attempts%rowtype; totals integer; successes integer;
begin
  select * into a from private.aai_bound_attempts where plan_id=new.plan_id;
  if not found then return new; end if;
  if new.provenance->'claim' is distinct from jsonb_build_object('p_id',a.job_id,'p_worker',a.worker_id,'p_fence',a.job_fence)
    or new.content->'objective_version' is distinct from to_jsonb(a.objective_version) then
    raise exception 'Draft attempt changed' using errcode='42501'; end if;
  if new.artifact_kind='intermediate' then
    perform 1 from private.aai_bound_steps s join private.aai_execution_steps e on e.id=s.receipt
      and e.plan_id=s.plan_id and e.step_id=s.step_id and e.workspace_id=new.workspace_id and e.actor_id=new.actor_id
      where s.plan_id=a.plan_id and s.step_id=new.step_id and s.artifact is null
        and new.provenance->>'execution_step_id'=e.id::text
        and new.content->>'step_status'=e.status and new.content->'success'=to_jsonb(e.status='completed')
        and new.content->'result'=coalesce(e.result,'null'::jsonb)
        and new.content->'error'=coalesce(to_jsonb(e.error),'null'::jsonb)
      for update of s;
    if not found then raise exception 'Draft differs from outcome' using errcode='23505'; end if;
  else
    select count(*),count(*) filter(where part.content->'success'='true'::jsonb) into totals,successes
      from private.aai_bound_steps s join private.aai_deliverable_artifacts part
        on part.id=s.artifact and part.plan_id=s.plan_id and part.step_id=s.step_id
      where s.plan_id=a.plan_id and part.status='draft'
        and new.content->'deliverable_outcomes'->(s.position-1)=jsonb_build_object(
          'deliverable_id',s.step_id,'required',part.content->'required','success',part.content->'success',
          'step_status',part.content->'step_status','artifact_id',part.id,'digest',part.content_digest);
    if totals=0 or new.content->'steps_total' is distinct from to_jsonb(totals)
      or new.content->'steps_succeeded' is distinct from to_jsonb(successes)
      or new.content->'execution_complete' is distinct from to_jsonb(totals=successes)
      or new.content->'step_artifacts_saved' is distinct from 'true'::jsonb then
      raise exception 'Unconfirmed synthesis' using errcode='23505'; end if;
  end if;
  return new;
end $$;
revoke all on function private.require_bound_output() from public,anon,authenticated,service_role;
create trigger require_bound_output before insert on private.aai_deliverable_artifacts
  for each row execute function private.require_bound_output();
commit;
