-- Confirm an exact duration receipt even if a later worker changed the fence.
create function public.reconcile_job_resource_usage(
  p_id uuid,p_worker uuid,p_fence bigint,p_elapsed_ms bigint
) returns jsonb language plpgsql security definer set search_path='' as $body$
declare prior private.durable_attempt_resources%rowtype;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode='42501';
  end if;

  -- Serialize with the existing writer and any lease transition.
  perform 1 from private.durable_jobs where id=p_id for update;
  select * into prior from private.durable_attempt_resources
    where job_id=p_id and fence=p_fence and worker_id=p_worker;
  if not found or prior.receipt_digest is null then
    return public.record_job_resource_usage(p_id,p_worker,p_fence,p_elapsed_ms);
  end if;
  if prior.worker_elapsed_ms is distinct from p_elapsed_ms then
    raise exception 'Worker duration receipt conflict' using errcode='23505';
  end if;
  return jsonb_build_object('state','already_recorded','job_id',p_id,'fence',p_fence,
    'receipt_digest',prior.receipt_digest);
end
$body$;

revoke all on function public.reconcile_job_resource_usage(uuid,uuid,bigint,bigint)
  from public,anon,authenticated,service_role;
grant execute on function public.reconcile_job_resource_usage(uuid,uuid,bigint,bigint)
  to service_role;
