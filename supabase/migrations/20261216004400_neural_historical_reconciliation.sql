-- Unit 109. Authorized evidence-loss classification never releases capacity.
begin;
alter table private.neural_release_decisions drop constraint neural_release_decisions_decision_check;
alter table private.neural_release_decisions
  add column evidence_limitation text,
  add constraint neural_release_decisions_decision_check
    check (decision in ('retain','confirm_release','unverifiable')),
  add constraint neural_release_decision_evidence_limitation
    check ((decision='unverifiable' and coalesce(evidence_limitation,'') in ('never_issued','irretrievably_unavailable'))
      or (decision<>'unverifiable' and evidence_limitation is null));

create function public.record_neural_release_decision(p_id uuid,p_dispatch uuid,p_job uuid,
  p_fence bigint,p_device text,p_decision text,p_reason text)
returns text language plpgsql security definer set search_path='' as $body$
declare h private.neural_compute_holds%rowtype; r private.neural_supervisor_releases%rowtype;
  s private.neural_delegated_speech_holds%rowtype; j private.durable_jobs%rowtype;
  previous private.neural_release_decisions%rowtype;
begin
  if auth.role() is distinct from 'service_role' or p_id is null or p_decision is null
    or p_decision not in ('retain','confirm_release','unverifiable')
    or (p_decision='unverifiable' and coalesce(p_reason,'') not in ('never_issued','irretrievably_unavailable'))
    or (p_decision<>'unverifiable' and p_reason is not null) then
    raise exception 'Invalid operator decision' using errcode='42501'; end if;
  -- Lock in the same order as a receipt submission; a separate durable-job
  -- lock prevents racing a still-current attempt or publication.
  select * into j from private.durable_jobs where id=p_job for update;
  if found and (j.state in ('queued','running') or j.lease_until>clock_timestamp()) then
    raise exception 'Current execution cannot be reconciled' using errcode='42501'; end if;
  select * into r from private.neural_supervisor_releases where dispatch_id=p_dispatch for update;
  select * into h from private.neural_compute_holds where dispatch_id=p_dispatch for update;
  if not found or (h.job_id,h.fence,h.device) is distinct from (p_job,p_fence,p_device) then
    raise exception 'Exact allocation identity required' using errcode='42501'; end if;
  select * into s from private.neural_delegated_speech_holds where dispatch_id=p_dispatch for update;
  select * into previous from private.neural_release_decisions where id=p_id;
  if found then
    if (previous.dispatch_id,previous.job_id,previous.fence,previous.device,previous.decision,previous.evidence_limitation)
      is not distinct from (p_dispatch,p_job,p_fence,p_device,p_decision,p_reason) then return 'ALREADY_RECORDED'; end if;
    raise exception 'Conflicting reconciliation identity' using errcode='23505';
  end if;
  if exists(select 1 from private.neural_release_decisions d where d.dispatch_id=p_dispatch
      and (d.decision=p_decision or d.decision='confirm_release')) then
    raise exception 'Conflicting reconciliation decision' using errcode='23505'; end if;
  if p_decision='confirm_release' then
    if r.receipt_id is null or h.released_at is null or
      (s.invocation_id is not null and (s.receipt_id is null or s.released_at is null)) then
      raise exception 'Authenticated release evidence incomplete' using errcode='42501'; end if;
    -- Preserve any terminal historical classification. Nothing here
    -- grants a replacement job, refunds usage or publishes output.
    update private.neural_invocation_attempts set state='reconciled',reconciled_at=clock_timestamp(),
      reconciliation_code='PROCESS_RELEASE_CONFIRMED_NO_PUBLICATION'
      where dispatch_id=p_dispatch and state in ('dispatched','uncertain');
    update private.neural_media_chunk_attempts set state='interrupted',finished_at=clock_timestamp()
      where id=p_dispatch and state='started';
  elsif r.receipt_id is not null and h.released_at is not null
    and (s.invocation_id is null or s.receipt_id is not null and s.released_at is not null) then
    raise exception 'Authenticated allocation release already established' using errcode='23505';
  end if;
  insert into private.neural_release_decisions(id,dispatch_id,job_id,fence,device,decision,
    primary_receipt_id,speech_receipt_id,evidence_limitation)
    values(p_id,p_dispatch,p_job,p_fence,p_device,p_decision,r.receipt_id,s.receipt_id,p_reason);
  return 'RECORDED';
