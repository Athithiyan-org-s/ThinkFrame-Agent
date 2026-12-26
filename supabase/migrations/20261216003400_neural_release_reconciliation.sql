-- Unit 095: restricted, attempt-specific administrative recovery.
begin;
create table private.neural_release_decisions (
  id uuid primary key,
  dispatch_id uuid not null references private.neural_compute_holds(dispatch_id),
  job_id uuid not null,
  fence bigint not null,
  device text not null,
  decision text not null check(decision in ('retain','confirm_release')),
  primary_receipt_id uuid,
  speech_receipt_id uuid,
  recorded_at timestamptz not null default clock_timestamp(),
  unique(dispatch_id,decision)
);
alter table private.neural_release_decisions enable row level security;
alter table private.neural_release_decisions force row level security;
revoke all on private.neural_release_decisions from public,anon,authenticated,service_role;

create function public.neural_release_review(p_dispatch uuid default null)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare result jsonb;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode='42501'; end if;
  select jsonb_build_object('schema','thinkframe.neural-release-review.v1',
    'total',count(*),'items',coalesce(jsonb_agg(item order by opened_at,dispatch_id)
      filter(where position<=100),'[]'::jsonb)) into result
  from (
    select h.opened_at,h.dispatch_id,row_number() over(order by h.opened_at,h.dispatch_id) as position,
      jsonb_build_object('dispatch_id',h.dispatch_id,'job_id',h.job_id,'fence',h.fence,
        'device',h.device,'kind',h.kind,'opened_at',h.opened_at,'released_at',h.released_at,
        'job_state',j.state,'history_erased',j.id is null,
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
    where (p_dispatch is not null and h.dispatch_id=p_dispatch)
      or (p_dispatch is null and (h.released_at is null or s.invocation_id is not null and s.released_at is null
        or r.receipt_id is not null and (j.id is null or j.state in ('failed','cancelled','reconciliation_required'))
          and not exists(select 1 from private.neural_release_decisions d
              where d.dispatch_id=h.dispatch_id and d.decision='confirm_release')))
  ) source;
  return result;
end
$body$;

create function public.record_neural_release_decision(p_id uuid,p_dispatch uuid,p_job uuid,
  p_fence bigint,p_device text,p_decision text)
returns text language plpgsql security definer set search_path='' as $body$
declare h private.neural_compute_holds%rowtype; r private.neural_supervisor_releases%rowtype;
  s private.neural_delegated_speech_holds%rowtype; j private.durable_jobs%rowtype;
  previous private.neural_release_decisions%rowtype;
begin
  if auth.role() is distinct from 'service_role' or p_id is null or p_decision is null
    or p_decision not in ('retain','confirm_release') then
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
    if (previous.dispatch_id,previous.job_id,previous.fence,previous.device,previous.decision)
      is not distinct from (p_dispatch,p_job,p_fence,p_device,p_decision) then return 'ALREADY_RECORDED'; end if;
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
  elsif h.released_at is not null and (s.invocation_id is null or s.released_at is not null) then
    raise exception 'Allocation release already established' using errcode='23505';
  end if;
  insert into private.neural_release_decisions(id,dispatch_id,job_id,fence,device,decision,
    primary_receipt_id,speech_receipt_id)
    values(p_id,p_dispatch,p_job,p_fence,p_device,p_decision,r.receipt_id,s.receipt_id);
  return 'RECORDED';
end
$body$;
revoke all on function public.neural_release_review(uuid),
  public.record_neural_release_decision(uuid,uuid,uuid,bigint,text,text)
  from public,anon,authenticated,service_role;
grant execute on function public.neural_release_review(uuid),
  public.record_neural_release_decision(uuid,uuid,uuid,bigint,text,text) to service_role;
commit;
