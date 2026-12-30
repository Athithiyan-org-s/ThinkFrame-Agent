-- Publication is an internal ledger change. There is no file transfer here.
-- Require the actual successful job and its retained inputs for bound plans.
begin;
create function private.aai_release_ready(p_artifact uuid,p_workspace uuid,p_actor uuid,p_version integer)
returns boolean language plpgsql security definer set search_path='' as $$
declare
  item private.aai_deliverable_artifacts%rowtype;
  run private.aai_bound_attempts%rowtype; links jsonb; ref jsonb; actual integer:=0;
begin
  select * into item from private.aai_deliverable_artifacts
    where id=p_artifact and workspace_id=p_workspace and actor_id=p_actor
      and status in ('draft','published') and content->'objective_version'=to_jsonb(p_version)
      and content_digest=encode(sha256(convert_to(content::text,'UTF8')),'hex');
  if not found then return false; end if;
  select a.* into run from private.aai_bound_attempts a join private.durable_jobs j
    on j.id=a.job_id and j.fence=a.job_fence and j.attempt=a.attempt and j.kind='team_run'
    join private.aai_execution_requests r on r.job_id=j.id and r.objective_id=j.resource_id
      and r.actor_id=j.actor_id and r.workspace_id=j.workspace_id and r.status='dispatched'
      and r.objective_version=a.objective_version
    where a.plan_id=item.plan_id and a.objective_version=p_version and j.resource_id=item.objective_id
      and j.workspace_id=p_workspace and j.actor_id=p_actor and j.state='succeeded'
      and j.cancel_requested_at is null and j.result->>'plan_id'=a.plan_id::text
      and j.result->>'status'='executed'
      and item.provenance->'claim'=jsonb_build_object('p_id',a.job_id,'p_worker',a.worker_id,'p_fence',a.job_fence)
    for share of j,r;
  if not found then return false; end if;
  if item.artifact_kind='final' then
    links:=item.content->'deliverable_outcomes';
    if jsonb_typeof(links) is distinct from 'array'
      or jsonb_array_length(links) not between 1 and 12
      or jsonb_array_length(links)<>(select count(*) from private.aai_bound_steps where plan_id=item.plan_id)
      or jsonb_array_length(links)<>(select count(distinct value->>'deliverable_id') from jsonb_array_elements(links))
      then return false; end if;
  else
    if item.content->'success' is distinct from 'true'::jsonb then return false; end if;
    links:=jsonb_build_array(jsonb_build_object('artifact_id',item.id,'digest',item.content_digest,
      'deliverable_id',item.step_id,'step_status','completed'));
  end if;
  for ref in select value from jsonb_array_elements(links) loop
    perform 1 from private.aai_deliverable_artifacts part
      join private.aai_bound_steps s on s.plan_id=part.plan_id and s.step_id=part.step_id
      join private.aai_execution_steps e on e.id=s.receipt and e.step_id=s.step_id
        and e.plan_id=s.plan_id and e.workspace_id=p_workspace and e.actor_id=p_actor
      left join private.aai_sandbox_dispatches d on d.job_id=run.job_id and d.job_fence=run.job_fence
        and d.step_id=s.step_id and d.plan_id=s.plan_id and d.outcome_id=e.id
      where part.id=(ref->>'artifact_id')::uuid and part.artifact_kind='intermediate'
        and part.status in ('draft','published') and part.objective_id=item.objective_id
        and part.plan_id=item.plan_id and part.workspace_id=p_workspace and part.actor_id=p_actor
        and part.provenance->'claim'=item.provenance->'claim'
        and part.provenance->>'execution_step_id'=e.id::text and part.step_id=ref->>'deliverable_id'
        and part.content_digest=ref->>'digest' and part.content_digest=encode(sha256(convert_to(part.content::text,'UTF8')),'hex')
        and part.content->'objective_version'=to_jsonb(p_version)
        and part.content->>'step_status'=e.status and e.status=ref->>'step_status'
        and (e.status<>'completed' or d.outcome_id is not null)
        and (part.content->'required'='false'::jsonb or e.status='completed')
      for share of part,s,e;
    if not found then return false; end if;
    if ref->>'step_status'='completed' then actual:=actual+1; end if;
  end loop;
  return actual>0;
end $$;
revoke all on function private.aai_release_ready(uuid,uuid,uuid,integer) from public,anon,authenticated,service_role;

-- Keep pre-migration legacy semantics for existing, unbound artifacts.
create function private.guard_bound_aai_publication() returns trigger
language plpgsql security definer set search_path='' as $$
begin
  if exists(select from private.aai_bound_attempts a where a.plan_id=old.plan_id) then
    if auth.uid() is distinct from old.actor_id or old.status<>'draft'
       or new.content is distinct from old.content or new.content_digest is distinct from old.content_digest
       or not private.aai_release_ready(old.id,old.workspace_id,old.actor_id,
           private.retained_artifact_revision(old.workspace_id,old.actor_id,old.objective_id)) then
      raise exception 'Current result evidence required' using errcode='23505'; end if;
  end if;
  return new;
end $$;
revoke all on function private.guard_bound_aai_publication() from public,anon,authenticated,service_role;
create trigger guard_bound_aai_publication before update of status on private.aai_deliverable_artifacts
  for each row when (new.status='published' and old.status is distinct from new.status)
  execute function private.guard_bound_aai_publication();

create function public.publish_reviewed_tool_result(p_workspace uuid,p_id uuid,p_version integer,p_plan uuid,
  p_artifact uuid,p_artifact_version integer,p_digest text,p_confirmed boolean)
returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); receipt jsonb;
begin
  if actor is null or p_confirmed is not true
    or private.retained_artifact_revision(p_workspace,actor,p_id) is distinct from p_version then
    raise exception 'Review the current result' using errcode='42501'; end if;
  perform 1 from private.aai_deliverable_artifacts a
    where a.id=p_artifact and a.actor_id=actor and a.workspace_id=p_workspace and a.objective_id=p_id
      and a.version=p_artifact_version and a.content_digest=p_digest and a.plan_id=p_plan for update;
  if not found or not private.aai_release_ready(p_artifact,p_workspace,actor,p_version) then
    raise exception 'Reviewed result changed' using errcode='23505'; end if;
  receipt:=private.publish_deliverable_artifact_impl(p_workspace,p_artifact);
  return receipt||jsonb_build_object('artifact_id',p_artifact,'plan_id',p_plan,'version',p_version,'digest',p_digest);
end $$;
revoke all on function public.publish_reviewed_tool_result(uuid,uuid,integer,uuid,uuid,integer,text,boolean)
  from public,anon,authenticated,service_role;
grant execute on function public.publish_reviewed_tool_result(uuid,uuid,integer,uuid,uuid,integer,text,boolean)
  to authenticated;
commit;
