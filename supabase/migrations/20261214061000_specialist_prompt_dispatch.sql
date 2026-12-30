-- Exact local prompt reservation lifecycle, including distributed specialist dispatch and fenced recovery.
begin;

alter table private.local_specialist_tasks
  add column prompt_measurement jsonb
    check(prompt_measurement is null or
      (jsonb_typeof(prompt_measurement)='object' and octet_length(prompt_measurement::text)<=4096));

alter table private.local_prompt_reservations
  add column dispatch_state text not null default 'reserved'
    check(dispatch_state in ('reserved','published','preflight','dispatched','settled','uncertain')),
  add column specialist_worker uuid,
  add column specialist_claim uuid,
  add column specialist_fence bigint check(specialist_fence is null or specialist_fence>0),
  add column dispatch_started_at timestamptz,
  add column settled_at timestamptz,
  add column actual_output_tokens integer
    check(actual_output_tokens is null or actual_output_tokens between 1 and 512),
  add column attempt_history jsonb not null default '[]'::jsonb
    check(jsonb_typeof(attempt_history)='array' and octet_length(attempt_history::text)<=8192),
  add constraint local_prompt_specialist_owner_complete check (
    (specialist_worker is null and specialist_claim is null and specialist_fence is null)
    or (specialist_worker is not null and specialist_claim is not null and specialist_fence is not null)
  ),
  add constraint local_prompt_specialist_dispatch_complete check (
    (dispatch_state in ('dispatched','settled','uncertain'))=(dispatch_started_at is not null)
    and (dispatch_state='settled')=(settled_at is not null)
    and (dispatch_state='settled')=(actual_output_tokens is not null)
  );

-- A replacement coordinator can adopt a reservation only while dispatch has
-- not begun. The existing root lease and route checks remain authoritative.
alter function public.reserve_local_prompt_tokens(uuid,uuid,bigint,text,text,integer,integer,jsonb,jsonb)
  rename to reserve_local_prompt_tokens_before_specialist;
alter function public.reserve_local_prompt_tokens_before_specialist(uuid,uuid,bigint,text,text,integer,integer,jsonb,jsonb)
  set schema private;
revoke all on function private.reserve_local_prompt_tokens_before_specialist(uuid,uuid,bigint,text,text,integer,integer,jsonb,jsonb)
  from public,anon,authenticated,service_role;

create function public.reserve_local_prompt_tokens(
  p_id uuid,p_worker uuid,p_fence bigint,p_node text,p_prompt_digest text,
  p_input_tokens integer,p_output_tokens integer,p_route jsonb,p_profile jsonb
) returns jsonb language plpgsql security definer set search_path='' as $$
declare result jsonb;
begin
  result:=private.reserve_local_prompt_tokens_before_specialist(
    p_id,p_worker,p_fence,p_node,p_prompt_digest,p_input_tokens,p_output_tokens,p_route,p_profile);
  update private.local_prompt_reservations pr set worker_id=p_worker,fence=p_fence
    where pr.run_id=p_id and pr.node=p_node and pr.prompt_digest=p_prompt_digest
      and pr.route=p_route and pr.profile=p_profile
      and pr.dispatch_state='reserved' and pr.dispatch_started_at is null
      and exists(select from private.durable_jobs j where j.id=p_id and j.worker_id=p_worker
        and j.fence=p_fence and j.state='running' and j.lease_until>clock_timestamp()
        and j.deadline>clock_timestamp() and j.cancel_requested_at is null);
  return result;
end
$$;
revoke all on function public.reserve_local_prompt_tokens(uuid,uuid,bigint,text,text,integer,integer,jsonb,jsonb)
  from public,anon,authenticated,service_role;
grant execute on function public.reserve_local_prompt_tokens(uuid,uuid,bigint,text,text,integer,integer,jsonb,jsonb)
  to service_role;

