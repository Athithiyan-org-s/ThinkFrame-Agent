-- Keep the admission decision with its marker. No historical concurrency
-- estimates and no new API, grant, claim or source of execution authority.
begin;
alter table private.aai_sandbox_dispatches
  add column occupied_slots smallint,
  add column available_slots smallint,
  add constraint aai_observed_slot_bounds check (
    (occupied_slots is null and available_slots is null) or
    (occupied_slots is not null and available_slots is not null
      and available_slots between 1 and 4 and occupied_slots between 1 and available_slots));

create or replace function private.require_aai_dispatch_capacity() returns trigger
language plpgsql security definer set search_path='' as $$
declare slots integer; occupied integer;
begin
  -- The marker and the outcome both lock the job. Count the new slot and
  -- every earlier reservation that has not yet recorded its outcome.
  select least(a.initial_width,w.cpu_slots,coalesce(w.ram_free_mb,0)/128)::integer into slots
    from private.aai_live_workers w join private.aai_bound_attempts a
      on a.job_id=w.job_id and a.job_fence=w.job_fence and a.worker_id=w.worker_id
    where w.worker_id=new.worker_id and w.job_id=new.job_id and w.job_fence=new.job_fence
      and a.plan_id=new.plan_id and w.sandbox_ready
      and w.observed_at>clock_timestamp()-interval '10 seconds' for share of w;
  select 1+count(*) into occupied from private.aai_sandbox_dispatches d
    where d.job_id=new.job_id and d.outcome_id is null;
  if slots is null or occupied>slots then
    raise exception 'No current dispatch slot' using errcode='23505';
  end if;
  new.occupied_slots:=occupied;
  new.available_slots:=slots;
  return new;
end $$;
revoke all on function private.require_aai_dispatch_capacity() from public,anon,authenticated,service_role;

-- Read occupancy and the dispatch timeline together. Older clients ignore
-- the optional metadata inside the request. Exclude other attempts.
create or replace function private.tool_review_before_recovery(p_workspace uuid,p_id uuid,p_version integer)
returns jsonb language plpgsql security definer set search_path='' as $$
declare info jsonb; timeline jsonb; markers integer; outcomes integer; samples jsonb;
begin
  info:=private.tool_review_without_dispatches(p_workspace,p_id,p_version);
  select count(*),count(e.id),coalesce(jsonb_agg(jsonb_build_object(
      'step',d.step_id,'capability',d.capability,'marked_at',d.recorded_at,
      'outcome',coalesce(e.status,'unconfirmed'),'duration_ms',e.execution_time_ms
    ) order by d.recorded_at,d.step_id),'[]'::jsonb),
    jsonb_object_agg(d.step_id,jsonb_build_object('occupied',d.occupied_slots,'limit',d.available_slots))
      filter(where d.occupied_slots is not null and a.attempt=(info#>>'{request,attempt}')::integer
        and a.objective_version=(info#>>'{request,objective_version}')::integer)
    into markers,outcomes,timeline,samples from private.aai_sandbox_dispatches d
    join private.durable_jobs j on j.id=d.job_id and j.workspace_id=p_workspace
      and j.actor_id=auth.uid() and j.kind='team_run' and j.resource_id=p_id
    left join private.aai_bound_attempts a on a.job_id=d.job_id and a.job_fence=d.job_fence
      and a.worker_id=d.worker_id and a.plan_id=d.plan_id and a.attempt=j.attempt
    left join private.aai_execution_steps e on e.id=d.outcome_id and e.plan_id=d.plan_id
      and e.step_id=d.step_id and e.actor_id=j.actor_id and e.workspace_id=j.workspace_id
      and e.capability=d.capability and e.status in ('completed','failed')
    where d.job_id=(info#>>'{request,job_id}')::uuid;
  if markers>0 and (select count(*) from jsonb_object_keys(samples))=markers then
    info:=jsonb_set(info,'{request,dispatch_slots}',samples);
  end if;
  return info||jsonb_build_object('dispatch_markers',markers,'recorded_steps',outcomes,'timeline',timeline);
end $$;
revoke all on function private.tool_review_before_recovery(uuid,uuid,integer)
  from public,anon,authenticated,service_role;
commit;
