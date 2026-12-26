-- Batch 02. Advisory plan revisions and independent owner review.
begin;

create table private.objective_plan_revisions (
  objective_id uuid not null references private.objective_intakes(id) on delete cascade,
  proposal_id uuid not null,
  revision integer not null check(revision between 1 and 8),
  intake_version integer not null,
  digest text not null check(digest ~ '^[a-f0-9]{64}$'),
  plan jsonb,
  created_at timestamptz not null default clock_timestamp(),
  decision text check(decision in ('accepted','rejected')),
  decided_at timestamptz,
  primary key(objective_id,proposal_id),
  unique(objective_id,revision),
  check ((decision is null)=(decided_at is null)),
  check (plan is null or (jsonb_typeof(plan)='object' and octet_length(plan::text)<=65536))
);
alter table private.objective_plan_revisions enable row level security;
alter table private.objective_plan_revisions force row level security;
revoke all on private.objective_plan_revisions from public,anon,authenticated,service_role;

create function private.erase_objective_plan_payloads() returns trigger
language plpgsql security definer set search_path='' as $body$
begin
  update private.objective_plan_revisions set plan=null
    where objective_id=new.id and plan is not null;
  return new;
end
$body$;
revoke all on function private.erase_objective_plan_payloads() from public,anon,authenticated,service_role;
create trigger objective_intake_retention after update of erased_at on private.objective_intakes
for each row when (old.erased_at is null and new.erased_at is not null)
execute function private.erase_objective_plan_payloads();

create function public.objective_plan_review(p_workspace uuid,p_id uuid,p_operation text,
    p_proposal uuid,p_version integer,p_plan jsonb,p_digest text) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare
  actor uuid:=auth.uid();
  intake private.objective_intakes%rowtype;
  proposal private.objective_plan_revisions%rowtype;
  next_revision integer;
  rows jsonb;
  visible boolean;
  eligible boolean;
  now_value timestamptz;
begin
  if actor is null or p_id is null or private.job_actor_allowed(p_workspace,actor) is not true then
    raise exception 'Objective review scope unavailable' using errcode='42501';
  end if;
  if p_operation is null or p_operation not in ('read','propose','accept','reject')
    or (p_operation='read' and (p_proposal is not null or p_version is not null or p_plan is not null or p_digest is not null))
    or (p_operation='propose' and (p_digest is not null or p_version is null or p_proposal is null))
    or (p_operation in ('accept','reject') and (p_plan is not null or p_version is null
      or p_proposal is null or coalesce(p_digest,'') !~ '^[a-f0-9]{64}$')) then
    raise exception 'Invalid plan review command' using errcode='22023';
  end if;
  select * into intake from private.objective_intakes where id=p_id and workspace_id=p_workspace
    and actor_id=actor for update;
  if not found then raise exception 'Objective review scope unavailable' using errcode='42501'; end if;
  now_value:=clock_timestamp();
  visible:=intake.erased_at is null and now_value<intake.expires_at;
  eligible:=visible and intake.cancelled_at is null and intake.answers ?& intake.clarification_ids;
  select coalesce(max(revision),0)+1 into next_revision from private.objective_plan_revisions where objective_id=p_id;
  if p_operation<>'read' then
    select * into proposal from private.objective_plan_revisions where objective_id=p_id and proposal_id=p_proposal;
    if p_operation='propose' and proposal.proposal_id is not null then
      if proposal.intake_version<>p_version then
        raise exception 'Proposal identity already bound' using errcode='23505';
      end if;
    elsif not eligible or intake.version<>p_version then
      raise exception 'Objective cannot be reviewed at this version' using errcode='23505';
    elsif p_operation='propose' then
      if next_revision>8 or jsonb_typeof(p_plan) is distinct from 'object' or octet_length(p_plan::text)>65536
        or p_plan->'execution_authorized' is distinct from 'false'::jsonb
        or p_plan->>'objective_id' is distinct from p_id::text
        or coalesce(p_plan->>'strategy','') not in ('direct','dependent','parallel','mixed')
        or jsonb_typeof(p_plan->'tasks') is distinct from 'array'
        or jsonb_typeof(p_plan->'blockers') is distinct from 'array' then
        raise exception 'Unsupported bounded plan' using errcode='22023';
      end if;
      if jsonb_array_length(p_plan->'tasks') not between 1 and 15 then
        raise exception 'Unsupported task count' using errcode='22023';
      end if;
      insert into private.objective_plan_revisions(objective_id,proposal_id,revision,intake_version,digest,plan)
      values(p_id,p_proposal,next_revision,p_version,
        encode(extensions.digest(convert_to(jsonb_build_array(p_id,p_proposal,p_version,p_plan)::text,'UTF8'),'sha256'),'hex'),
        p_plan);
      next_revision:=next_revision+1;
    else
      if proposal.proposal_id is null or proposal.intake_version<>p_version
        or proposal.digest is distinct from p_digest
        or (proposal.decision is not null and proposal.decision<>p_operation||'ed')
        or (proposal.decision is null and proposal.revision<>next_revision-1) then
        raise exception 'Plan review changed' using errcode='23505';
      end if;
      update private.objective_plan_revisions set decision=p_operation||'ed',decided_at=now_value
        where objective_id=p_id and proposal_id=p_proposal and decision is null;
    end if;
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('id',p.proposal_id,'revision',p.revision,'digest',p.digest,
    'intake_version',p.intake_version,'created_at',p.created_at,'decision',p.decision,'decided_at',p.decided_at,
    'state',case when not visible then 'expired' when intake.cancelled_at is not null then 'cancelled'
      when intake.version<>p.intake_version or p.revision<>next_revision-1 then 'superseded'
      else coalesce(p.decision,'awaiting_review') end,
    'plan',case when visible then p.plan end) order by p.revision),'[]'::jsonb)
    into rows from private.objective_plan_revisions p where p.objective_id=p_id;
  return jsonb_build_object('id',p_id,'workspace_id',p_workspace,'actor_id',actor,
    'execution_authorized',false,'proposals',rows);
end
$body$;
revoke all on function public.objective_plan_review(uuid,uuid,text,uuid,integer,jsonb,text)
  from public,anon,authenticated,service_role;
grant execute on function public.objective_plan_review(uuid,uuid,text,uuid,integer,jsonb,text) to authenticated;

commit;
