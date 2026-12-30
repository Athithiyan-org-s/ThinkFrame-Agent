-- Batch 02. Execute eligible reviewed text teams through the existing durable local graph.
begin;

create or replace function public.read_objective_launch(p_workspace uuid,p_id uuid,p_proposal uuid,p_digest text)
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
    or proposal.plan->'blockers' is distinct from '[]'::jsonb
    or (proposal.plan->>'strategy' is distinct from 'direct' and (
      jsonb_typeof(proposal.plan->'local_graph'->'tasks') is distinct from 'array'
      or not private.workspace_feature_allowed(p_workspace,'agents')))
    or intake.intake->'sources' is distinct from '[]'::jsonb
    or not (intake.answers ?& intake.clarification_ids) then
    raise exception 'Exact accepted local proposal required' using errcode='23505';
  end if;
  return jsonb_build_object('id',p_id,'actor_id',actor,'workspace_id',p_workspace,
    'proposal_id',proposal.proposal_id,'digest',proposal.digest,'plan',proposal.plan,'intake',intake.intake,
    'answers',intake.answers,'expires_at',intake.expires_at,'admitted',intake.admitted_proposal is not null,
    'job',(select jsonb_build_object('id',j.id,'state',j.state,'deadline',j.deadline,'decision',d.decision)
      from private.durable_jobs j join private.route_decisions d on d.id=j.id
      where intake.admitted_proposal is not null and j.id=p_id));
end
$body$;

create function private.bind_reviewed_local_team() returns trigger
language plpgsql security definer set search_path='' as $body$
declare proposal jsonb; workspace uuid;
begin
  select p.plan,i.workspace_id into proposal,workspace from private.objective_intakes i
   join private.objective_plan_revisions p on p.objective_id=i.id and p.proposal_id=i.admitted_proposal
   where i.id=new.id;
  if proposal is not null and proposal->>'strategy' is distinct from 'direct' then
    if not private.workspace_feature_allowed(workspace,'agents')
      or jsonb_typeof(proposal->'local_policy') is distinct from 'object'
      or jsonb_typeof(proposal->'local_graph'->'tasks') is distinct from 'array' then
      raise exception 'Reviewed team is unavailable' using errcode='42501';
    end if;
    if jsonb_array_length(proposal->'local_graph'->'tasks') not between 2 and 3 then
      raise exception 'Invalid reviewed team size' using errcode='22023';
    end if;
    new.agent_policy:=proposal->'local_policy';
  end if;
  return new;
end
$body$;
revoke all on function private.bind_reviewed_local_team() from public,anon,authenticated,service_role;
create trigger bind_reviewed_local_team before update of agent_policy on private.local_ai_runs
for each row execute function private.bind_reviewed_local_team();

alter function public.read_local_ai_context(uuid,uuid,bigint) rename to read_local_context_before_intake_team;
alter function public.read_local_context_before_intake_team(uuid,uuid,bigint) set schema private;
revoke all on function private.read_local_context_before_intake_team(uuid,uuid,bigint)
  from public,anon,authenticated,service_role;
create function public.read_local_ai_context(p_id uuid,p_worker uuid,p_fence bigint) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare context jsonb; proposal jsonb;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode='42501';
  end if;
  context:=private.read_local_context_before_intake_team(p_id,p_worker,p_fence);
  select p.plan into proposal from private.objective_intakes i
   join private.objective_plan_revisions p on p.objective_id=i.id and p.proposal_id=i.admitted_proposal
   where i.id=p_id and i.workspace_id=(context->>'workspace_id')::uuid and i.actor_id=(context->>'actor_id')::uuid;
  if found and (proposal is null or proposal->>'strategy' is distinct from 'direct') then
    if not private.workspace_feature_allowed((context->>'workspace_id')::uuid,'agents')
      or jsonb_typeof(proposal->'local_graph') is distinct from 'object'
      or proposal->'local_policy' is distinct from context->'policy' then
      raise exception 'Reviewed team authority changed' using errcode='42501';
    end if;
    context:=context||jsonb_build_object('reviewed_plan',proposal->'local_graph');
  end if;
  return context;
end
$body$;
revoke all on function public.read_local_ai_context(uuid,uuid,bigint) from public,anon,authenticated,service_role;
grant execute on function public.read_local_ai_context(uuid,uuid,bigint) to service_role;
commit;