create function public.dispatch_local_prompt_tokens(
  p_id uuid,p_worker uuid,p_fence bigint,p_node text,p_prompt_digest text,p_route jsonb,p_profile jsonb
) returns jsonb language plpgsql security definer set search_path='' as $$
declare r private.local_ai_runs%rowtype; pr private.local_prompt_reservations%rowtype;
begin
  perform private.read_local_ai_context_impl(p_id,p_worker,p_fence);
  select * into strict r from private.local_ai_runs where id=p_id for update;
  if r.model_route is distinct from p_route or r.context_binding is null
    or r.context_binding->'profile' is distinct from p_profile
    or private.local_context_current(p_id,p_worker,p_fence) is not true then
    raise exception 'Local model route or context changed' using errcode='42501';
  end if;
  select * into strict pr from private.local_prompt_reservations
    where run_id=p_id and node=p_node for update;
  if (pr.worker_id,pr.fence,pr.prompt_digest,pr.route,pr.profile)
    is distinct from (p_worker,p_fence,p_prompt_digest,p_route,p_profile) then
    raise exception 'Local prompt reservation changed' using errcode='23505';
  end if;
  if pr.dispatch_state='dispatched' then
    raise exception 'Local prompt dispatch was already consumed' using errcode='23505';
  end if;
  if pr.dispatch_state is distinct from 'reserved' or pr.dispatch_started_at is not null then
    raise exception 'Local prompt cannot be dispatched again' using errcode='23505';
  end if;
  update private.local_prompt_reservations set dispatch_state='dispatched',
    dispatch_started_at=clock_timestamp(),
    attempt_history=case when jsonb_array_length(attempt_history)<32 then
      attempt_history||jsonb_build_array(jsonb_build_object('event','dispatched','at',clock_timestamp()))
      else attempt_history end
    where run_id=p_id and node=p_node and worker_id=p_worker and fence=p_fence
      and dispatch_state='reserved' and dispatch_started_at is null;
  if not found then raise exception 'Local prompt dispatch fence changed' using errcode='40001'; end if;
  return jsonb_build_object('authorized',true,'prompt_digest',p_prompt_digest);
end
$$;
revoke all on function public.dispatch_local_prompt_tokens(uuid,uuid,bigint,text,text,jsonb,jsonb)
  from public,anon,authenticated,service_role;
grant execute on function public.dispatch_local_prompt_tokens(uuid,uuid,bigint,text,text,jsonb,jsonb)
  to service_role;

create function public.settle_local_prompt_tokens(
  p_id uuid,p_worker uuid,p_fence bigint,p_node text,p_prompt_digest text,
  p_input_tokens integer,p_actual_output_tokens integer,p_route jsonb,p_profile jsonb
) returns jsonb language plpgsql security definer set search_path='' as $$
declare r private.local_ai_runs%rowtype; pr private.local_prompt_reservations%rowtype;
begin
  perform private.read_local_ai_context_impl(p_id,p_worker,p_fence);
  select * into strict r from private.local_ai_runs where id=p_id for update;
  if r.model_route is distinct from p_route or r.context_binding is null
    or r.context_binding->'profile' is distinct from p_profile
    or private.local_context_current(p_id,p_worker,p_fence) is not true then
    raise exception 'Local model route or context changed' using errcode='42501';
  end if;
  select * into strict pr from private.local_prompt_reservations
    where run_id=p_id and node=p_node for update;
  if (pr.worker_id,pr.fence,pr.prompt_digest,pr.route,pr.profile,pr.input_tokens)
    is distinct from (p_worker,p_fence,p_prompt_digest,p_route,p_profile,p_input_tokens)
    or p_actual_output_tokens is null or p_actual_output_tokens not between 1 and pr.output_tokens then
    raise exception 'Local prompt usage does not match its reservation' using errcode='22023';
  end if;
  if pr.dispatch_state='settled' then
    if pr.actual_output_tokens is distinct from p_actual_output_tokens then
      raise exception 'Local prompt settlement replay changed' using errcode='23505';
    end if;
    return jsonb_build_object('state','settled','prompt_digest',p_prompt_digest,
      'actual_output_tokens',pr.actual_output_tokens);
  end if;
  if pr.dispatch_state is distinct from 'dispatched' or pr.dispatch_started_at is null then
    raise exception 'Local prompt was not dispatched' using errcode='42501';
  end if;
  update private.local_prompt_reservations set dispatch_state='settled',
    actual_output_tokens=p_actual_output_tokens,settled_at=clock_timestamp(),
    attempt_history=case when jsonb_array_length(attempt_history)<32 then
      attempt_history||jsonb_build_array(jsonb_build_object('event','settled',
        'at',clock_timestamp(),'output_tokens',p_actual_output_tokens))
      else attempt_history end
    where run_id=p_id and node=p_node and worker_id=p_worker and fence=p_fence
      and prompt_digest=p_prompt_digest and dispatch_state='dispatched';
  if not found then raise exception 'Local prompt settlement fence changed' using errcode='40001'; end if;
  return jsonb_build_object('state','settled','prompt_digest',p_prompt_digest,
    'actual_output_tokens',p_actual_output_tokens);
