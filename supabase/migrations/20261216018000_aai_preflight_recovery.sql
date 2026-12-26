-- One retry before a socket write, capped across all leases of the same job.
begin;
create function public.reserve_aai_preflight_retry(p_id uuid,p_worker uuid,p_fence bigint,p_plan uuid,p_step text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare claim jsonb; allowed boolean:=false;
begin
  if auth.role() is distinct from 'service_role' then raise exception 'Forbidden' using errcode='42501'; end if;
  perform 1 from private.durable_jobs where id=p_id and deadline>clock_timestamp()+interval '5 seconds' for update;
  if found then
    claim:=public.read_claimed_aai_objective(p_id,p_worker,p_fence);
    if claim is not null and coalesce((claim#>>'{intake,deadline}')::timestamptz,'infinity')>clock_timestamp()+interval '5 seconds'
      and private.entitlement_dispatch_allowed(p_id,p_worker,p_fence) is true
      and (select count(*) from private.aai_bound_attempts a join private.aai_bound_steps s using(plan_id)
        where a.job_id=p_id and s.retry_at is not null)<3
      and not exists(select from private.aai_bound_attempts a join private.aai_bound_steps s using(plan_id)
        where a.job_id=p_id and s.step_id=p_step and s.retry_at is not null)
      and not exists(select from private.aai_sandbox_dispatches d where d.job_id=p_id and d.step_id=p_step) then
      update private.aai_bound_steps s set retry_at=clock_timestamp()
      from private.aai_bound_attempts a join private.aai_execution_fences f on f.execution_id=a.plan_id
        and f.job_id=a.job_id and f.job_fence=a.job_fence and f.worker_id=a.worker_id and f.released_at is null
      where a.job_id=p_id and a.job_fence=p_fence and a.worker_id=p_worker and a.plan_id=p_plan
        and s.plan_id=a.plan_id and s.step_id=p_step and s.receipt is null and s.retry_at is null
        and f.resource_id='capability:'||s.capability
        and private.evaluate_capability_eligibility(p_id,f.workspace_id,f.actor_id,s.capability)->'eligible'='true'::jsonb;
      allowed:=found;
    end if;
  end if;
  return jsonb_build_object('job',p_id,'fence',p_fence,'plan',p_plan,'step',p_step,'allowed',allowed);
end $$;
revoke all on function public.reserve_aai_preflight_retry(uuid,uuid,bigint,uuid,text) from public,anon,authenticated,service_role;
grant execute on function public.reserve_aai_preflight_retry(uuid,uuid,bigint,uuid,text) to service_role;
commit;
