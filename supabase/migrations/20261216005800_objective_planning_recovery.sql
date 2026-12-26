-- Batch 02. Fence advisory planner evaluation and expose identity-free pressure.
begin;

alter table private.objective_intakes add column clarification_requested boolean not null default false;
update private.objective_intakes set clarification_requested=cardinality(clarification_ids)>0;
create index objective_intakes_recent on private.objective_intakes(created_at);
create index objective_plan_revisions_recent on private.objective_plan_revisions(created_at);
create function private.note_objective_clarification() returns trigger
language plpgsql set search_path='' as $body$
begin
  new.clarification_requested:=cardinality(new.clarification_ids)>0;
  return new;
end
$body$;
revoke all on function private.note_objective_clarification() from public,anon,authenticated,service_role;
create trigger objective_intake_clarification before insert on private.objective_intakes
for each row execute function private.note_objective_clarification();

create table private.objective_planning_attempts (
  objective_id uuid not null references private.objective_intakes(id) on delete cascade,
  proposal_id uuid not null,
  intake_version integer not null,
  fence uuid not null,
  started_at timestamptz not null,
  finished_at timestamptz,
  state text not null check(state in ('running','completed','unavailable','invalid','authorization_blocked')),
  recoveries integer not null default 0 check(recoveries between 0 and 3),
  primary key(objective_id,proposal_id),
  check ((state='running')=(finished_at is null))
);
create index objective_planning_recent on private.objective_planning_attempts(started_at);
alter table private.objective_planning_attempts enable row level security;
alter table private.objective_planning_attempts force row level security;
revoke all on private.objective_planning_attempts from public,anon,authenticated,service_role;

create function public.objective_planning_attempt(p_workspace uuid,p_id uuid,p_proposal uuid,p_version integer,
    p_fence uuid,p_operation text) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare
  actor uuid:=auth.uid();
  intake private.objective_intakes%rowtype;
  attempt private.objective_planning_attempts%rowtype;
  now_value timestamptz;
begin
  if actor is null or p_proposal is null or p_version is null or p_fence is null
    or private.job_actor_allowed(p_workspace,actor) is not true then
    raise exception 'Planning scope unavailable' using errcode='42501';
  end if;
  if p_operation is null or p_operation not in ('begin','unavailable','invalid','authorization_blocked') then
    raise exception 'Invalid planning transition' using errcode='22023';
  end if;
  select * into intake from private.objective_intakes where id=p_id and workspace_id=p_workspace
    and actor_id=actor for update;
  if not found then raise exception 'Planning scope unavailable' using errcode='42501'; end if;
  now_value:=clock_timestamp();
  select * into attempt from private.objective_planning_attempts
    where objective_id=p_id and proposal_id=p_proposal;
  if p_operation='begin' then
    if intake.erased_at is not null or intake.cancelled_at is not null or intake.admitted_proposal is not null
      or intake.expires_at<=now_value or intake.version<>p_version or not (intake.answers ?& intake.clarification_ids)
      or attempt.proposal_id is not null and (attempt.intake_version<>p_version or attempt.state='completed'
        or attempt.recoveries>=3)
      or exists (
        select 1 from private.objective_planning_attempts
          where objective_id=p_id and state='running' and started_at>now_value-interval '30 seconds'
      ) then
      raise exception 'Planning state changed or evaluation is already active' using errcode='23505';
    end if;
    if attempt.proposal_id is null then
      if (select count(*) from private.objective_planning_attempts where objective_id=p_id)>=16 then
        raise exception 'Objective planning allowance exhausted' using errcode='23505';
      end if;
      insert into private.objective_planning_attempts(objective_id,proposal_id,intake_version,fence,started_at,state)
        values(p_id,p_proposal,p_version,p_fence,now_value,'running');
    else
      update private.objective_planning_attempts set fence=p_fence,started_at=now_value,finished_at=null,
        state='running',recoveries=recoveries+1 where objective_id=p_id and proposal_id=p_proposal;
    end if;
  else
    update private.objective_planning_attempts set state=p_operation,finished_at=now_value
      where objective_id=p_id and proposal_id=p_proposal and intake_version=p_version and fence=p_fence and state='running';
  end if;
  return jsonb_build_object('id',p_id,'proposal_id',p_proposal,'state',p_operation);