end
$$;
revoke all on function public.settle_local_prompt_tokens(uuid,uuid,bigint,text,text,integer,integer,jsonb,jsonb)
  from public,anon,authenticated,service_role;
grant execute on function public.settle_local_prompt_tokens(uuid,uuid,bigint,text,text,integer,integer,jsonb,jsonb)
  to service_role;

create function public.mark_local_prompt_uncertain(
  p_id uuid,p_worker uuid,p_fence bigint,p_node text,p_prompt_digest text
) returns jsonb language plpgsql security definer set search_path='' as $$
declare pr private.local_prompt_reservations%rowtype;
begin
  perform private.read_local_ai_context_impl(p_id,p_worker,p_fence);
  select * into strict pr from private.local_prompt_reservations
    where run_id=p_id and node=p_node for update;
  if (pr.worker_id,pr.fence,pr.prompt_digest) is distinct from (p_worker,p_fence,p_prompt_digest) then
    raise exception 'Local prompt uncertainty scope changed' using errcode='23505';
  end if;
  if pr.dispatch_state='uncertain' then
    return jsonb_build_object('state','uncertain','prompt_digest',p_prompt_digest);
  end if;
  if pr.dispatch_state is distinct from 'dispatched' then
    raise exception 'Local prompt was not dispatched' using errcode='42501';
  end if;
  update private.local_prompt_reservations set dispatch_state='uncertain',
    attempt_history=case when jsonb_array_length(attempt_history)<32 then
      attempt_history||jsonb_build_array(jsonb_build_object('event','uncertain','at',clock_timestamp()))
      else attempt_history end
    where run_id=p_id and node=p_node and worker_id=p_worker and fence=p_fence
      and dispatch_state='dispatched';
  if not found then raise exception 'Local prompt uncertainty fence changed' using errcode='40001'; end if;
  return jsonb_build_object('state','uncertain','prompt_digest',p_prompt_digest);
end
$$;
revoke all on function public.mark_local_prompt_uncertain(uuid,uuid,bigint,text,text)
  from public,anon,authenticated,service_role;
grant execute on function public.mark_local_prompt_uncertain(uuid,uuid,bigint,text,text)
  to service_role;

alter function private.local_specialist_impl(text,uuid,uuid,bigint,text,uuid,jsonb)
  rename to local_specialist_before_prompt_reservation;
revoke all on function private.local_specialist_before_prompt_reservation(text,uuid,uuid,bigint,text,uuid,jsonb)
  from public,anon,authenticated,service_role;

create function private.local_specialist_impl(
  p_op text,p_worker uuid,p_id uuid,p_fence bigint,p_node text,p_claim uuid,p_data jsonb
) returns jsonb language plpgsql security definer set search_path='' as $$
declare
  result jsonb;
  task private.local_specialist_tasks%rowtype;
  run private.local_ai_runs%rowtype;
  job private.durable_jobs%rowtype;
  reservation private.local_prompt_reservations%rowtype;
  request_payload jsonb;
  measurement jsonb;
  stage text;
  objective_root uuid;
  safe_recovery boolean:=false;