end
$body$;

-- Preserve the existing operator call signature and policy.
create or replace function public.record_neural_release_decision(p_id uuid,p_dispatch uuid,p_job uuid,
  p_fence bigint,p_device text,p_decision text) returns text
language sql security definer set search_path='' as $body$
  select public.record_neural_release_decision(p_id,p_dispatch,p_job,p_fence,p_device,p_decision,null)
$body$;
revoke all on function public.record_neural_release_decision(uuid,uuid,uuid,bigint,text,text,text)
  from public,anon,authenticated,service_role;
grant execute on function public.record_neural_release_decision(uuid,uuid,uuid,bigint,text,text,text) to service_role;

create or replace function private.claim_neural_invocations_to_reconcile(p_limit integer)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare claimed jsonb;
begin
  if p_limit is null or p_limit<1 or p_limit>100 then
    raise exception 'Invalid reconciliation batch' using errcode='22023'; end if;
  with eligible as (
    select a.job_id,a.attempt from private.neural_invocation_attempts a
    join private.durable_jobs j on j.id=a.job_id
    join private.neural_compute_holds h on h.dispatch_id=a.dispatch_id and h.job_id=a.job_id
      and h.fence=a.fence and h.worker_id=a.worker_id and h.released_at is not null
    join private.neural_supervisor_releases r on r.dispatch_id=h.dispatch_id and r.receipt_id is not null
    left join private.neural_delegated_speech_holds speech on speech.dispatch_id=h.dispatch_id
    where a.state in ('dispatched','uncertain')
      and (speech.invocation_id is null and r.binding#>'{allocation,speech}' is null
        or speech.receipt_id is not null and speech.released_at is not null)
      and j.kind='neural_media'
      and j.state not in ('queued','running')
      and (j.lease_until is null or j.lease_until<=clock_timestamp())
      and (a.worker_id,a.fence) is not distinct from (j.worker_id,j.fence)
    order by a.dispatched_at,a.job_id,a.attempt
    limit p_limit
    for update of a skip locked
  ), marked as (
    update private.neural_invocation_attempts a set state='reconciled',
      reconciled_at=clock_timestamp(),reconciliation_code='PROCESS_RELEASE_CONFIRMED_NO_PUBLICATION'
      from eligible e where a.job_id=e.job_id and a.attempt=e.attempt
      returning a.attempt
  ) select coalesce(jsonb_agg(m.attempt order by m.attempt),'[]'::jsonb) into claimed from marked m;
  return jsonb_build_object('reconciled',jsonb_array_length(claimed));