end
$body$;
revoke all on function public.objective_planning_attempt(uuid,uuid,uuid,integer,uuid,text)
  from public,anon,authenticated,service_role;
grant execute on function public.objective_planning_attempt(uuid,uuid,uuid,integer,uuid,text) to authenticated;

create function private.complete_objective_planning_attempt() returns trigger
language plpgsql security definer set search_path='' as $body$
begin
  update private.objective_planning_attempts set state='completed',finished_at=clock_timestamp()
    where objective_id=new.objective_id and proposal_id=new.proposal_id and intake_version=new.intake_version
      and state='running' and fence::text=new.plan->>'planning_fence'
      and started_at>clock_timestamp()-interval '30 seconds';
  if not found then
    raise exception 'Planning evaluation fence expired or changed' using errcode='23505';
  end if;
  new.plan:=new.plan-'planning_fence';
  new.digest:=encode(extensions.digest(convert_to(jsonb_build_array(
    new.objective_id,new.proposal_id,new.intake_version,new.plan)::text,'UTF8'),'sha256'),'hex');
  return new;
end
$body$;
revoke all on function private.complete_objective_planning_attempt() from public,anon,authenticated,service_role;
create trigger objective_planning_attempt_completed before insert on private.objective_plan_revisions
for each row execute function private.complete_objective_planning_attempt();

alter function public.worker_pressure(text) rename to worker_pressure_before_objective_intake;
alter function public.worker_pressure_before_objective_intake(text) set schema private;
revoke all on function private.worker_pressure_before_objective_intake(text) from public,anon,authenticated,service_role;
create function public.worker_pressure(p_kind text) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare base jsonb; intake jsonb; attempts jsonb; proposals jsonb; seen_at timestamptz:=statement_timestamp();
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode='42501';
  end if;
  base:=private.worker_pressure_before_objective_intake(p_kind);
  if p_kind is distinct from 'local_chat' then return base; end if;
  select jsonb_build_object('objectives_received',count(*),
    'objective_clarifications',count(*) filter(where clarification_requested),
    'objective_clarification_pending',count(*) filter(where cancelled_at is null and expires_at>seen_at
      and not (answers ?& clarification_ids)))
    into intake from private.objective_intakes where created_at>=seen_at-interval '24 hours';
  select jsonb_build_object('objective_single_agent_plans',count(*) filter(where plan->>'strategy'='direct'),
    'objective_multi_agent_plans',count(*) filter(where plan->>'strategy' in ('dependent','parallel','mixed')),
    'objective_plan_details_unavailable',count(*) filter(where plan is null),
    'objective_capability_unavailable',count(*) filter(where plan->'blockers' ?| array['local_text_unavailable','no_eligible_local_route']),
    'objective_context_rejected',count(*) filter(where plan->'blockers' ? 'context_payload_exceeds_route_limit'),
    'objective_resource_blocked',count(*) filter(where plan->'blockers' ?| array['deadline_too_close','resource_review_required']),
    'objective_review_blocked',count(*) filter(where plan->'blockers' ?| array[
      'exact_source_review_required','specialized_operation_review_required','graph_operation_review_required']))
    into proposals from private.objective_plan_revisions where created_at>=seen_at-interval '24 hours';
  select jsonb_build_object('objective_planning_active',count(*) filter(where state='running' and started_at>seen_at-interval '30 seconds'),
    'objective_planning_interrupted',count(*) filter(where state='running' and started_at<=seen_at-interval '30 seconds'),
    'objective_planning_failures',count(*) filter(where state in ('unavailable','invalid','authorization_blocked')),
    'objective_invalid_plans',count(*) filter(where state='invalid'),
    'objective_authorization_blocked',count(*) filter(where state='authorization_blocked'),
    'objective_planning_recoveries',coalesce(sum(recoveries),0),
    'objective_planning_completed',count(*) filter(where state='completed'),
    'objective_planning_duration_ms',coalesce(sum(greatest(0,floor(extract(epoch from finished_at-started_at)*1000)))
       filter(where state='completed'),0)::bigint)
    into attempts from private.objective_planning_attempts where started_at>=seen_at-interval '24 hours';
  return base||intake||proposals||attempts;
end
$body$;
revoke all on function public.worker_pressure(text) from public,anon,authenticated,service_role;
grant execute on function public.worker_pressure(text) to service_role;

commit;