begin
  if p_worker is null then
    raise exception 'No worker' using errcode='42501';
  end if;

  if p_op='reserve' then
    if jsonb_typeof(p_data) is distinct from 'object'
      or coalesce(p_data->>'alias','')='' or coalesce(p_data->>'inventory_digest','') !~ '^[a-f0-9]{64}$' then
      raise exception 'Registered specialist identity required' using errcode='22023';
    end if;
    select s.* into task
      from private.local_specialist_tasks s
      join private.durable_jobs j on j.id=s.root
      join private.local_ai_runs a on a.id=s.root
      join private.local_prompt_reservations pr on pr.run_id=s.root and pr.node=s.node
      where s.state='pending' and s.expires_at>clock_timestamp()
        and s.prompt_measurement is not null and pr.dispatch_state='published'
        and pr.worker_id=s.coordinator and pr.fence=s.fence
        and s.reservations<2 and (s.reserved_until is null or s.reserved_until<=clock_timestamp())
        and j.worker_id=s.coordinator and j.fence=s.fence and j.state='running'
        and j.lease_until>clock_timestamp() and j.deadline>clock_timestamp()
        and j.cancel_requested_at is null and a.expires_at>clock_timestamp()
        and a.objective_checkpoint_version=s.revision
        and a.model_route->>'mode'='registered'
        and p_data->>'alias'=a.model_route->>'alias'
        and p_data->>'inventory_digest'=a.model_route->>'inventory_digest'
        and private.job_actor_allowed(j.workspace_id,j.actor_id)
      order by s.submitted_at,s.node limit 1 for update of j,s skip locked;
    if not found then return '{}'::jsonb; end if;
    perform private.read_local_ai_context_impl(task.root,task.coordinator,task.fence);
    if not private.local_context_current(task.root,task.coordinator,task.fence) then
      raise exception 'Specialist route changed' using errcode='42501';
    end if;
    update private.local_specialist_tasks set worker=p_worker,claim=gen_random_uuid(),
      reserved_until=least(expires_at,clock_timestamp()+interval '8 seconds'),
      reservations=reservations+1
      where root=task.root and node=task.node returning * into task;
    return jsonb_build_object('id',task.root,'node',task.node,'claim',task.claim,'fence',task.fence);
  end if;

  if p_op='claim' then
    raise exception 'Exact specialist prompt reservation required' using errcode='42501';
  end if;

  if p_op='publish' then
    if jsonb_typeof(p_data) is distinct from 'object'
      or not (p_data ?& array['request','prompt_measurement'])
      or p_data-array['request','prompt_measurement']<>'{}'::jsonb
      or jsonb_typeof(p_data->'request') is distinct from 'object'
      or jsonb_typeof(p_data->'prompt_measurement') is distinct from 'object' then
      raise exception 'Invalid measured specialist assignment' using errcode='22023';
    end if;
    request_payload:=p_data->'request';
    measurement:=p_data->'prompt_measurement';
    if not (measurement ?& array['route','profile','prompt_digest','route_digest','profile_digest',
        'input_tokens','output_reserved','context_limit','remaining_tokens'])
      or measurement-array['route','profile','prompt_digest','route_digest','profile_digest',
        'input_tokens','output_reserved','context_limit','remaining_tokens']<>'{}'::jsonb
      or coalesce(measurement->>'prompt_digest','') !~ '^[a-f0-9]{64}$'
      or coalesce(measurement->>'route_digest','') !~ '^[a-f0-9]{64}$'
      or coalesce(measurement->>'profile_digest','') !~ '^[a-f0-9]{64}$'
      or jsonb_typeof(measurement->'input_tokens') is distinct from 'number'
      or coalesce(measurement->>'input_tokens','') !~ '^[0-9]{1,4}$'
      or jsonb_typeof(measurement->'output_reserved') is distinct from 'number'
      or coalesce(measurement->>'output_reserved','') !~ '^[0-9]{1,3}$'
      or jsonb_typeof(measurement->'context_limit') is distinct from 'number'
      or coalesce(measurement->>'context_limit','') !~ '^[0-9]{1,4}$'
      or jsonb_typeof(measurement->'remaining_tokens') is distinct from 'number'
      or coalesce(measurement->>'remaining_tokens','') !~ '^[0-9]{1,4}$'
      or jsonb_typeof(request_payload->'messages') is distinct from 'array'
      or jsonb_array_length(request_payload->'messages')<>2
      or jsonb_typeof(request_payload->'max_output_tokens') is distinct from 'number'
      or coalesce(request_payload->>'max_output_tokens','') !~ '^[0-9]{1,3}$' then
      raise exception 'Invalid exact specialist token evidence' using errcode='22023';
    end if;
    perform private.read_local_ai_context_impl(p_id,p_worker,p_fence);
    select * into strict job from private.durable_jobs where id=p_id;
    select * into strict run from private.local_ai_runs where id=p_id for update;
    objective_root:=coalesce((run.context_binding->>'root')::uuid,
      (select l.root_id from private.route_legs l where l.id=p_id),p_id);
    select * into strict reservation from private.local_prompt_reservations
      where run_id=p_id and node=p_node for update;
    if run.model_route->>'mode' is distinct from 'registered'
      or run.context_binding is null
      or measurement->'route' is distinct from run.model_route
      or measurement->'profile' is distinct from run.context_binding->'profile'
      or reservation.root_id is distinct from objective_root
      or reservation.worker_id is distinct from p_worker
      or reservation.fence is distinct from p_fence
      or reservation.prompt_digest is distinct from measurement->>'prompt_digest'
      or reservation.route is distinct from measurement->'route'
      or reservation.profile is distinct from measurement->'profile'
      or reservation.input_tokens is distinct from (measurement->>'input_tokens')::integer
      or reservation.output_tokens is distinct from (measurement->>'output_reserved')::integer
      or (request_payload->>'workspace_id') is distinct from job.workspace_id::text
      or (request_payload->>'max_output_tokens')::integer is distinct from reservation.output_tokens
      or (measurement->>'context_limit')::integer is distinct from (measurement->'profile'->>'effective')::integer
      or (measurement->>'input_tokens')::integer+(measurement->>'output_reserved')::integer
           >(measurement->>'context_limit')::integer
      or (measurement->>'remaining_tokens')::integer is distinct from
           ((measurement->>'context_limit')::integer-(measurement->>'input_tokens')::integer
            -(measurement->>'output_reserved')::integer) then
      raise exception 'Specialist reservation binding changed' using errcode='23505';
    end if;
    select * into task from private.local_specialist_tasks where root=p_id and node=p_node for update;
    if found then
      if task.prompt_measurement is distinct from measurement
        or task.coordinator is distinct from p_worker or task.fence is distinct from p_fence
        or task.revision is distinct from run.objective_checkpoint_version
        or (task.state not in ('completed','failed') and task.request is distinct from request_payload)
        or (task.state in ('completed','failed') and reservation.dispatch_state not in ('settled','uncertain')) then
        raise exception 'Specialist publication replay changed' using errcode='23505';
      end if;
      return jsonb_build_object('state',task.state,'node',task.node);
    end if;
    if reservation.dispatch_state is distinct from 'reserved' then
      raise exception 'Specialist reservation already published or dispatched' using errcode='23505';
    end if;
    result:=private.local_specialist_before_prompt_reservation(
      p_op,p_worker,p_id,p_fence,p_node,p_claim,request_payload);
    update private.local_specialist_tasks set prompt_measurement=measurement
      where root=p_id and node=p_node and state='pending' and request=request_payload;
    if not found then
      raise exception 'Specialist publication was not retained' using errcode='40001';
    end if;
    update private.local_prompt_reservations set dispatch_state='published',
      attempt_history=case when jsonb_array_length(attempt_history)<32 then
        attempt_history||jsonb_build_array(jsonb_build_object('event','published','at',clock_timestamp()))
        else attempt_history end
      where run_id=p_id and node=p_node and dispatch_state='reserved'
        and worker_id=p_worker and fence=p_fence;
    if not found then
      raise exception 'Specialist reservation publication changed' using errcode='40001';
    end if;
    return result;
  end if;

  if p_op='start' then
    result:=private.local_specialist_before_prompt_reservation(
      p_op,p_worker,p_id,p_fence,p_node,p_claim,p_data);
    select * into strict task from private.local_specialist_tasks where root=p_id and node=p_node;
    select * into strict reservation from private.local_prompt_reservations
      where run_id=p_id and node=p_node;
    if task.prompt_measurement is null or reservation.dispatch_state is distinct from 'published'
      or reservation.prompt_digest is distinct from task.prompt_measurement->>'prompt_digest' then
      raise exception 'Specialist prompt reservation unavailable' using errcode='42501';
    end if;
    return result||jsonb_build_object('prompt_measurement',task.prompt_measurement);
  end if;

  if p_op='authorize' then
    if jsonb_typeof(p_data) is distinct from 'object'
      or not (p_data ?& array['stage','prompt_measurement'])
      or p_data-array['stage','prompt_measurement']<>'{}'::jsonb
      or p_data->>'stage' not in ('preflight','dispatch')
      or jsonb_typeof(p_data->'prompt_measurement') is distinct from 'object' then
      raise exception 'Measured specialist authorization required' using errcode='22023';
    end if;
    result:=private.local_specialist_before_prompt_reservation(
      p_op,p_worker,p_id,p_fence,p_node,p_claim,p_data);
    stage:=p_data->>'stage';
    measurement:=p_data->'prompt_measurement';
    select * into strict task from private.local_specialist_tasks where root=p_id and node=p_node for update;
    select * into strict reservation from private.local_prompt_reservations
      where run_id=p_id and node=p_node for update;
    if task.state is distinct from 'running' or task.worker is distinct from p_worker
      or task.claim is distinct from p_claim or task.fence is distinct from p_fence
      or task.prompt_measurement is distinct from measurement
      or reservation.prompt_digest is distinct from measurement->>'prompt_digest'
      or reservation.route is distinct from measurement->'route'
      or reservation.profile is distinct from measurement->'profile'
      or reservation.input_tokens is distinct from (measurement->>'input_tokens')::integer
      or reservation.output_tokens is distinct from (measurement->>'output_reserved')::integer
      or reservation.worker_id is distinct from task.coordinator
      or reservation.fence is distinct from task.fence then
      raise exception 'Specialist measurement or claim changed' using errcode='23505';
    end if;
    if stage='preflight' then
      if reservation.dispatch_state not in ('published','preflight')
        or reservation.dispatch_started_at is not null
        or reservation.specialist_worker is not null and reservation.specialist_worker is distinct from p_worker
        or reservation.specialist_claim is not null and reservation.specialist_claim is distinct from p_claim
        or reservation.specialist_fence is not null and reservation.specialist_fence is distinct from p_fence then
        raise exception 'Specialist preflight already consumed' using errcode='23505';
      end if;
      update private.local_prompt_reservations set specialist_worker=p_worker,specialist_claim=p_claim,
        specialist_fence=p_fence,dispatch_state='preflight',
        attempt_history=case when jsonb_array_length(attempt_history)<32 then
          attempt_history||jsonb_build_array(jsonb_build_object('event','preflight','at',clock_timestamp()))
          else attempt_history end
        where run_id=p_id and node=p_node;
    else
      if reservation.dispatch_state is distinct from 'preflight'
        or reservation.dispatch_started_at is not null
        or reservation.specialist_worker is distinct from p_worker
        or reservation.specialist_claim is distinct from p_claim
        or reservation.specialist_fence is distinct from p_fence then
        raise exception 'Specialist dispatch authorization changed' using errcode='23505';
      end if;
      update private.local_prompt_reservations set dispatch_state='dispatched',
        dispatch_started_at=clock_timestamp(),
        attempt_history=case when jsonb_array_length(attempt_history)<32 then
          attempt_history||jsonb_build_array(jsonb_build_object('event','dispatched','at',clock_timestamp()))
          else attempt_history end
        where run_id=p_id and node=p_node;
    end if;
    return jsonb_build_object('authorized',true,'stage',stage,'prompt_digest',reservation.prompt_digest);
  end if;

  if p_op='complete' then
    select * into strict task from private.local_specialist_tasks where root=p_id and node=p_node for update;
    select * into strict reservation from private.local_prompt_reservations
      where run_id=p_id and node=p_node for update;
    if reservation.dispatch_state is distinct from 'dispatched'
      or reservation.specialist_worker is distinct from p_worker
      or reservation.specialist_claim is distinct from p_claim
      or reservation.specialist_fence is distinct from p_fence
      or coalesce(p_data->>'model','') is distinct from 'thinkframe-local'
      or coalesce(p_data->>'cost_status','') is distinct from 'local_no_provider_charge'
      or coalesce(p_data->>'prompt_tokens','') !~ '^[0-9]{1,4}$'
      or (p_data->>'prompt_tokens')::integer is distinct from reservation.input_tokens
      or coalesce(p_data->>'completion_tokens','') !~ '^[0-9]{1,3}$'
      or (p_data->>'completion_tokens')::integer not between 1 and reservation.output_tokens then
      raise exception 'Specialist usage does not match its reservation' using errcode='22023';
    end if;
    result:=private.local_specialist_before_prompt_reservation(
      p_op,p_worker,p_id,p_fence,p_node,p_claim,p_data);
    update private.local_prompt_reservations set dispatch_state='settled',
      actual_output_tokens=(p_data->>'completion_tokens')::integer,settled_at=clock_timestamp(),
      attempt_history=case when jsonb_array_length(attempt_history)<32 then
        attempt_history||jsonb_build_array(jsonb_build_object('event','settled',
          'at',clock_timestamp(),'output_tokens',(p_data->>'completion_tokens')::integer))
        else attempt_history end
      where run_id=p_id and node=p_node and dispatch_state='dispatched'
        and specialist_worker=p_worker and specialist_claim=p_claim and specialist_fence=p_fence;
    if not found then
      raise exception 'Specialist settlement fence changed' using errcode='40001';
    end if;
    return result;
  end if;

  if p_op='fail' then
    select * into task from private.local_specialist_tasks where root=p_id and node=p_node for update;
    select * into reservation from private.local_prompt_reservations where run_id=p_id and node=p_node for update;
    if reservation.run_id is not null and task.state='running' and task.worker=p_worker and task.claim=p_claim and task.fence=p_fence
      and reservation.dispatch_state in ('published','preflight') and reservation.dispatch_started_at is null then
      perform private.read_local_ai_context_impl(p_id,task.coordinator,task.fence);
      update private.local_specialist_tasks set state='pending',worker=null,claim=null,reserved_until=null
        where root=p_id and node=p_node and state='running' and worker=p_worker and claim=p_claim and fence=p_fence;
      if not found then raise exception 'Pre-dispatch specialist recovery changed' using errcode='40001'; end if;
      update private.local_prompt_reservations set specialist_worker=null,specialist_claim=null,
        specialist_fence=null,dispatch_state='published',
        attempt_history=case when jsonb_array_length(attempt_history)<32 then
          attempt_history||jsonb_build_array(jsonb_build_object('event','failed_pre_dispatch','at',clock_timestamp()))
          else attempt_history end
        where run_id=p_id and node=p_node and dispatch_started_at is null;
      return jsonb_build_object('recorded',true,'state','pending');
    end if;
    result:=private.local_specialist_before_prompt_reservation(
      p_op,p_worker,p_id,p_fence,p_node,p_claim,p_data);
    if reservation.run_id is not null and reservation.dispatch_state='dispatched' then
      update private.local_prompt_reservations set dispatch_state='uncertain',
        attempt_history=case when jsonb_array_length(attempt_history)<32 then
          attempt_history||jsonb_build_array(jsonb_build_object('event','uncertain','at',clock_timestamp()))
          else attempt_history end
        where run_id=p_id and node=p_node and specialist_worker=p_worker
          and specialist_claim=p_claim and specialist_fence=p_fence;
    end if;
    return result;
  end if;

  if p_op='adopt' then
    select * into task from private.local_specialist_tasks where root=p_id and node=p_node for update;
    select * into reservation from private.local_prompt_reservations where run_id=p_id and node=p_node for update;
    if reservation.run_id is not null and task.state='running' and task.reservations<2
      and reservation.dispatch_state in ('published','preflight')
      and reservation.dispatch_started_at is null then
      perform private.read_local_ai_context_impl(p_id,p_worker,p_fence);
      update private.local_specialist_tasks set state='pending',worker=null,claim=null,reserved_until=null
        where root=p_id and node=p_node and state='running' and fence<p_fence;
      safe_recovery:=found;
    end if;
    result:=private.local_specialist_before_prompt_reservation(
      p_op,p_worker,p_id,p_fence,p_node,p_claim,p_data);
    select * into task from private.local_specialist_tasks where root=p_id and node=p_node;
    if task.root is not null and task.coordinator=p_worker and task.fence=p_fence
      and reservation.dispatch_state in ('published','preflight') and reservation.dispatch_started_at is null then
      update private.local_prompt_reservations set worker_id=p_worker,fence=p_fence,
        specialist_worker=null,specialist_claim=null,specialist_fence=null,dispatch_state='published',
        attempt_history=case when safe_recovery and jsonb_array_length(attempt_history)<32 then
          attempt_history||jsonb_build_array(jsonb_build_object('event','adopted_pre_dispatch','at',clock_timestamp()))
          else attempt_history end
        where run_id=p_id and node=p_node;
    end if;
    return result;
  end if;

  return private.local_specialist_before_prompt_reservation(
    p_op,p_worker,p_id,p_fence,p_node,p_claim,p_data);
