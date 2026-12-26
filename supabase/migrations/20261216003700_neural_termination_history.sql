-- Unit 100: durable broker termination intent, not native release evidence.
begin;
create table private.neural_termination_requests (
  dispatch_id uuid primary key references private.neural_compute_holds(dispatch_id),
  requested_at timestamptz not null default clock_timestamp()
);
alter table private.neural_termination_requests enable row level security;
alter table private.neural_termination_requests force row level security;
revoke all on private.neural_termination_requests from public,anon,authenticated,service_role;

create function public.record_neural_termination_request(p_id uuid,p_worker uuid,p_fence bigint,p_dispatch uuid)
returns text language plpgsql security definer set search_path='' as $body$
begin
  if auth.role() is distinct from 'service_role' or not exists(
    select 1 from private.neural_compute_holds h join private.neural_supervisor_releases r using(dispatch_id)
    where h.dispatch_id=p_dispatch and h.job_id=p_id and h.worker_id=p_worker and h.fence=p_fence
  ) then raise exception 'Exact termination request binding required' using errcode='42501'; end if;
  -- An expired lease does not prevent the original broker requesting its
  -- own process stop. This event cannot release any hold or confer authority.
  insert into private.neural_termination_requests(dispatch_id) values(p_dispatch)
    on conflict(dispatch_id) do nothing;
  return 'RECORDED';
end
$body$;
revoke all on function public.record_neural_termination_request(uuid,uuid,bigint,uuid)
  from public,anon,authenticated,service_role;
grant execute on function public.record_neural_termination_request(uuid,uuid,bigint,uuid) to service_role;

create or replace function private.neural_execution_facts(p_job uuid) returns jsonb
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
      count(*) filter(where t.dispatch_id is not null and (h.released_at is null or
        (d.invocation_id is not null and d.released_at is null))) termination_pending,
      count(*) filter(where decision.dispatch_id is not null) reconciled,
      count(*) filter(where h.released_at is null or (d.invocation_id is not null and d.released_at is null)) unresolved
    from private.neural_compute_holds h
    left join private.neural_supervisor_releases r on r.dispatch_id=h.dispatch_id
    left join private.neural_delegated_speech_holds d on d.dispatch_id=h.dispatch_id
    left join private.neural_invocation_attempts a on a.dispatch_id=h.dispatch_id
    left join private.neural_media_chunk_attempts c on c.id=h.dispatch_id
    left join private.neural_termination_requests t on t.dispatch_id=h.dispatch_id
    left join private.neural_release_decisions decision on decision.dispatch_id=h.dispatch_id and decision.decision='confirm_release'
    where h.job_id=p_job
  )
  select jsonb_build_object('job_id',j.id,
    'processing_state',case
      when e.termination_pending>0 then 'termination_requested'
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
        and j.deadline>statement_timestamp() and j.cancel_requested_at is null and e.termination_pending=0 then 'pending'
      when e.unresolved>0 then 'uncertain'
      when e.attempts>0 and e.confirmed=e.attempts then 'confirmed'
      when e.attempts=0 and j.state='queued' and j.attempt=0 then 'not_started'
      else 'unavailable' end,
    'publication_state',case when j.state='succeeded' then 'published'
      when j.state='running' and e.completed>e.settled then 'pending'
      when j.state in ('failed','cancelled','reconciliation_required') then 'not_published' else 'not_yet_published' end,
    'settlement_state',case when j.state='succeeded' and e.attempts>0 and e.settled=e.attempts then 'settled'
      when e.completed>e.settled and j.state='running' then 'pending'
      when j.state in ('failed','cancelled','reconciliation_required') and e.attempts>0
        and e.reconciled=e.attempts and e.unresolved=0 then 'reconciled_without_publication'
      when j.state='reconciliation_required' or e.unresolved>0 and j.state not in ('queued','running') then 'reconciliation_required'
      else 'unavailable' end,
    'replacement_state',case when private.neural_replacement_allowed(j.id,j.workspace_id,j.actor_id) then 'review_required'
      when e.attempts>0 then 'blocked' else 'not_applicable' end,
    'cancel_requested',j.cancel_requested_at is not null,
    'can_cancel',j.state in ('queued','running') and j.cancel_requested_at is null,
    'reconciliation_required',(j.state='reconciliation_required' and (e.attempts=0 or e.reconciled<>e.attempts)) or (e.unresolved>0 and
      (j.state not in ('queued','running') or j.lease_until<=statement_timestamp() or j.deadline<=statement_timestamp())),
    'attempts',e.attempts,'primary_holds',e.primary_holds,'delegated_holds',e.speech_holds,
    'confirmed_attempts',e.confirmed)
  from job j cross join evidence e
