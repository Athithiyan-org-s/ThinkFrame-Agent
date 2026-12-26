-- Unit 096: caller-scoped execution/release facts and identity-free counts.
begin;
create function private.neural_execution_facts(p_job uuid) returns jsonb
language sql security definer set search_path='' as $body$
  with job as (
    select q.*,n.route from private.durable_jobs q join private.neural_media n on n.id=q.id
    where q.id=p_job and q.kind='neural_media'
  ), evidence as (
    select count(*) attempts,
      count(*) filter(where h.released_at is null) primary_holds,
      count(*) filter(where d.invocation_id is not null and d.released_at is null) speech_holds,
      count(*) filter(where r.receipt_id is not null and h.released_at is not null
        and (d.invocation_id is null or d.receipt_id is not null and d.released_at is not null)) confirmed,
      count(*) filter(where r.receipt_id is not null and r.receipt_body::jsonb->>'outcome'='completed') completed,
      count(*) filter(where a.state='settled' or c.state='published') settled,
      count(*) filter(where h.released_at is null or (d.invocation_id is not null and d.released_at is null)) unresolved
    from private.neural_compute_holds h
    left join private.neural_supervisor_releases r on r.dispatch_id=h.dispatch_id
    left join private.neural_delegated_speech_holds d on d.dispatch_id=h.dispatch_id
    left join private.neural_invocation_attempts a on a.dispatch_id=h.dispatch_id
    left join private.neural_media_chunk_attempts c on c.id=h.dispatch_id
    where h.job_id=p_job
  )
  select jsonb_build_object('job_id',j.id,
    'processing_state',case
      when j.cancel_requested_at is not null and j.state in ('queued','running') then 'cancellation_requested'
      when j.state='queued' and not private.compute_free(j.route->>'device',
        encode(sha256(convert_to(j.route::text,'UTF8')),'hex'),1) then 'waiting_for_resources'
      when j.state='queued' then 'queued'
      when j.state='running' and e.unresolved>0 and j.lease_until>statement_timestamp()
        and j.deadline>statement_timestamp() then 'processing'
      when j.state='running' and e.confirmed>0 and e.confirmed=e.attempts then 'process_stopped'
      when j.state='running' then 'admitted'
      else 'finished' end,
    'release_state',case
      when e.unresolved>0 and j.state='running' and j.lease_until>statement_timestamp()
        and j.deadline>statement_timestamp() and j.cancel_requested_at is null then 'pending'
      when e.unresolved>0 then 'uncertain'
      when e.attempts>0 and e.confirmed=e.attempts then 'confirmed'
      when e.attempts=0 and j.state='queued' and j.attempt=0 then 'not_started'
      else 'unavailable' end,
    'publication_state',case when j.state='succeeded' then 'published'
      when j.state='running' and e.completed>e.settled then 'pending'
      when j.state in ('failed','cancelled','reconciliation_required') then 'not_published' else 'not_yet_published' end,
    'settlement_state',case when j.state='succeeded' and e.attempts>0 and e.settled=e.attempts then 'settled'
      when e.completed>e.settled and j.state='running' then 'pending'
      when j.state='reconciliation_required' or e.unresolved>0 and j.state not in ('queued','running') then 'reconciliation_required'
      else 'unavailable' end,
    'replacement_state',case when e.attempts>0 then 'blocked' else 'not_applicable' end,
    'cancel_requested',j.cancel_requested_at is not null,
    'can_cancel',j.state in ('queued','running') and j.cancel_requested_at is null,
    'reconciliation_required',j.state='reconciliation_required' or (e.unresolved>0 and
      (j.state not in ('queued','running') or j.lease_until<=statement_timestamp() or j.deadline<=statement_timestamp())),
    'attempts',e.attempts,'primary_holds',e.primary_holds,'delegated_holds',e.speech_holds,
    'confirmed_attempts',e.confirmed)
  from job j cross join evidence e
$body$;
revoke all on function private.neural_execution_facts(uuid) from public,anon,authenticated,service_role;