end
$$;

revoke all on function private.local_specialist_impl(text,uuid,uuid,bigint,text,uuid,jsonb)
  from public,anon,authenticated,service_role;
grant execute on function private.local_specialist_impl(text,uuid,uuid,bigint,text,uuid,jsonb)
  to service_role;

create function public.read_local_prompt_budget(
  p_id uuid,p_worker uuid,p_fence bigint
) returns jsonb language plpgsql security definer set search_path='' as $$
declare r private.local_ai_runs%rowtype; root uuid; b private.local_prompt_budgets%rowtype;
  run_input bigint:=0; run_output bigint:=0;
begin
  perform private.read_local_ai_context_impl(p_id,p_worker,p_fence);
  select * into strict r from private.local_ai_runs where id=p_id;
  root:=coalesce(nullif(r.context_binding->>'root','')::uuid,
    (select l.root_id from private.route_legs l where l.id=p_id),p_id);
  select * into b from private.local_prompt_budgets where root_id=root;
  if not found then
    return jsonb_build_object('available',false,'root_id',root,
      'run_input_reserved',0,'run_output_reserved',0);
  end if;
  select coalesce(sum(input_tokens),0),coalesce(sum(output_tokens),0)
    into run_input,run_output from private.local_prompt_reservations where run_id=p_id;
  return jsonb_build_object('available',true,'root_id',root,
    'run_input_reserved',run_input,'run_output_reserved',run_output,
    'node_reservations',coalesce((
      select jsonb_agg(jsonb_build_object('node',pr.node,
        'input_tokens',pr.input_tokens,'output_tokens',pr.output_tokens) order by pr.node)
      from private.local_prompt_reservations pr where pr.run_id=p_id
    ),'[]'::jsonb),
    'root_input_reserved',b.input_reserved,'root_input_limit',b.input_limit,
    'root_output_reserved',b.output_reserved,'root_output_limit',b.output_limit,
    'root_input_remaining',b.input_limit-b.input_reserved,
    'root_output_remaining',b.output_limit-b.output_reserved);
