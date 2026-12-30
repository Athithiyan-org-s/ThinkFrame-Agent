-- Batch 02. Retained, private planning intake before model or tool admission.
begin;

create table private.objective_intakes (
  id uuid primary key,
  workspace_id uuid not null references public.workspaces(id) on delete cascade,
  actor_id uuid not null references auth.users(id) on delete cascade,
  intake jsonb,
  clarification_ids text[] not null,
  answers jsonb not null default '{}'::jsonb,
  revisions jsonb not null default '[]'::jsonb,
  version integer not null default 1 check(version between 1 and 16),
  created_at timestamptz not null,
  expires_at timestamptz not null,
  cancelled_at timestamptz,
  erased_at timestamptz,
  check ((intake is null) = (erased_at is not null)),
  check (intake is null or (jsonb_typeof(intake)='object' and octet_length(intake::text)<=24576)),
  check (cardinality(clarification_ids)<=8 and jsonb_typeof(answers)='object'
    and octet_length(answers::text)<=12900 and jsonb_typeof(revisions)='array'
    and jsonb_array_length(revisions)<=8)
);
create index objective_intakes_expiry on private.objective_intakes(expires_at,id) where erased_at is null;
create index objective_intakes_owner on private.objective_intakes(workspace_id,actor_id,expires_at) where erased_at is null;
alter table private.objective_intakes enable row level security;
alter table private.objective_intakes force row level security;
revoke all on private.objective_intakes from public,anon,authenticated,service_role;

create function public.objective_intake(p_workspace uuid,p_id uuid,p_operation text,
  p_data jsonb,p_request uuid,p_version integer) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare
  actor uuid:=auth.uid();
  current_time_value timestamptz;
  deadline_value timestamptz;
  row_value private.objective_intakes%rowtype;
  requested_ids text[];
  receipt jsonb;
  visible boolean;
  intake_state text;