$body$;

-- Only current members can see their own retained metadata. Do not recover
-- erased content, names, source paths, route, prompt, or actor identity.
-- A deleted durable row cannot establish a caller binding and is operator-only.
create function public.neural_erased_execution_history(p_workspace uuid) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare actor uuid:=auth.uid();
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor) then
    raise exception 'Private neural history unavailable' using errcode='42501'; end if;
  return coalesce((select jsonb_agg(item order by stamp desc) from (
    select j.created_at stamp,jsonb_build_object(
      'job_id',j.id,'state','history_erased','attempts',count(*),
      'primary_holds',count(*) filter(where h.released_at is null),
      'delegated_holds',count(*) filter(where d.invocation_id is not null and d.released_at is null),
      'confirmed_attempts',count(*) filter(where r.receipt_id is not null and h.released_at is not null
        and (d.invocation_id is null or d.receipt_id is not null and d.released_at is not null))) item
    from private.durable_jobs j
    join private.neural_compute_holds h on h.job_id=j.id
    left join private.neural_media n on n.id=j.id
    left join private.neural_supervisor_releases r using(dispatch_id)
    left join private.neural_delegated_speech_holds d using(dispatch_id)
    where j.workspace_id=p_workspace and j.actor_id=actor and j.kind='neural_media'
      and n.id is null and j.state not in ('queued','running')
    group by j.id,j.created_at order by j.created_at desc,j.id limit 20
  ) history),'[]'::jsonb);
end
$body$;
revoke all on function public.neural_erased_execution_history(uuid) from public,anon,authenticated,service_role;
grant execute on function public.neural_erased_execution_history(uuid) to authenticated;

create or replace function public.neural_release_review(p_dispatch uuid default null)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare result jsonb;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode='42501'; end if;
  select jsonb_build_object('schema','thinkframe.neural-release-review.v1',
    'total',count(*),'items',coalesce(jsonb_agg(item order by opened_at,dispatch_id)
      filter(where position<=40),'[]'::jsonb)) into result
  from (
    select h.opened_at,h.dispatch_id,row_number() over(order by h.opened_at,h.dispatch_id) as position,
      jsonb_build_object('dispatch_id',h.dispatch_id,'job_id',h.job_id,'fence',h.fence,
        'device',h.device,'kind',h.kind,'opened_at',h.opened_at,'released_at',h.released_at,
        'job_state',j.state,'history_erased',n.id is null,
        'termination_requested_at',t.requested_at,
        'root_id',r.binding->'root_id','node',r.binding->'node',
        'graph_revision',r.binding->'graph_revision',
        'attempt',r.binding->'attempt','ordinal',r.binding#>'{allocation,checkpoint,ordinal}',
        'allocation_identity',r.binding#>'{allocation,identity}',
        'primary_receipt_id',r.receipt_id,'primary_outcome',r.receipt_body::jsonb->>'outcome',
        'primary_supervisor_generation',r.receipt_body::jsonb->>'supervisor_generation',
        'speech_invocation_id',s.invocation_id,'speech_released_at',s.released_at,
        'speech_receipt_id',s.receipt_id,'speech_outcome',s.receipt_body::jsonb->>'outcome',
        'speech_supervisor_generation',s.receipt_body::jsonb->>'supervisor_generation',
        'decisions',coalesce((select jsonb_agg(jsonb_build_object('id',d.id,'decision',d.decision,
            'recorded_at',d.recorded_at,'primary_receipt_id',d.primary_receipt_id,
            'speech_receipt_id',d.speech_receipt_id) order by d.recorded_at)
          from private.neural_release_decisions d where d.dispatch_id=h.dispatch_id),'[]'::jsonb)) item
    from private.neural_compute_holds h
    left join private.neural_supervisor_releases r on r.dispatch_id=h.dispatch_id
    left join private.neural_delegated_speech_holds s on s.dispatch_id=h.dispatch_id
    left join private.durable_jobs j on j.id=h.job_id
    left join private.neural_media n on n.id=h.job_id
    left join private.neural_termination_requests t on t.dispatch_id=h.dispatch_id
    where (p_dispatch is not null and h.dispatch_id=p_dispatch)
      or (p_dispatch is null and (h.released_at is null or s.invocation_id is not null and s.released_at is null
        or r.receipt_id is not null and (j.id is null or j.state in ('failed','cancelled','reconciliation_required'))
          and not exists(select 1 from private.neural_release_decisions d
              where d.dispatch_id=h.dispatch_id and d.decision='confirm_release')))
  ) source;
  return result;
end
$body$;

commit;