create function public.neural_execution_statuses(p_workspace uuid,p_jobs uuid[]) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare actor uuid:=auth.uid();
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor)
    or p_jobs is null or cardinality(p_jobs)>20 or array_position(p_jobs,null) is not null then
    raise exception 'Invalid private neural status request' using errcode='42501'; end if;
  return coalesce((select jsonb_agg(private.neural_execution_facts(q.id) order by q.id)
    from private.durable_jobs q join private.neural_media n on n.id=q.id
    where q.workspace_id=p_workspace and q.actor_id=actor and q.id=any(p_jobs)
      and q.kind='neural_media' and n.expires_at>clock_timestamp()),'[]'::jsonb);
end
$body$;
revoke all on function public.neural_execution_statuses(uuid,uuid[]) from public,anon,authenticated,service_role;
grant execute on function public.neural_execution_statuses(uuid,uuid[]) to authenticated;

-- Complete bounded identity-free counts, not sampled entries or utilization.
alter function public.worker_pressure(text) rename to worker_pressure_before_neural_release;
alter function public.worker_pressure_before_neural_release(text) set schema private;
revoke all on function private.worker_pressure_before_neural_release(text) from public,anon,authenticated,service_role;
create function public.worker_pressure(p_kind text) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare base jsonb; stamp timestamptz:=statement_timestamp();
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode='42501'; end if;
  base:=private.worker_pressure_before_neural_release(p_kind);
  if p_kind is distinct from 'neural_media' then return base; end if;
  return base||(with evidence as (
    select h.*,d.invocation_id,d.released_at speech_released,d.receipt_id speech_receipt,
      r.receipt_id primary_receipt,r.receipt_body::jsonb->>'outcome' primary_outcome,
      a.state invocation_state,c.state checkpoint_state,
      coalesce(j.state='running' and j.fence=h.fence and j.lease_until>stamp and j.deadline>stamp,false) live,
      coalesce(j.state='reconciliation_required',false) reconcile,
      h.released_at is null or (d.invocation_id is not null and d.released_at is null) unresolved
    from private.neural_compute_holds h
    left join private.neural_delegated_speech_holds d on d.dispatch_id=h.dispatch_id
    left join private.neural_supervisor_releases r on r.dispatch_id=h.dispatch_id
    left join private.neural_invocation_attempts a on a.dispatch_id=h.dispatch_id
    left join private.neural_media_chunk_attempts c on c.id=h.dispatch_id
    left join private.durable_jobs j on j.id=h.job_id
  ) select jsonb_build_object(
    'neural_active_attempts',count(*) filter(where live and unresolved),
    'neural_primary_holds',count(*) filter(where released_at is null),
    'neural_cpu_holds',count(*) filter(where released_at is null and device='cpu'),
    'neural_gpu_holds',count(*) filter(where released_at is null and device<>'cpu'),
    'neural_speech_holds',count(*) filter(where invocation_id is not null and speech_released is null),
    'neural_pending_receipts',count(*) filter(where live and (primary_receipt is null or invocation_id is not null and speech_receipt is null)),
    'neural_missing_receipts',count(*) filter(where not live and unresolved and (primary_receipt is null or invocation_id is not null and speech_receipt is null)),
    'neural_uncertain_dispatch',count(*) filter(where unresolved and not live),
    'neural_interrupted_attempts',count(*) filter(where invocation_state in ('uncertain','reconciled') or checkpoint_state='interrupted'),
    'neural_unresolved_release',count(*) filter(where unresolved),
    'neural_pending_settlement',count(*) filter(where primary_outcome='completed'
      and (invocation_state in ('dispatched','uncertain') or checkpoint_state='started')),
    'neural_reconciliation_required',count(*) filter(where reconcile or unresolved and not live),
    'neural_oldest_hold_seconds',coalesce(greatest(0,floor(extract(epoch from stamp-min(opened_at) filter(where unresolved))))::bigint,0),
    'neural_blocked_replacement',count(*) filter(where unresolved and not live))
    from evidence);
end
$body$;
revoke all on function public.worker_pressure(text) from public,anon,authenticated,service_role;
grant execute on function public.worker_pressure(text) to service_role;
commit;