end
$$;
revoke all on function public.read_local_prompt_budget(uuid,uuid,bigint)
  from public,anon,authenticated,service_role;
grant execute on function public.read_local_prompt_budget(uuid,uuid,bigint)
  to service_role;

alter function private.local_ai_projection(private.durable_jobs,private.local_ai_runs)
  rename to local_ai_projection_without_prompt_accounting;
revoke all on function private.local_ai_projection_without_prompt_accounting(private.durable_jobs,private.local_ai_runs)
  from public,anon,authenticated,service_role;
create function private.local_ai_projection(j private.durable_jobs,r private.local_ai_runs)
returns jsonb language sql stable security invoker set search_path='' as $$
  select private.local_ai_projection_without_prompt_accounting(j,r) ||
    case when exists(
      select from private.local_prompt_budgets b
        where b.root_id=coalesce(nullif((r).context_binding->>'root','')::uuid,
          (select l.root_id from private.route_legs l where l.id=(r).id),(r).id)
    ) then jsonb_build_object('prompt_accounting',(
      select jsonb_build_object(
        'root_id',b.root_id,
        'input_limit',b.input_limit,'input_reserved',b.input_reserved,
        'input_remaining',b.input_limit-b.input_reserved,
        'output_limit',b.output_limit,'output_reserved',b.output_reserved,
        'output_remaining',b.output_limit-b.output_reserved,
        'nodes',coalesce((
          select jsonb_agg(jsonb_build_object(
            'run_id',pr.run_id,'node',pr.node,'state',pr.dispatch_state,
            'input_tokens',pr.input_tokens,'output_tokens',pr.output_tokens,
            'actual_output_tokens',pr.actual_output_tokens,
            'attempts',jsonb_array_length(pr.attempt_history),
            'blocked_reason',case pr.dispatch_state
              when 'published' then 'Waiting for an eligible specialist worker.'
              when 'preflight' then 'Specialist matched the reserved prompt; dispatch is not yet recorded.'
              when 'dispatched' then 'Inference dispatch started; completion is not yet settled.'
              when 'uncertain' then 'Inference outcome is uncertain; reservation remains charged and cannot be replayed.'
              else null end
          ) order by pr.run_id,pr.node)
          from private.local_prompt_reservations pr where pr.root_id=b.root_id
        ),'[]'::jsonb)
      )
      from private.local_prompt_budgets b
      where b.root_id=coalesce(nullif((r).context_binding->>'root','')::uuid,
        (select l.root_id from private.route_legs l where l.id=(r).id),(r).id)
    )) else '{}'::jsonb end
$$;
revoke all on function private.local_ai_projection(private.durable_jobs,private.local_ai_runs)
  from public,anon,authenticated,service_role;
grant execute on function private.local_ai_projection(private.durable_jobs,private.local_ai_runs)
  to service_role;

commit;
