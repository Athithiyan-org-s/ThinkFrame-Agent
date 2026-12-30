-- Unit 112. Carry retained evidence across successive reviewed graph revisions
-- while preserving the first executing job, dispatch, and authenticated output.
begin;
alter table private.graph_neural_checkpoint_reuse add column original_job uuid;
update private.graph_neural_checkpoint_reuse set original_job=previous_job;
alter table private.graph_neural_checkpoint_reuse alter column original_job set not null;

create or replace function private.effective_neural_checkpoint(p_job uuid,p_ordinal integer,p_require_auth boolean default true)
returns setof private.neural_media_chunk_attempts language sql stable security definer set search_path='' as $body$
  select c.* from private.neural_media_chunk_attempts c
    where c.job_id=p_job and c.ordinal=p_ordinal and c.state='published'
      and (not p_require_auth or exists(
        select 1 from private.neural_compute_holds h
        join private.neural_supervisor_releases r on r.dispatch_id=h.dispatch_id and r.receipt_id is not null
        join private.route_decisions decision on decision.id=c.job_id
        left join private.neural_delegated_speech_holds speech on speech.dispatch_id=h.dispatch_id
        where h.dispatch_id=c.id and h.job_id=c.job_id and h.worker_id=c.worker_id and h.fence=c.fence
          and h.released_at is not null and r.binding->>'graph_digest'=decision.graph_operation_review->>'graph_digest'
          and r.binding#>>'{allocation,checkpoint,grant_digest}'=decision.graph_authorization_digest
          and r.binding#>>'{allocation,checkpoint,input_sha256}'=c.input_sha256
          and r.receipt_body::jsonb->>'outcome'='completed' and r.receipt_body::jsonb->>'output_sha256'=c.sha256
          and (r.binding#>'{allocation,speech}' is null and speech.invocation_id is null
            or speech.receipt_id is not null and speech.released_at is not null)))
  union all
  select c.* from private.graph_neural_checkpoint_reuse ref
    join private.neural_media_chunk_attempts c on c.id=ref.original_dispatch and c.job_id=ref.original_job
      and c.ordinal=ref.ordinal and c.state='published' and c.process_released_at is not null
    join private.graph_neural_successor_attempts successor on successor.successor_job=ref.successor_job
      and successor.previous_job=ref.previous_job
    join private.neural_media_longform current_contract on current_contract.id=ref.successor_job
      and current_contract.root_id=successor.root_id and current_contract.grant_digest=successor.grant_digest
    join private.neural_media_longform old_contract on old_contract.id=ref.original_job
      and old_contract.root_id=current_contract.root_id and old_contract.contract_digest=current_contract.contract_digest
    join private.durable_jobs current_job on current_job.id=ref.successor_job
    join private.durable_jobs old_job on old_job.id=ref.original_job
      and old_job.workspace_id=current_job.workspace_id and old_job.actor_id=current_job.actor_id
    join private.neural_media current_media on current_media.id=current_job.id
      and current_media.expires_at>statement_timestamp()
    join private.neural_media old_media on old_media.id=old_job.id and old_media.expires_at>statement_timestamp()
      and old_media.route=current_media.route and old_media.source is not distinct from current_media.source
      and old_media.caption_source is not distinct from current_media.caption_source
    join private.neural_compute_holds h on h.dispatch_id=c.id and h.job_id=c.job_id and h.fence=c.fence
      and h.worker_id=c.worker_id and h.released_at is not null
    join private.neural_supervisor_releases r on r.dispatch_id=c.id and r.receipt_id=ref.primary_receipt
      and r.binding->>'root_id'=successor.root_id::text
      and r.binding#>>'{allocation,checkpoint,ordinal}'=ref.ordinal::text
      and r.binding#>>'{allocation,checkpoint,input_sha256}'=ref.input_sha256
      and r.receipt_body::jsonb->>'outcome'='completed'
      and r.receipt_body::jsonb->>'output_sha256'=ref.output_sha256
    left join private.neural_delegated_speech_holds speech on speech.dispatch_id=c.id
    where ref.successor_job=p_job and ref.ordinal=p_ordinal
      and c.input_sha256=ref.input_sha256 and c.sha256=ref.output_sha256
      and c.sha256=encode(sha256(c.artifact),'hex')
      and (r.binding#>'{allocation,speech}' is null and speech.invocation_id is null and ref.speech_receipt is null
        or speech.receipt_id=ref.speech_receipt and speech.released_at is not null)
      and not exists(select 1 from private.neural_media_chunk_attempts local
        where local.job_id=p_job and local.ordinal=p_ordinal)
