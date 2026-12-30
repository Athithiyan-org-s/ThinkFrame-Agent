-- Batch 02. Preserve caller-authored objective edits and clarification lineage.
begin;

create table private.objective_intake_revisions (
  objective_id uuid not null references private.objective_intakes(id) on delete cascade,
  request_id uuid not null,
  previous_version integer not null check(previous_version between 1 and 14),
  received_at timestamptz not null default clock_timestamp(),
  previous_intake jsonb,
  previous_clarifications jsonb,
  next_digest text not null check(next_digest ~ '^[a-f0-9]{64}$'),
  primary key(objective_id,request_id),
  unique(objective_id,previous_version)
);
alter table private.objective_intake_revisions enable row level security;
alter table private.objective_intake_revisions force row level security;
revoke all on private.objective_intake_revisions from public,anon,authenticated,service_role;

create function private.erase_objective_intake_revisions() returns trigger
language plpgsql security definer set search_path='' as $body$
begin
  update private.objective_intake_revisions set previous_intake=null,previous_clarifications=null
    where objective_id=new.id and previous_intake is not null;
  return new;
end
$body$;
revoke all on function private.erase_objective_intake_revisions() from public,anon,authenticated,service_role;
create trigger objective_revision_retention after update of erased_at on private.objective_intakes
for each row when (old.erased_at is null and new.erased_at is not null)
execute function private.erase_objective_intake_revisions();

alter function public.objective_intake(uuid,uuid,text,jsonb,uuid,integer) rename to objective_intake_before_revision;
alter function public.objective_intake_before_revision(uuid,uuid,text,jsonb,uuid,integer) set schema private;
revoke all on function private.objective_intake_before_revision(uuid,uuid,text,jsonb,uuid,integer)
  from public,anon,authenticated,service_role;
create function public.objective_intake(p_workspace uuid,p_id uuid,p_operation text,
   p_data jsonb,p_request uuid,p_version integer) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare
  actor uuid:=auth.uid();
  intake private.objective_intakes%rowtype;
  history jsonb;
  receipt private.objective_intake_revisions%rowtype;
  prior jsonb;
  changed_deadline timestamptz;
  digest text;
  requested_ids text[];
  result jsonb;
  execution jsonb;
  mapped_operation text:=p_operation;
