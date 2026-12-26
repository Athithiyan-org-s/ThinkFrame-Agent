-- Operator-only, aggregate pressure signals for opted-in durable workers.
begin;
create index durable_queue_pressure on private.durable_jobs(kind,state,available_at)
 where state in ('queued','running','reconciliation_required');
create function public.worker_pressure(p_kind text) returns jsonb
language plpgsql security definer set search_path='' as $$
declare stamp timestamptz:=statement_timestamp(); gauges jsonb;
begin
  if p_kind is null or p_kind not in ('local_chat','gemini_chat','workflow_run','knowledge_ingest','local_speech','neural_media')
    then raise exception 'Unsupported worker' using errcode='22023'; end if;
  select jsonb_build_object(
    'ready',count(*) filter(where state='queued' and available_at<=stamp and deadline>stamp and cancel_requested_at is null),
    'delayed',count(*) filter(where state='queued' and available_at>stamp and deadline>stamp and cancel_requested_at is null),
    'oldest_seconds',coalesce(floor(extract(epoch from stamp-min(available_at)
      filter(where state='queued' and available_at<=stamp and deadline>stamp and cancel_requested_at is null)))::bigint,0),
    'leased',count(*) filter(where state='running' and lease_until>stamp and deadline>stamp),
    'expired',count(*) filter(where (state='running' and lease_until<=stamp) or (state in ('queued','running') and deadline<=stamp)),
    'reconciliation',count(*) filter(where state='reconciliation_required'),
    'cancelling',count(*) filter(where state in ('queued','running') and cancel_requested_at is not null))
    into gauges from private.durable_jobs where kind=p_kind and state in ('queued','running','reconciliation_required');
  if p_kind in ('local_chat','neural_media') then
    gauges:=gauges||(select jsonb_build_object(
      'cpu_leases',count(*) filter(where a.device='cpu'),
      'gpu_leases',count(*) filter(where a.device<>'cpu'),
      'gpu_devices_in_use',count(distinct a.device) filter(where a.device<>'cpu'))
      from private.compute_allocations a join private.durable_jobs j on j.id=a.job_id and j.fence=a.fence
      where j.kind=p_kind and j.state='running' and j.lease_until>stamp and j.deadline>stamp)
      ||(select jsonb_build_object(
      'cpu_routes',count(*) filter(where l.device='cpu'),
      'gpu_routes',count(*) filter(where l.device<>'cpu'))
      from private.compute_listeners l where l.seen_at>stamp-interval '45 seconds'
        and case when p_kind='local_chat' then l.route->>'mode'='registered'
          and l.context_at>stamp-interval '45 seconds' else l.route ? 'family' end);
  end if;
  if p_kind='local_chat' then
    gauges:=gauges||(select jsonb_build_object(
      'specialist_waiting',count(*) filter(where t.state='pending'),
      'specialist_running',count(*) filter(where t.state='running'))
      from private.local_specialist_tasks t join private.durable_jobs j on j.id=t.root and j.fence=t.fence
      where t.state in ('pending','running') and t.expires_at>stamp and j.state='running'
        and j.lease_until>stamp and j.deadline>stamp and j.cancel_requested_at is null);
  elsif p_kind='gemini_chat' then
    gauges:=gauges||(select jsonb_build_object(
      'provider_claims',count(*) filter(where q.execution_state='claimed'),
      'provider_ambiguous',count(*) filter(where q.execution_state='ambiguous'))
      from public.ai_free_quota_reservations q join public.ai_free_accounts a on a.id=q.account_id
      where q.execution_state in ('claimed','ambiguous') and a.provider_id='gemini');
  end if;
  return gauges;
end $$;
revoke all on function public.worker_pressure(text) from public,anon,authenticated,service_role;
grant execute on function public.worker_pressure(text) to service_role;
commit;