begin
  if actor is null or p_id is null or private.job_actor_allowed(p_workspace,actor) is not true then
    raise exception 'Objective scope unavailable' using errcode='42501';
  end if;
  if p_operation is null or p_operation not in ('submit','read','clarify','cancel','resume')
    or (p_operation in ('read','cancel','resume') and (p_data is not null or p_request is not null or p_version is not null))
    or (p_operation='submit' and (p_request is not null or p_version is not null)) then
    raise exception 'Invalid objective command' using errcode='22023';
  end if;

  if p_operation='submit' then
    -- Serialize concurrent submissions under the objective and the caller's scope.
    perform pg_advisory_xact_lock(hashtextextended(p_workspace::text||':'||actor::text,55120));
    perform pg_advisory_xact_lock(hashtextextended(p_id::text,0));
  end if;
  select * into row_value from private.objective_intakes where id=p_id and workspace_id=p_workspace
    and actor_id=actor for update;
  current_time_value:=clock_timestamp();
  if row_value.id is null then
    if p_operation<>'submit' then
      raise exception 'Objective scope unavailable' using errcode='42501';
    end if;
    if exists(select 1 from private.durable_jobs where id=p_id)
      or (select count(*) from private.objective_intakes where workspace_id=p_workspace and actor_id=actor
          and expires_at>current_time_value and erased_at is null)>=32 then
      raise exception 'Objective identity or capacity unavailable' using errcode='23505';
    end if;
    if jsonb_typeof(p_data) is distinct from 'object' or octet_length(p_data::text)>24576
      or jsonb_typeof(p_data->'instructions') is distinct from 'string'
      or nullif(btrim(p_data->>'instructions'),'') is null or octet_length(p_data->>'instructions')>2400
      or coalesce(p_data->>'surface','') not in ('chat','agent_studio','workflow','productivity','knowledge','media')
      or coalesce(p_data->>'privacy','') not in ('local_only','review_hosted')
      or jsonb_typeof(p_data->'missing_inputs') is distinct from 'array' then
      raise exception 'Invalid objective intake' using errcode='22023';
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
    deadline_value:=(p_data->>'deadline')::timestamptz;
    if deadline_value is not null and (not isfinite(deadline_value) or deadline_value<=current_time_value) then
      raise exception 'Objective deadline elapsed' using errcode='22023';
    end if;
    insert into private.objective_intakes(id,workspace_id,actor_id,intake,clarification_ids,created_at,expires_at)
      values(p_id,p_workspace,actor,p_data,requested_ids,current_time_value,
        least(deadline_value,current_time_value+interval '24 hours')) returning * into row_value;
  elsif p_operation='submit' then
    if row_value.intake is distinct from p_data then
      raise exception 'Objective identity already bound' using errcode='23505';
    end if;
  elsif p_operation='cancel' then
    if row_value.cancelled_at is null and current_time_value<row_value.expires_at then
      update private.objective_intakes set cancelled_at=current_time_value,version=version+1
        where id=p_id returning * into row_value;
    end if;
  elsif p_operation='clarify' then
    if p_request is null or p_version is null or jsonb_typeof(p_data) is distinct from 'object'
      or p_data='{}'::jsonb or octet_length(p_data::text)>12900 then
      raise exception 'Invalid clarification' using errcode='22023';
    end if;
    select item into receipt from jsonb_array_elements(row_value.revisions) item
      where item->>'request_id'=p_request::text;
    if receipt is not null then
      if receipt->'answers' is distinct from p_data or receipt->>'previous_version' is distinct from p_version::text then
        raise exception 'Clarification identity already bound' using errcode='23505';
      end if;
    else
      if row_value.version<>p_version or row_value.cancelled_at is not null
        or current_time_value>=row_value.expires_at or exists (
          select 1 from jsonb_each(p_data) item
          where not (item.key=any(row_value.clarification_ids)) or row_value.answers ? item.key
            or jsonb_typeof(item.value)<>'string' or nullif(btrim(item.value#>>'{}'),'') is null
            or char_length(item.value#>>'{}')>400
        ) then
        raise exception 'Clarification is stale or outside the request' using errcode='23505';
      end if;
      update private.objective_intakes set answers=answers||p_data,version=version+1,
        revisions=revisions||jsonb_build_array(jsonb_build_object('request_id',p_request,
          'previous_version',p_version,'answers',p_data,'received_at',current_time_value))
        where id=p_id returning * into row_value;
    end if;
  end if;

  visible:=current_time_value<row_value.expires_at and row_value.erased_at is null;
  intake_state:=case when row_value.cancelled_at is not null then 'cancelled'
    when not visible then 'expired'
    when row_value.answers ?& row_value.clarification_ids then 'ready_for_planning'
    else 'clarification_required' end;
  if p_operation='resume' and intake_state<>'ready_for_planning' then
    raise exception 'Objective is not ready to resume' using errcode='23505';
  end if;
  return jsonb_build_object('id',row_value.id,'workspace_id',row_value.workspace_id,'actor_id',row_value.actor_id,
    'state',intake_state,'version',row_value.version,'created_at',row_value.created_at,
    'expires_at',row_value.expires_at,'cancelled_at',row_value.cancelled_at,
    'intake',case when visible then row_value.intake end,
    'answers',case when visible then row_value.answers end,
    'clarifications',case when visible then row_value.revisions end,'execution_authorized',false);
end
$body$;
revoke all on function public.objective_intake(uuid,uuid,text,jsonb,uuid,integer)
  from public,anon,authenticated,service_role;
grant execute on function public.objective_intake(uuid,uuid,text,jsonb,uuid,integer) to authenticated;

-- Keep the scoped identity and elapsed/cancelled history without retaining text.
alter function public.purge_expired_local_ai_runs(integer) rename to purge_local_runs_before_objective_intake;
alter function public.purge_local_runs_before_objective_intake(integer) set schema private;
revoke all on function private.purge_local_runs_before_objective_intake(integer) from public,anon,authenticated,service_role;
create function public.purge_expired_local_ai_runs(p_limit integer) returns integer
language plpgsql security definer set search_path='' as $body$
begin
  if p_limit between 1 and 500 then
    with expired as (
      select id from private.objective_intakes where expires_at<=clock_timestamp() and erased_at is null
      order by expires_at,id limit p_limit for update skip locked
    )
    update private.objective_intakes intake set intake=null,clarification_ids='{}',answers='{}',
      revisions='[]',erased_at=clock_timestamp()
    from expired where intake.id=expired.id;
  end if;
  return private.purge_local_runs_before_objective_intake(p_limit);
end
$body$;
revoke all on function public.purge_expired_local_ai_runs(integer) from public,anon,authenticated,service_role;
grant execute on function public.purge_expired_local_ai_runs(integer) to service_role;

commit;