end
$body$;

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
        'evidence_state',case
          when r.receipt_id is not null and h.released_at is not null and
            (s.invocation_id is null or s.receipt_id is not null and s.released_at is not null) then
            case
              when settled.state='settled' or c.state='published' or l.media_reservation_state='settled_without_publication' then 'settled'
              when r.receipt_body::jsonb->>'outcome'='not_started' then 'prevented_before_execution'
              when r.receipt_body::jsonb->>'outcome'='stopped_without_output' then 'interrupted_with_retained_evidence'
              else 'dispatched_with_confirmed_release' end
          when exists(select 1 from private.neural_release_decisions d
              where d.dispatch_id=h.dispatch_id and d.decision='unverifiable') then 'permanently_unverifiable'
          when j.state='succeeded' or settled.state='settled' or c.state='published' then 'published_with_incomplete_settlement'
          when r.receipt_id is null or s.invocation_id is not null and s.receipt_id is null then 'missing_release_evidence'
          else 'reconciliation_required' end,
        'primary_interruption_reason',r.receipt_body::jsonb->>'interruption_reason',
        'speech_interruption_reason',s.receipt_body::jsonb->>'interruption_reason',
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
            'recorded_at',d.recorded_at,'evidence_limitation',d.evidence_limitation,'primary_receipt_id',d.primary_receipt_id,
            'speech_receipt_id',d.speech_receipt_id) order by d.recorded_at)
          from private.neural_release_decisions d where d.dispatch_id=h.dispatch_id),'[]'::jsonb)) item
    from private.neural_compute_holds h
    left join private.neural_supervisor_releases r on r.dispatch_id=h.dispatch_id
    left join private.neural_delegated_speech_holds s on s.dispatch_id=h.dispatch_id
    left join private.durable_jobs j on j.id=h.job_id
    left join private.neural_media n on n.id=h.job_id
    left join private.neural_termination_requests t on t.dispatch_id=h.dispatch_id
    left join private.neural_invocation_attempts settled on settled.dispatch_id=h.dispatch_id
    left join private.neural_media_chunk_attempts c on c.id=h.dispatch_id
    left join private.route_legs l on l.id=h.job_id
    where (p_dispatch is not null and h.dispatch_id=p_dispatch)
      or (p_dispatch is null and (h.released_at is null or s.invocation_id is not null and s.released_at is null
        or (r.receipt_id is null and (j.state='succeeded' or settled.state='settled' or c.state='published'))
        or r.receipt_id is not null and (j.id is null or j.state in ('failed','cancelled','reconciliation_required'))
          and not exists(select 1 from private.neural_release_decisions d
              where d.dispatch_id=h.dispatch_id and d.decision='confirm_release')))
  ) source;
  return result;
end
$body$;

create or replace function private.neural_execution_facts(p_job uuid) returns jsonb
language sql security definer set search_path='' as $body$
  with job as (
    select q.*,n.route,l.media_reservation_state,
      exists(select 1 from private.graph_neural_checkpoint_reuse where successor_job=q.id) reused
    from private.durable_jobs q join private.neural_media n on n.id=q.id
    left join private.route_legs l on l.id=q.id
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
      when e.attempts=0 and j.effect_started_at is null and j.state in ('queued','cancelled','failed') then 'not_started'
      else 'unavailable' end,
    'publication_state',case when j.state='succeeded' then 'published'
      when j.state='running' and e.completed>e.settled then 'pending'
      when j.state in ('failed','cancelled','reconciliation_required') then 'not_published' else 'not_yet_published' end,
    'settlement_state',case when j.state='succeeded' and e.attempts>0 and e.settled=e.attempts then 'settled'
      when j.media_reservation_state='published' and j.state='succeeded' and j.reused and e.unresolved=0 then 'settled'
      when j.media_reservation_state='settled_without_publication' then 'reconciled_without_publication'
      when j.state='succeeded' or e.completed>e.settled and j.state='running' then 'pending'
      when j.state in ('failed','cancelled','reconciliation_required') and e.attempts>0
        and e.reconciled=e.attempts and e.unresolved=0 then 'reconciled_without_publication'
      when j.state='reconciliation_required' or e.unresolved>0 and j.state not in ('queued','running') then 'reconciliation_required'
      else 'unavailable' end,
    'replacement_state',case when private.neural_replacement_allowed(j.id,j.workspace_id,j.actor_id) then 'review_required'
      when e.attempts>0 then 'blocked' else 'not_applicable' end,
    'cancel_requested',j.cancel_requested_at is not null,
    'can_cancel',j.state in ('queued','running') and j.cancel_requested_at is null,
    'reconciliation_required',(j.state='reconciliation_required' and j.media_reservation_state is distinct from 'settled_without_publication'
      and (e.attempts=0 or e.reconciled<>e.attempts)) or (e.unresolved>0 and
      (j.state not in ('queued','running') or j.lease_until<=statement_timestamp() or j.deadline<=statement_timestamp())),
    'attempts',e.attempts,'primary_holds',e.primary_holds,'delegated_holds',e.speech_holds,
    'confirmed_attempts',e.confirmed)
  from job j cross join evidence e
$body$;

commit;