$body$;

create or replace function private.bind_graph_neural_checkpoint_reuse() returns trigger
language plpgsql security definer set search_path='' as $body$
declare lineage jsonb; item jsonb; prior uuid; retained private.neural_media_longform%rowtype;
  inherited private.graph_neural_checkpoint_reuse%rowtype; checkpoint private.neural_media_chunk_attempts%rowtype;
begin
  select a.previous_job into prior from private.graph_neural_successor_attempts a where a.successor_job=new.id;
  if prior is null then return new; end if;
  select revision#>array['neural_replacements',a.successor_node] into lineage
    from private.graph_neural_successor_attempts a join private.route_roots r on r.root_id=a.root_id
    cross join lateral jsonb_array_elements(r.graph_revisions) revision
    where a.successor_job=new.id and revision->'neural_replacements' ? a.successor_node;
  select * into retained from private.neural_media_longform where id=prior;
  if retained.id is null and lineage->'dispatches'='[]'::jsonb then return new; end if;
  if lineage is null or retained.id is null or retained.root_id is distinct from new.root_id
    or retained.contract_digest is distinct from new.contract_digest then
    raise exception 'Exact retained checkpoint contract required' using errcode='42501';
  end if;
  for item in select value from jsonb_array_elements(lineage->'dispatches')
    where value->>'checkpoint_state'='published'
  loop
    insert into private.graph_neural_checkpoint_reuse
      (successor_job,ordinal,previous_job,original_job,original_dispatch,primary_receipt,speech_receipt,input_sha256,output_sha256)
    select new.id,c.ordinal,prior,prior,c.id,r.receipt_id,s.receipt_id,c.input_sha256,c.sha256
    from private.neural_media_chunk_attempts c
    join private.neural_supervisor_releases r on r.dispatch_id=c.id
    left join private.neural_delegated_speech_holds s on s.dispatch_id=c.id
    where c.id=(item->>'dispatch_id')::uuid and c.job_id=prior and c.state='published'
      and c.ordinal=(item->>'ordinal')::integer and c.input_sha256=item->>'input_sha256'
      and c.sha256=item->>'checkpoint_output_sha256' and r.receipt_id=(item->>'receipt_id')::uuid
      and s.receipt_id is not distinct from (item->>'speech_receipt_id')::uuid;
    if not found then raise exception 'Reviewed checkpoint was erased or changed' using errcode='42501'; end if;
  end loop;
end
$body$;

create or replace function private.graph_neural_replacement_evidence(p_root uuid,p_node text,p_workspace uuid,p_actor uuid)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare root private.route_roots%rowtype; leg private.route_legs%rowtype;
  prior private.durable_jobs%rowtype; media private.neural_media%rowtype;
  grant_row jsonb; definition jsonb; source_snapshot jsonb; evidence jsonb; reservation jsonb;
  capacity jsonb; completion integer; inherited jsonb;
