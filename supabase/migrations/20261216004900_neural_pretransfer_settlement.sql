-- Unit 114. Definitive absence of a signed admission can settle an attempt
-- without pretending a native process existed or manufacturing a receipt.
begin;
create or replace function private.graph_neural_release_evidence(p_job uuid,p_root uuid,p_node text)
returns jsonb language sql stable security definer set search_path='' as $body$
  with dispatches as (
    select h.dispatch_id,h.fence,h.worker_id,h.kind,
      case when stopped.dispatch_id is null then r.binding else jsonb_build_object(
        'job_id',h.job_id,'dispatch_id',h.dispatch_id,'root_id',leg.root_id,'node',leg.graph_node,
        'worker_id',h.worker_id,'fence',h.fence,'attempt',job.attempt,
        'graph_digest',decision.graph_operation_review->>'graph_digest',
        'graph_revision',(select change->'revision' from jsonb_array_elements(root.graph_revisions) change
          where change->>'graph_digest'=decision.graph_operation_review->>'graph_digest'),
        'request_sha256',a.request_sha256,'allocation',jsonb_build_object('checkpoint',
          jsonb_build_object('ordinal',c.ordinal,'input_sha256',c.input_sha256))) end binding,
      stopped.dispatch_id is not null as prevented,
      r.receipt_id,r.receipt_body::jsonb as primary_body,
      s.invocation_id,s.receipt_id as speech_receipt_id,s.receipt_body::jsonb as speech_body,
      h.released_at as primary_released_at,s.released_at as speech_released_at,
      d.id as decision_id,
      a.attempt as invocation_attempt,c.ordinal,c.input_sha256,c.sha256 as checkpoint_output,
      c.state as checkpoint_state,
      coalesce(a.state='reconciled',c.state in ('published','interrupted'),false) as classified
    from private.neural_compute_holds h
    left join private.neural_supervisor_releases r on r.dispatch_id=h.dispatch_id
    left join private.neural_delegated_speech_holds s on s.dispatch_id=h.dispatch_id
    left join private.neural_release_decisions d on d.dispatch_id=h.dispatch_id and d.decision='confirm_release'
      and d.job_id=h.job_id and d.fence=h.fence and d.device=h.device
      and d.primary_receipt_id=r.receipt_id and d.speech_receipt_id is not distinct from s.receipt_id
    left join private.neural_invocation_attempts a on a.dispatch_id=h.dispatch_id and a.job_id=h.job_id
      and a.fence=h.fence and a.worker_id=h.worker_id
    left join private.neural_media_chunk_attempts c on c.id=h.dispatch_id and c.job_id=h.job_id
      and c.fence=h.fence and c.worker_id=h.worker_id
    left join private.neural_pretransfer_prevention stopped on stopped.dispatch_id=h.dispatch_id
      and stopped.job_id=h.job_id and stopped.fence=h.fence
    left join private.durable_jobs job on job.id=h.job_id
    left join private.route_decisions decision on decision.id=h.job_id
    left join private.route_legs leg on leg.id=h.job_id and leg.root_id=p_root and leg.graph_node=p_node
    left join private.route_roots root on root.root_id=leg.root_id
    where h.job_id=p_job
  )
  select case when count(*) between 1 and 60 and bool_and(coalesce(
      classified and primary_released_at is not null
      and (prevented and receipt_id is null and invocation_id is null and checkpoint_state is distinct from 'published'
        or receipt_id is not null and (decision_id is not null or checkpoint_state='published'))
      and binding->>'root_id'=p_root::text and binding->>'node'=p_node
      and binding->>'job_id'=p_job::text and binding->>'worker_id'=worker_id::text
      and binding->>'fence'=fence::text and binding->>'dispatch_id'=dispatch_id::text
      and (kind<>'checkpoint' or (binding#>>'{allocation,checkpoint,ordinal}'=ordinal::text
        and binding#>>'{allocation,checkpoint,input_sha256}'=input_sha256))
      and ((invocation_id is null and binding#>'{allocation,speech}' is null)
        or (invocation_id is not null and speech_receipt_id is not null and speech_released_at is not null))
      and not exists(select 1 from private.neural_media_chunk_attempts c
        where c.job_id=p_job and not exists(select 1 from private.neural_compute_holds h where h.dispatch_id=c.id))
      and not exists(select 1 from private.neural_invocation_attempts a
        where a.job_id=p_job and not exists(select 1 from private.neural_compute_holds h where h.dispatch_id=a.dispatch_id))
      and (checkpoint_state is distinct from 'published'
        or primary_body->>'output_sha256'=checkpoint_output),false))
    then jsonb_agg(jsonb_build_object(
      'dispatch_id',dispatch_id,'fence',fence,'attempt',binding->'attempt',
      'ordinal',ordinal,'input_sha256',input_sha256,'request_sha256',binding->>'request_sha256',
      'graph_digest',binding->>'graph_digest','graph_revision',binding->'graph_revision',
      'receipt_id',receipt_id,'speech_receipt_id',speech_receipt_id,'decision_id',decision_id,
      'outcome',case when prevented then 'prevented_before_execution' else primary_body->>'outcome' end,'speech_outcome',speech_body->>'outcome',
      'checkpoint_state',checkpoint_state,'checkpoint_output_sha256',checkpoint_output)
      order by ordinal nulls first,dispatch_id) end
  from dispatches
$body$;

create or replace function private.neural_replacement_allowed(p_previous uuid,p_workspace uuid,p_actor uuid)
returns boolean language sql security definer set search_path='' as $body$
  select exists(
    select 1 from private.durable_jobs j
    join private.neural_media n on n.id=j.id
    join private.neural_invocation_attempts a on a.job_id=j.id and a.state='reconciled'
    join private.neural_compute_holds h on h.dispatch_id=a.dispatch_id and h.released_at is not null
    left join private.neural_supervisor_releases r on r.dispatch_id=h.dispatch_id and r.receipt_id is not null
    left join private.neural_release_decisions d on d.dispatch_id=h.dispatch_id
      and d.decision='confirm_release' and d.primary_receipt_id=r.receipt_id
    left join private.neural_pretransfer_prevention stopped on stopped.dispatch_id=h.dispatch_id
      and stopped.job_id=h.job_id and stopped.fence=h.fence
    where (d.id is not null or stopped.dispatch_id is not null and a.reconciliation_code='SIGNED_ADMISSION_NEVER_ISSUED')
      and j.id=p_previous and j.workspace_id=p_workspace and j.actor_id=p_actor
      and j.kind='neural_media' and j.state in ('failed','cancelled','reconciliation_required')
      and j.result is null and n.artifact is null and j.finished_at is not null
      and n.expires_at>clock_timestamp() and private.job_actor_allowed(p_workspace,p_actor)
      and private.entitlement_job_allowed(p_workspace,'neural_media',j.id,true)
      -- Retained signed graph lineage is authoritative even if a route leg
      -- was later removed. This standalone RPC cannot escape the graph budget.
      and r.binding->>'root_id' is null and r.binding->>'node' is null
      and r.binding->>'graph_revision' is null
      and not exists(select 1 from private.route_legs l where l.id=j.id)
      and not exists(select 1 from private.neural_media_longform f where f.id=j.id)
      and not exists(select 1 from private.neural_replacement_lineage x where x.previous_job=j.id)
      and not exists(select 1 from private.neural_compute_holds x where x.job_id=j.id and x.released_at is null)
      and not exists(select 1 from private.neural_delegated_speech_holds x where x.job_id=j.id
        and (x.released_at is null or x.receipt_id is distinct from d.speech_receipt_id))
      and (n.source is null or exists(select 1 from private.vision_sources(p_workspace,p_actor) x where x=n.source))
      and (n.caption_source is null or exists(select 1 from private.vision_sources(p_workspace,p_actor) x where x=n.caption_source))
      and exists(select 1 from private.compute_listeners l where l.route=n.route and p_workspace=any(l.workspaces)
        and l.seen_at>clock_timestamp()-interval '45 seconds'
        and private.compute_free(l.device,l.identity,l.slots))
      and (n.route->>'family' not in ('speech-caption-srt','speech-caption-vtt','video-understanding')
        or (not exists(select 1 from private.neural_delegated_speech_holds x where x.released_at is null)
          and not exists(select 1 from private.neural_compute_holds x where x.device='cpu' and x.released_at is null)
          and not exists(select 1 from private.compute_allocations c join private.durable_jobs q
            on q.id=c.job_id and q.fence=c.fence where c.device='cpu' and q.state='running' and q.lease_until>clock_timestamp())
          and not exists(select 1 from private.durable_jobs q where q.kind='local_speech' and q.state='running')))
  )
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
      count(*) filter(where decision.dispatch_id is not null or stopped.dispatch_id is not null) reconciled,
      count(*) filter(where stopped.dispatch_id is not null) prevented,
      count(*) filter(where h.released_at is null or (d.invocation_id is not null and d.released_at is null)) unresolved
    from private.neural_compute_holds h
    left join private.neural_supervisor_releases r on r.dispatch_id=h.dispatch_id
    left join private.neural_delegated_speech_holds d on d.dispatch_id=h.dispatch_id
    left join private.neural_invocation_attempts a on a.dispatch_id=h.dispatch_id
    left join private.neural_media_chunk_attempts c on c.id=h.dispatch_id
    left join private.neural_termination_requests t on t.dispatch_id=h.dispatch_id
    left join private.neural_release_decisions decision on decision.dispatch_id=h.dispatch_id and decision.decision='confirm_release'
    left join private.neural_pretransfer_prevention stopped using (dispatch_id)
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
      when e.attempts>0 and e.prevented=e.attempts then 'not_started'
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
          when stopped.dispatch_id is not null then 'prevented_before_execution'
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
    left join private.neural_pretransfer_prevention stopped on stopped.dispatch_id=h.dispatch_id
    where (p_dispatch is not null and h.dispatch_id=p_dispatch)
      or (p_dispatch is null and (h.released_at is null or s.invocation_id is not null and s.released_at is null
        or stopped.dispatch_id is not null
        or (r.receipt_id is null and (j.state='succeeded' or settled.state='settled' or c.state='published'))
        or r.receipt_id is not null and (j.id is null or j.state in ('failed','cancelled','reconciliation_required'))
          and not exists(select 1 from private.neural_release_decisions d
              where d.dispatch_id=h.dispatch_id and d.decision='confirm_release')))
  ) source;
  return result;
end
$body$;

commit;
