-- Batch 02. Link reviewed direct intake to the existing atomic local route.
begin;

alter table private.objective_intakes add column admitted_proposal uuid;
alter table private.objective_intakes add constraint objective_admitted_proposal
  foreign key(id,admitted_proposal) references private.objective_plan_revisions(objective_id,proposal_id);

create function private.check_intake_route_root() returns trigger
language plpgsql security definer set search_path='' as $body$
declare intake private.objective_intakes%rowtype;
begin
  select * into intake from private.objective_intakes where id=new.root_id for update;
  if found and (intake.admitted_proposal is null or intake.cancelled_at is not null) then
    raise exception 'Saved objectives require a separately reviewed execution route' using errcode='42501';
  end if;
  return new;
end
$body$;
revoke all on function private.check_intake_route_root() from public,anon,authenticated,service_role;
create trigger objective_intake_route_guard before insert on private.route_roots
for each row execute function private.check_intake_route_root();

create function private.stop_admitted_objective_intake() returns trigger
language plpgsql security definer set search_path='' as $body$
begin
  if new.admitted_proposal is not null then
    perform public.stop_route_tree(new.workspace_id,new.id,true);
  end if;
  return new;
end
$body$;
revoke all on function private.stop_admitted_objective_intake() from public,anon,authenticated,service_role;
create trigger objective_intake_stop_route before update of cancelled_at on private.objective_intakes
for each row when (old.cancelled_at is null and new.cancelled_at is not null)
execute function private.stop_admitted_objective_intake();

create function private.check_intake_plan_admission() returns trigger
language plpgsql security definer set search_path='' as $body$
begin
  if exists(select 1 from private.objective_intakes where id=new.objective_id and admitted_proposal is not null) then
    raise exception 'An admitted objective keeps its exact proposal' using errcode='23505';
  end if;
  return new;
end
$body$;
revoke all on function private.check_intake_plan_admission() from public,anon,authenticated,service_role;
create trigger objective_intake_freeze_plan before insert on private.objective_plan_revisions
for each row execute function private.check_intake_plan_admission();

create function public.read_objective_launch(p_workspace uuid,p_id uuid,p_proposal uuid,p_digest text)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare actor uuid:=auth.uid(); intake private.objective_intakes%rowtype; proposal private.objective_plan_revisions%rowtype;
begin
  if actor is null or private.job_actor_allowed(p_workspace,actor) is not true then
    raise exception 'Objective scope unavailable' using errcode='42501';
  end if;
  select * into intake from private.objective_intakes where id=p_id and workspace_id=p_workspace and actor_id=actor;
  if not found or intake.erased_at is not null or intake.cancelled_at is not null
    or intake.expires_at<=clock_timestamp() or (intake.admitted_proposal is not null
      and intake.admitted_proposal is distinct from p_proposal) then
    raise exception 'Current objective launch unavailable' using errcode='42501';
  end if;
  select * into proposal from private.objective_plan_revisions where objective_id=p_id
    order by revision desc limit 1;
  if not found or proposal.proposal_id is distinct from p_proposal or proposal.digest is distinct from p_digest
    or proposal.intake_version<>intake.version or proposal.decision is distinct from 'accepted'
    or proposal.plan->>'strategy' is distinct from 'direct' or proposal.plan->'blockers' is distinct from '[]'::jsonb
    or intake.intake->'sources' is distinct from '[]'::jsonb
    or not (intake.answers ?& intake.clarification_ids) then
    raise exception 'Exact accepted direct proposal required' using errcode='23505';
  end if;
  return jsonb_build_object('id',p_id,'actor_id',actor,'workspace_id',p_workspace,
    'proposal_id',proposal.proposal_id,'digest',proposal.digest,'plan',proposal.plan,'intake',intake.intake,
    'answers',intake.answers,'expires_at',intake.expires_at,'admitted',intake.admitted_proposal is not null,
    'job',(select jsonb_build_object('id',j.id,'state',j.state,'deadline',j.deadline,'decision',d.decision)
      from private.durable_jobs j join private.route_decisions d on d.id=j.id
      where intake.admitted_proposal is not null and j.id=p_id));
end
$body$;
revoke all on function public.read_objective_launch(uuid,uuid,uuid,text) from public,anon,authenticated,service_role;
grant execute on function public.read_objective_launch(uuid,uuid,uuid,text) to authenticated;

create function public.launch_objective_intake(p_workspace uuid,p_id uuid,p_proposal uuid,p_digest text,
    p_prompt text,p_maximum integer,p_model text,p_route jsonb,p_context integer,p_context_profile jsonb,
    p_decision text,p_seconds integer,p_consent boolean)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare current_plan jsonb; result jsonb;
begin
  if p_id is null or p_consent is distinct from true or p_decision is null or p_decision !~ '^[a-f0-9]{64}$'
    or p_seconds is null or p_seconds not between 30 and 300 or p_context_profile is null then
    raise exception 'Confirm the exact local execution route' using errcode='42501';
  end if;
  perform pg_advisory_xact_lock(hashtextextended(p_id::text,0));
  perform 1 from private.objective_intakes where id=p_id and workspace_id=p_workspace and actor_id=auth.uid() for update;
  current_plan:=public.read_objective_launch(p_workspace,p_id,p_proposal,p_digest);
  if p_prompt is null or encode(extensions.digest(convert_to(p_prompt,'UTF8'),'sha256'),'hex')
      is distinct from current_plan->'plan'->>'prompt_digest'
    or (current_plan->>'expires_at')::timestamptz < clock_timestamp()+make_interval(secs=>p_seconds)
    or not exists (select 1 from jsonb_array_elements(current_plan->'plan'->'routes') candidate
       where candidate->>'state'='eligible' and candidate->>'model'=p_model
         and candidate->'deployment'=p_route and candidate->'output_ceiling'=to_jsonb(p_maximum)) then
    raise exception 'Approved input, deployment or deadline changed' using errcode='23505';
  end if;
  if current_plan->'admitted'='true'::jsonb then
    select jsonb_build_object('id',j.id,'workspace_id',j.workspace_id,'actor_id',j.actor_id,
        'kind',j.kind,'state',j.state,'deadline',j.deadline,'decision',d.decision) into result
      from private.durable_jobs j join private.route_decisions d on d.id=j.id
      where j.id=p_id and d.decision=p_decision;
    if not found then raise exception 'Objective already admitted' using errcode='23505'; end if;
    return result||jsonb_build_object('proposal_id',p_proposal,'reused',true);
  end if;
  update private.objective_intakes set admitted_proposal=p_proposal where id=p_id and admitted_proposal is null;
  result:=public.submit_intelligence_route(p_workspace,p_id,p_prompt,p_maximum,p_model,p_route,
    null,null,null,null,p_decision,p_seconds,true,4001280,0,0,0,p_context,'[]'::jsonb,p_context_profile);
  update private.local_ai_runs set agent_policy='{"roles":[],"support_tokens":0,"parallelism":1}'::jsonb
    where id=p_id and objective_checkpoint_version=0;
  if not found then raise exception 'Direct objective policy could not be bound' using errcode='40001'; end if;
  return result||jsonb_build_object('proposal_id',p_proposal,'reused',false);
end
$body$;
revoke all on function public.launch_objective_intake(uuid,uuid,uuid,text,text,integer,text,jsonb,integer,jsonb,text,integer,boolean)
  from public,anon,authenticated,service_role;
grant execute on function public.launch_objective_intake(uuid,uuid,uuid,text,text,integer,text,jsonb,integer,jsonb,text,integer,boolean)
  to authenticated;

commit;