begin
  select r.* into root from private.route_roots r join private.durable_jobs j on j.id=r.root_id
    where r.root_id=p_root and j.workspace_id=p_workspace and j.actor_id=p_actor
      and r.graph_requested and r.stopped_at is null and r.expires_at>clock_timestamp();
  if root.root_id is null or root.revision>=16 or not private.job_actor_allowed(p_workspace,p_actor) then return null; end if;
  select * into leg from private.route_legs where root_id=p_root and graph_node=p_node;
  select * into prior from private.durable_jobs where id=leg.id and workspace_id=p_workspace and actor_id=p_actor
    and kind='neural_media' and state in ('failed','cancelled','reconciliation_required') and result is null;
  select * into media from private.neural_media where id=prior.id and expires_at>clock_timestamp() and artifact is null;
  if media.id is null or leg.media_reservation_state not in ('settled_without_publication','released')
    or not private.entitlement_job_allowed(p_workspace,'neural_media',prior.id,true) then return null; end if;
  if exists(select 1 from private.graph_neural_checkpoint_reuse r where r.successor_job=prior.id
      and not exists(select 1 from private.effective_neural_checkpoint(prior.id,r.ordinal) c where c.id=r.original_dispatch))
  then return null; end if;
  select coalesce(jsonb_agg(to_jsonb(r)-array['successor_job','previous_job'] order by r.ordinal),'[]'::jsonb)
    into inherited from private.graph_neural_checkpoint_reuse r where r.successor_job=prior.id;
  grant_row:=private.graph_media_grant(p_root,p_node,prior.id);
  select value into definition from jsonb_array_elements(root.graph_plan->'tasks') where value->>'id'=p_node;
  reservation:=grant_row->'resource_reservation';
  completion:=coalesce((grant_row->>'completion_seconds')::integer,(grant_row->>'seconds')::integer);
  if definition->>'action' is distinct from 'media' or grant_row->>'payload_erased_at' is not null
    or grant_row->>'graph_digest' is distinct from root.graph_digest or reservation is null
    or completion is null or root.expires_at<=clock_timestamp()+make_interval(secs=>completion)
    or root.graph_media_requests_reserved+1>root.graph_media_request_limit
    or root.graph_media_wall_seconds_reserved+(reservation->>'wall_seconds')::integer>root.graph_media_wall_seconds_limit
    or root.graph_media_cpu_seconds_reserved+(reservation->>'cpu_seconds')::integer>root.graph_media_cpu_seconds_limit
    or root.graph_media_storage_bytes_reserved+(reservation->>'storage_bytes')::integer>root.graph_media_storage_bytes_limit
    or grant_row#>'{selection,route}' is distinct from media.route then return null; end if;
  if leg.media_reservation_state='released' then
    if prior.effect_started_at is not null or exists(select 1 from private.neural_compute_holds where job_id=prior.id)
      or exists(select 1 from private.neural_media_chunk_attempts where job_id=prior.id) then return null; end if;
    evidence:='[]'::jsonb;
  else
    evidence:=private.graph_neural_release_evidence(prior.id,p_root,p_node);
    if evidence is null or exists(select 1 from jsonb_array_elements(evidence) item
      where item->>'graph_digest' is distinct from root.graph_digest
        or item->>'graph_revision' is distinct from root.graph_revision::text) then return null; end if;
  end if;
  begin
    source_snapshot:=private.graph_media_sources(p_workspace,p_actor,definition,grant_row->>'source_token',
      grant_row->>'caption_source_token');
  exception when sqlstate '42501' or sqlstate '22023' then return null;
  end;
  if source_snapshot->'source' is distinct from grant_row#>'{selection,source}'
    or source_snapshot->'caption_source' is distinct from grant_row#>'{selection,caption}' then return null; end if;
  capacity:=public.compute_availability(p_workspace);
  if capacity->'denied' ? 'neural_media' or not exists(
    select 1 from jsonb_array_elements(capacity->'listeners') listener
    where listener->'route'=media.route and listener->'policy_allowed'='true'::jsonb
      and listener->'available'='true'::jsonb) then return null; end if;
  if media.route->>'family' in ('speech-caption-srt','speech-caption-vtt','video-understanding')
    and (exists(select 1 from private.neural_delegated_speech_holds h where h.released_at is null)
      or exists(select 1 from private.neural_compute_holds h where h.device='cpu' and h.released_at is null)
      or exists(select 1 from private.compute_allocations c join private.durable_jobs j on j.id=c.job_id
        and j.fence=c.fence where c.device='cpu' and j.state='running' and j.lease_until>clock_timestamp())
      or exists(select 1 from private.durable_jobs j where j.kind='local_speech' and j.state='running')) then
    return null;
  end if;
  return jsonb_build_object('previous_job',prior.id,'previous_attempt',prior.attempt,
    'previous_fence',prior.fence,'previous_state',prior.state,'previous_graph_revision',root.graph_revision,
    'previous_graph_digest',root.graph_digest,'previous_node',p_node,
    'previous_grant_digest',grant_row->>'grant_digest','previous_review_digest',grant_row->>'review_digest',
    'definition_digest',private.graph_media_payload_digest(definition-'id'),
    'selection_digest',private.graph_media_payload_digest(grant_row->'selection'),
    'source_sha256',grant_row#>'{selection,source_sha256}',
    'caption_sha256',grant_row#>'{selection,caption_sha256}',
    'resource_reservation',reservation,'completion_seconds',completion,'dispatches',evidence,
    'inherited_checkpoints',inherited,
    'reservation_state',leg.media_reservation_state);
end
$body$;

commit;