begin
  if actor is null or private.job_actor_allowed(p_workspace,actor) is not true then
    raise exception 'Objective scope unavailable' using errcode='42501';
  end if;
  if p_operation='submit' then
    -- Keep the intake lock order used by the original submit operation.
    perform pg_advisory_xact_lock(hashtextextended(p_workspace::text||':'||actor::text,55120));
    perform pg_advisory_xact_lock(hashtextextended(p_id::text,0));
  end if;
  select * into intake from private.objective_intakes where id=p_id and workspace_id=p_workspace
    and actor_id=actor for update;
  if p_operation='clarify' and intake.id is not null and not exists (
    select 1 from jsonb_array_elements(intake.revisions) item where item->>'request_id'=p_request::text
  ) and (intake.version>=15 or p_data ? 'source_evidence') then
    raise exception 'Revise the objective and select its source before resuming' using errcode='23505';
  end if;

  if p_operation='clarify' and exists (
    select 1 from private.objective_intake_revisions r
      cross join lateral jsonb_array_elements(r.previous_clarifications) item
      where r.objective_id=p_id and intake.id is not null and item->>'request_id'=p_request::text
  ) then
    raise exception 'Clarification belongs to an earlier objective revision' using errcode='23505';
  end if;

  if p_operation='revise' then
    if intake.id is null or p_request is null or p_version is null
      or jsonb_typeof(p_data) is distinct from 'object' or octet_length(p_data::text)>24576
      or jsonb_typeof(p_data->'instructions') is distinct from 'string'
      or nullif(btrim(p_data->>'instructions'),'') is null or octet_length(p_data->>'instructions')>2400
      or jsonb_typeof(p_data->'missing_inputs') is distinct from 'array'
      or coalesce(p_data->>'surface','') not in ('chat','agent_studio','workflow','productivity','knowledge','media')
      or coalesce(p_data->>'privacy','') not in ('local_only','review_hosted') then
      raise exception 'Invalid objective revision' using errcode='22023';
    end if;
    digest:=encode(extensions.digest(convert_to(p_data::text,'UTF8'),'sha256'),'hex');
    select * into receipt from private.objective_intake_revisions where objective_id=p_id and request_id=p_request;
    if receipt.request_id is not null then
      if receipt.previous_version is distinct from p_version or receipt.next_digest is distinct from digest then
        raise exception 'Revision identity already bound' using errcode='23505';
      end if;
    else
      if intake.cancelled_at is not null or intake.admitted_proposal is not null or intake.erased_at is not null
        or intake.expires_at<=clock_timestamp() or intake.version<>p_version or intake.version>=15
        or (select count(*) from private.objective_intake_revisions where objective_id=p_id)>=6 then
        raise exception 'Objective version is no longer editable' using errcode='23505';
      end if;
      if jsonb_array_length(p_data->'missing_inputs')>8 or exists (
        select 1 from jsonb_array_elements(p_data->'missing_inputs') item
        where coalesce(item->>'id','') !~ '^[a-z][a-z0-9_-]{0,31}$'
          or jsonb_typeof(item->'question') is distinct from 'string'
          or nullif(btrim(item->>'question'),'') is null or char_length(item->>'question')>400
      ) then
        raise exception 'Invalid clarification requirements' using errcode='22023';
      end if;
      select array(select distinct item->>'id' from jsonb_array_elements(p_data->'missing_inputs') item
        order by item->>'id') into requested_ids;
      if cardinality(requested_ids)<>jsonb_array_length(p_data->'missing_inputs') then
        raise exception 'Duplicate clarification identity' using errcode='22023';
      end if;
      changed_deadline:=(p_data->>'deadline')::timestamptz;
      if changed_deadline is not null and (not isfinite(changed_deadline) or changed_deadline<=clock_timestamp()) then
        raise exception 'Objective deadline elapsed' using errcode='22023';
      end if;
      insert into private.objective_intake_revisions(objective_id,request_id,previous_version,
          previous_intake,previous_clarifications,next_digest)
        values(p_id,p_request,p_version,intake.intake,intake.revisions,digest);
      update private.objective_intakes set intake=p_data,version=version+1,clarification_ids=requested_ids,
        clarification_requested=clarification_requested or cardinality(requested_ids)>0,answers='{}',revisions='[]',
        expires_at=least(expires_at,changed_deadline)
        where id=p_id;
    end if;
    mapped_operation:='read';
    p_data:=null; p_request:=null; p_version:=null;
  elsif p_operation='submit' and intake.id is not null then
    select previous_intake into prior from private.objective_intake_revisions where objective_id=p_id
      order by previous_version limit 1;
    if found then
      if prior is distinct from p_data or p_request is not null or p_version is not null then
        raise exception 'Objective identity already bound' using errcode='23505';
      end if;
      mapped_operation:='read';
      p_data:=null;
    end if;
  end if;

  result:=private.objective_intake_before_revision(p_workspace,p_id,mapped_operation,p_data,p_request,p_version);
  select coalesce(jsonb_agg(jsonb_build_object('request_id',r.request_id,'previous_version',r.previous_version,
    'created_at',r.received_at,'intake',case when result->'intake'<>'null'::jsonb then r.previous_intake end,
    'clarifications',case when result->'intake'<>'null'::jsonb then r.previous_clarifications end) order by r.previous_version),
    '[]'::jsonb)
    into history from private.objective_intake_revisions r where r.objective_id=p_id;
  if intake.admitted_proposal is not null then
    select jsonb_build_object('id',j.id,'state',j.state,'deadline',j.deadline,
        'cancellation_requested',j.cancel_requested_at is not null,'proposal_id',intake.admitted_proposal)
      into execution from private.durable_jobs j
      where j.id=p_id and j.workspace_id=p_workspace and j.actor_id=actor;
    if execution is null then
      execution:=jsonb_build_object('id',p_id,'state','history_unavailable','proposal_id',intake.admitted_proposal);
    end if;
    if result->>'state'='ready_for_planning' then
      result:=result||jsonb_build_object('state','admitted');
    end if;
  end if;
  return result||jsonb_build_object('intake_history',history,'execution',execution);
end
$body$;
revoke all on function public.objective_intake(uuid,uuid,text,jsonb,uuid,integer)
  from public,anon,authenticated,service_role;
grant execute on function public.objective_intake(uuid,uuid,text,jsonb,uuid,integer) to authenticated;

commit;
