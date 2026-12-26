-- Unit 107. A successor references exact retained checkpoint evidence.
-- A reused checkpoint never becomes a synthetic execution or new receipt.
begin;
create table private.graph_neural_checkpoint_reuse (
  successor_job uuid not null references private.neural_media_longform(id) on delete cascade,
  ordinal integer not null check (ordinal between 1 and 30),
  previous_job uuid not null,
  original_dispatch uuid not null,
  primary_receipt uuid not null,
  speech_receipt uuid,
  input_sha256 text not null,
  output_sha256 text not null,
  primary key (successor_job,ordinal),
  unique (successor_job,original_dispatch)
);
alter table private.graph_neural_checkpoint_reuse enable row level security;
alter table private.graph_neural_checkpoint_reuse force row level security;
revoke all on private.graph_neural_checkpoint_reuse from public,anon,authenticated,service_role;

create function private.bind_graph_neural_checkpoint_reuse() returns trigger
language plpgsql security definer set search_path='' as $body$
declare lineage jsonb; item jsonb; prior uuid; retained private.neural_media_longform%rowtype;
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
    or retained.contract_digest is distinct from new.contract_digest
    or exists(select 1 from private.graph_neural_checkpoint_reuse p where p.successor_job=prior) then
    raise exception 'Exact retained checkpoint contract required' using errcode='42501';
  end if;
  for item in select value from jsonb_array_elements(lineage->'dispatches')
    where value->>'checkpoint_state'='published'
  loop
    insert into private.graph_neural_checkpoint_reuse
      (successor_job,ordinal,previous_job,original_dispatch,primary_receipt,speech_receipt,input_sha256,output_sha256)
    select new.id,c.ordinal,prior,c.id,r.receipt_id,s.receipt_id,c.input_sha256,c.sha256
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
revoke all on function private.bind_graph_neural_checkpoint_reuse()
  from public,anon,authenticated,service_role;
create trigger bind_graph_neural_checkpoint_reuse after insert on private.neural_media_longform
  for each row execute function private.bind_graph_neural_checkpoint_reuse();

-- All callers independently establish successor source retention and worker
-- or actor scope before reading this helper. Re-check retained bytes and
-- signed lineage every time rather than copying output or ownership.
create function private.effective_neural_checkpoint(p_job uuid,p_ordinal integer,p_require_auth boolean default true)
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
    join private.neural_media_chunk_attempts c on c.id=ref.original_dispatch and c.job_id=ref.previous_job
      and c.ordinal=ref.ordinal and c.state='published' and c.process_released_at is not null
    join private.graph_neural_successor_attempts successor on successor.successor_job=ref.successor_job
      and successor.previous_job=ref.previous_job
    join private.neural_media_longform current_contract on current_contract.id=ref.successor_job
      and current_contract.root_id=successor.root_id and current_contract.grant_digest=successor.grant_digest
    join private.neural_media_longform old_contract on old_contract.id=ref.previous_job
      and old_contract.root_id=current_contract.root_id and old_contract.contract_digest=current_contract.contract_digest
    join private.durable_jobs current_job on current_job.id=ref.successor_job
    join private.durable_jobs old_job on old_job.id=ref.previous_job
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
revoke all on function private.effective_neural_checkpoint(uuid,integer,boolean)
  from public,anon,authenticated,service_role;

create function private.prevent_checkpoint_reexecution() returns trigger
language plpgsql security definer set search_path='' as $body$
begin
  if exists(select 1 from private.graph_neural_checkpoint_reuse where successor_job=new.job_id and ordinal=new.ordinal) then
    raise exception 'A reviewed retained checkpoint cannot be executed again' using errcode='42501';
  end if;
  return new;
end
$body$;
revoke all on function private.prevent_checkpoint_reexecution() from public,anon,authenticated,service_role;
create trigger prevent_checkpoint_reexecution before insert on private.neural_media_chunk_attempts
  for each row execute function private.prevent_checkpoint_reexecution();

create or replace function private.graph_neural_replacement_evidence(p_root uuid,p_node text,p_workspace uuid,p_actor uuid)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare root private.route_roots%rowtype; leg private.route_legs%rowtype;
  prior private.durable_jobs%rowtype; media private.neural_media%rowtype;
  grant_row jsonb; definition jsonb; source_snapshot jsonb; evidence jsonb; reservation jsonb;
  capacity jsonb; completion integer;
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
  if exists(select 1 from private.graph_neural_checkpoint_reuse where successor_job=prior.id) then return null; end if;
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
    'reservation_state',leg.media_reservation_state);
end
$body$;

create or replace function public.read_neural_longform_checkpoint(p_id uuid,p_worker uuid,p_fence bigint,
  p_grant_digest text,p_ordinal integer default null)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare context jsonb; manifest jsonb; chunk jsonb; parts jsonb:='[]'::jsonb; attempts jsonb;
  completed private.neural_media_chunk_attempts%rowtype; selected jsonb;
begin
  context:=private.neural_longform_context(p_id,p_worker,p_fence,p_grant_digest);
  manifest:=context#>'{graph_media_authorization,execution_contract,manifest}';
  if p_ordinal is not null and p_ordinal not between 1 and (manifest->>'chunk_count')::integer then
    raise exception 'Invalid chunk selection' using errcode='22023'; end if;
  for chunk in select value from jsonb_array_elements(manifest->'chunks') loop
    select coalesce(jsonb_agg(private.longform_attempt_view(a) order by a.attempt),'[]'::jsonb)
      into attempts from private.neural_media_chunk_attempts a where a.job_id=p_id and a.ordinal=(chunk->>'ordinal')::integer;
    select * into completed from private.effective_neural_checkpoint(p_id,(chunk->>'ordinal')::integer);
    if completed.id is not null and completed.job_id<>p_id then
      select jsonb_agg(private.longform_attempt_view(a) order by a.attempt) into attempts
      from private.neural_media_chunk_attempts a where a.job_id=completed.job_id and a.ordinal=completed.ordinal;
    end if;
    parts:=parts||jsonb_build_array(chunk||jsonb_build_object('attempts',attempts,'complete',completed.id is not null));
    if completed.id is not null and p_ordinal=completed.ordinal then
      selected:=jsonb_build_object('ordinal',completed.ordinal,'id',completed.id,'fence',completed.fence,
        'sha256',completed.sha256,'bytes',octet_length(completed.artifact),
        'data',replace(encode(completed.artifact,'base64'),E'\n',''));
    end if;
  end loop;
  return jsonb_build_object('schema','thinkframe.neural-longform-checkpoint.v1','workspace_id',context->'workspace_id',
    'actor_id',context->'actor_id','id',p_id,'grant_digest',p_grant_digest,'contract_digest',context->>'contract_digest',
    'parts',parts,'selected',selected);
end
$body$;

create or replace function public.begin_neural_longform_chunk(p_id uuid,p_worker uuid,p_fence bigint,
  p_grant_digest text,p_ordinal integer,p_input_sha256 text)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare context jsonb; chunk jsonb; contract jsonb; prior private.neural_media_chunk_attempts%rowtype; next_attempt integer;
begin
  context:=private.neural_longform_context(p_id,p_worker,p_fence,p_grant_digest);
  contract:=context#>'{graph_media_authorization,execution_contract}';
  chunk:=context#>'{graph_media_authorization,execution_contract,manifest,chunks}'->(p_ordinal-1);
  if p_ordinal is null or chunk is null or chunk->'ordinal' is distinct from to_jsonb(p_ordinal)
    or chunk->>'input_sha256' is distinct from p_input_sha256 then
    raise exception 'Exact chunk source digest required' using errcode='42501'; end if;
  if exists(select 1 from private.graph_neural_checkpoint_reuse where successor_job=p_id and ordinal=p_ordinal) then
    select * into prior from private.effective_neural_checkpoint(p_id,p_ordinal);
    if prior.id is null then raise exception 'Reviewed checkpoint no longer retained' using errcode='42501'; end if;
    return private.longform_attempt_view(prior)||jsonb_build_object('ordinal',p_ordinal);
  end if;
  select * into prior from private.neural_media_chunk_attempts where job_id=p_id and ordinal=p_ordinal
    order by attempt desc limit 1 for update;
  if prior.state='published' then return private.longform_attempt_view(prior)||jsonb_build_object('ordinal',p_ordinal); end if;
  -- A prior unresolved invocation is not permission to send again, even
  -- when the caller still owns the same worker fence. A replacement requires
  -- independent release evidence; an expired lease does not establish it.
  if prior.id is not null and prior.process_released_at is null then
    return jsonb_build_object('ordinal',p_ordinal,'state','exhausted'); end if;
  if not private.entitlement_dispatch_allowed(p_id,p_worker,p_fence) then
    raise exception 'Workspace long-form chunk entitlement unavailable' using errcode='42501'; end if;
  next_attempt:=coalesce(prior.attempt,0)+1;
  if next_attempt>2 then return jsonb_build_object('ordinal',p_ordinal,'state','exhausted'); end if;
  if prior.state='started' then
    update private.neural_media_chunk_attempts set state='interrupted',finished_at=clock_timestamp()
      where id=prior.id and state='started';
  end if;
  update private.neural_media_longform set wall_seconds_admitted=wall_seconds_admitted+230,
    cpu_seconds_admitted=cpu_seconds_admitted+440 where id=p_id
    and wall_seconds_admitted+230<=(contract->>'wall_seconds')::integer
    and cpu_seconds_admitted+440<=(contract->>'cpu_seconds')::integer;
  if not found then raise exception 'Long-form aggregate processing ceiling exhausted' using errcode='42501'; end if;
  insert into private.neural_media_chunk_attempts(job_id,ordinal,attempt,fence,worker_id,input_sha256)
    values(p_id,p_ordinal,next_attempt,p_fence,p_worker,p_input_sha256) returning * into prior;
  return private.longform_attempt_view(prior)||jsonb_build_object('ordinal',p_ordinal);
end
$body$;

create or replace function public.read_neural_longform_progress(p_workspace uuid,p_id uuid,p_chunk integer default null)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare actor uuid:=auth.uid(); job private.durable_jobs%rowtype; media private.neural_media%rowtype;
  saved private.neural_media_longform%rowtype; leg private.route_legs%rowtype; decision private.route_decisions%rowtype;
  manifest jsonb; chunk jsonb; attempts jsonb; chunks jsonb:='[]'::jsonb; selected jsonb;
  completed integer:=0; current_source boolean; state text; chunk_index integer;
  latest private.neural_media_chunk_attempts%rowtype; receipt private.neural_media_chunk_attempts%rowtype;
begin
  if actor is null or p_workspace is null or p_id is null
    or not private.job_actor_allowed(p_workspace,actor)
    or p_chunk is not null and p_chunk not between 1 and 6 then
    raise exception 'Forbidden long-form progress request' using errcode='42501'; end if;
  select * into job from private.durable_jobs where id=p_id and workspace_id=p_workspace
    and actor_id=actor and kind='neural_media' for share;
  if not found then raise exception 'Private long-form job unavailable' using errcode='42501'; end if;
  select * into media from private.neural_media where id=p_id and expires_at>clock_timestamp() for share;
  if not found or media.prompt<>'captions-long' or media.source is null then
    raise exception 'Private long-form source unavailable' using errcode='42501'; end if;
  select * into saved from private.neural_media_longform where id=p_id;
  select * into leg from private.route_legs where id=p_id and root_id=saved.root_id;
  select * into decision from private.route_decisions where id=p_id;
  if saved.id is null or leg.id is null or leg.graph_node is null or decision.id is null
    or decision.graph_authorization_digest is distinct from saved.grant_digest
    or decision.graph_operation_review->>'graph_digest' is null then
    raise exception 'Long-form graph receipt unavailable' using errcode='42501'; end if;
  manifest:=saved.contract->'manifest';
  current_source:=exists(select 1 from private.vision_sources(p_workspace,actor) source where source=media.source);
  if current_source then
    perform 1 from storage.objects o where o.bucket_id='thinkframe-media'
      and o.id=(media.source->>'object')::uuid and o.version=media.source->>'version'
      and o.name=media.source->>'path' and o.owner_id=actor::text for share;
    current_source:=found;
  end if;
  if p_chunk is not null and not current_source then
    raise exception 'Partial export source unavailable' using errcode='42501'; end if;
  if p_chunk is not null and p_chunk>(manifest->>'chunk_count')::integer then
    raise exception 'Unknown source interval' using errcode='22023'; end if;
  for chunk in select value from jsonb_array_elements(manifest->'chunks') loop
    chunk_index:=(chunk->>'ordinal')::integer;
    select coalesce(jsonb_agg(private.longform_attempt_view(a) order by a.attempt),'[]'::jsonb)
      into attempts from private.neural_media_chunk_attempts a where a.job_id=p_id and a.ordinal=chunk_index;
    select * into latest from private.neural_media_chunk_attempts a where a.job_id=p_id and a.ordinal=chunk_index
      order by a.attempt desc limit 1;
    select * into receipt from private.effective_neural_checkpoint(p_id,chunk_index,false);
    if current_source and receipt.id is not null and receipt.job_id<>p_id then
      select jsonb_agg(private.longform_attempt_view(a) order by a.attempt) into attempts
        from private.neural_media_chunk_attempts a where a.job_id=receipt.job_id and a.ordinal=receipt.ordinal;
    elsif receipt.job_id<>p_id then
      receipt:=null;
    end if;
    if receipt.id is not null then
      state:='completed'; completed:=completed+1;
    elsif latest.state='started' and job.state='running' and latest.fence=job.fence
      and latest.worker_id=job.worker_id and job.lease_until>clock_timestamp() then state:='running';
    elsif jsonb_array_length(attempts)=2 then state:='exhausted';
    elsif latest.id is not null then state:='interrupted';
    else state:='pending'; end if;
    chunks:=chunks||jsonb_build_array(jsonb_build_object('ordinal',chunk_index,
      'start_sample',chunk->'start_sample','end_sample',chunk->'end_sample','input_sha256',chunk->'input_sha256',
      'state',state,'attempts',attempts));
    if p_chunk=chunk_index then
      if receipt.id is null or receipt.sha256 is distinct from encode(sha256(receipt.artifact),'hex') then
        raise exception 'Partial checkpoint unavailable' using errcode='42501'; end if;
      selected:=jsonb_build_object('ordinal',chunk_index,
        'format',case media.route->>'family' when 'speech-caption-srt' then 'srt' else 'vtt' end,
        'sha256',receipt.sha256,'bytes',octet_length(receipt.artifact),
        'data',replace(encode(receipt.artifact,'base64'),E'\n',''));
    end if;
  end loop;
  if job.state='succeeded' and not exists(
    select 1 from private.graph_neural_checkpoint_reuse where successor_job=p_id)
    and completed<>(manifest->>'chunk_count')::integer then
    raise exception 'Incomplete parent publication receipt' using errcode='23505'; end if;
  return jsonb_build_object('workspace_id',p_workspace,'actor_id',actor,'job_id',p_id,
    'root_id',saved.root_id,'graph_node',leg.graph_node,'graph_digest',decision.graph_operation_review->>'graph_digest',
    'source_token',media.source->>'token','source_sha256',manifest->>'source_sha256','source_current',current_source,
    'state',job.state,'origin','generated','timing','ctc_source_sample_offsets',
    'sample_rate',manifest->'sample_rate','frame_count',manifest->'frame_count','duration_ms',manifest->'duration_ms',
    'chunk_count',manifest->'chunk_count','completed_count',completed,'expires_at',media.expires_at,
    'chunks',chunks,'selected',selected,'export',null);
end
$body$;

create or replace function private.publish_neural_before_video(p_id uuid,p_worker uuid,p_fence bigint,p_route jsonb,
  p_bytes text,p_sha text,p_input text,p_caption_input text,p_execution_contract jsonb)
returns text language plpgsql security definer set search_path='' as $body$
declare root uuid; context jsonb; authorization jsonb; manifest jsonb; chunk jsonb;
  receipt private.neural_media_chunk_attempts%rowtype; document jsonb; cue jsonb; cues jsonb:='[]'::jsonb;
  format text; language text; mixed_language boolean:=false; first_language boolean:=true;
  offset_ms integer; span_ms integer; cue_index integer:=0; rate integer; content bytea; result text;
begin
  if not exists(select 1 from private.neural_media_longform where id=p_id) then
    return private.publish_neural_before_longform(p_id,p_worker,p_fence,p_route,p_bytes,p_sha,p_input,p_caption_input,p_execution_contract);
  end if;
  if auth.role() is distinct from 'service_role' then raise exception 'Service role required' using errcode='42501'; end if;
  select root_id into root from private.neural_media_longform where id=p_id;
  perform 1 from private.route_roots where root_id=root for update;
  context:=public.neural_context(p_id,p_worker,p_fence);
  if context is null then return 'LOST'; end if;
  authorization:=context->'graph_media_authorization';
  if context->'route' is distinct from p_route or p_caption_input is not null
    or authorization->>'request_id' is distinct from p_id::text
    or authorization->>'source_sha256' is distinct from p_input
    or authorization->'execution_contract' is distinct from p_execution_contract
    or p_execution_contract->>'schema' is distinct from 'thinkframe.neural-longform-execution.v1'
    or p_bytes is null or length(p_bytes)>21848 or coalesce(p_sha,'') !~ '^[a-f0-9]{64}$' then
    raise exception 'Exact long-form publication contract required' using errcode='42501'; end if;
  manifest:=p_execution_contract->'manifest'; rate:=(manifest->>'sample_rate')::integer;
  format:=case p_route->>'family' when 'speech-caption-srt' then 'srt' else 'vtt' end;
  for chunk in select value from jsonb_array_elements(manifest->'chunks') loop
    select * into receipt from private.effective_neural_checkpoint(p_id,(chunk->>'ordinal')::integer);
    if not found or receipt.input_sha256 is distinct from chunk->>'input_sha256'
      or receipt.process_released_at is null or receipt.sha256 is distinct from encode(sha256(receipt.artifact),'hex') then
      raise exception 'Every source interval requires an authenticated checkpoint' using errcode='42501'; end if;
    document:=private.generated_caption_document(receipt.artifact,format);
    if first_language then language:=document->>'language'; first_language:=false;
    elsif language is distinct from document->>'language' then mixed_language:=true; end if;
    offset_ms:=(chunk->>'start_sample')::bigint*1000/rate;
    span_ms:=((chunk->>'end_sample')::bigint-(chunk->>'start_sample')::bigint)*1000/rate;
    for cue in select value from jsonb_array_elements(document->'cues') loop
      cue_index:=cue_index+1;
      if cue_index>128 or (cue->>'end_ms')::integer>span_ms then
        raise exception 'Bounded aggregation cannot discard or extend source evidence' using errcode='22023'; end if;
      cues:=cues||jsonb_build_array(jsonb_build_object('ordinal',cue_index,
        'start_ms',(cue->>'start_ms')::integer+offset_ms,'end_ms',(cue->>'end_ms')::integer+offset_ms,
        'text',cue->>'text'));
    end loop;
  end loop;
  if mixed_language then language:=null; end if;
  content:=private.caption_bytes(cues,format,language,'generated');
  if content is distinct from decode(p_bytes,'base64') or encode(sha256(content),'hex') is distinct from p_sha then
    raise exception 'Final captions differ from their immutable source checkpoints' using errcode='23505'; end if;
  result:=private.publish_neural_before_exact_media(p_id,p_worker,p_fence,p_route,p_bytes,p_sha,p_input,null);
  if result='SUCCEEDED' then
    perform private.reconcile_longform_media_hold(p_id);
    if not exists(select 1 from private.route_legs where id=p_id and root_id=root
      and media_reservation_state='published' and media_receipt_sha256=p_sha
      and media_output_bytes=octet_length(content) and media_settlement_fence=p_fence
      and media_storage_erased_at is null) then
      raise exception 'Long-form final receipt settlement conflict' using errcode='23505'; end if;
  end if;
  return result;
end
$body$;

create or replace function public.read_neural_video_checkpoint(p_id uuid,p_worker uuid,p_fence bigint,
  p_grant_digest text,p_ordinal integer default null)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare context jsonb; manifest jsonb; chunk jsonb; parts jsonb:='[]'::jsonb; attempts jsonb;
  completed private.neural_media_chunk_attempts%rowtype; selected jsonb;
begin
  context:=private.neural_video_context(p_id,p_worker,p_fence,p_grant_digest);
  manifest:=context#>'{graph_media_authorization,execution_contract,manifest}';
  if p_ordinal is not null and p_ordinal not between 1 and (manifest->>'interval_count')::integer then
    raise exception 'Invalid chunk selection' using errcode='22023'; end if;
  for chunk in select value from jsonb_array_elements(manifest->'chunks') loop
    select coalesce(jsonb_agg(private.longform_attempt_view(a) order by a.attempt),'[]'::jsonb)
      into attempts from private.neural_media_chunk_attempts a where a.job_id=p_id and a.ordinal=(chunk->>'ordinal')::integer;
    select * into completed from private.effective_neural_checkpoint(p_id,(chunk->>'ordinal')::integer);
    if completed.id is not null and completed.job_id<>p_id then
      select jsonb_agg(private.longform_attempt_view(a) order by a.attempt) into attempts
      from private.neural_media_chunk_attempts a where a.job_id=completed.job_id and a.ordinal=completed.ordinal;
    end if;
    parts:=parts||jsonb_build_array(chunk||jsonb_build_object('attempts',attempts,'complete',completed.id is not null));
    if completed.id is not null and p_ordinal=completed.ordinal then
      selected:=jsonb_build_object('ordinal',completed.ordinal,'id',completed.id,'fence',completed.fence,
        'sha256',completed.sha256,'bytes',octet_length(completed.artifact),
        'data',replace(encode(completed.artifact,'base64'),E'\n',''));
    end if;
  end loop;
  return jsonb_build_object('schema','thinkframe.neural-video-checkpoint.v1','workspace_id',context->'workspace_id',
    'actor_id',context->'actor_id','id',p_id,'grant_digest',p_grant_digest,'contract_digest',context->>'contract_digest',
    'parts',parts,'selected',selected);
end
$body$;

create or replace function public.begin_neural_video_interval(p_id uuid,p_worker uuid,p_fence bigint,
  p_grant_digest text,p_ordinal integer,p_input_sha256 text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare context jsonb; part jsonb; contract jsonb; prior private.neural_media_chunk_attempts%rowtype;
begin
  context:=private.neural_video_context(p_id,p_worker,p_fence,p_grant_digest);
  contract:=context#>'{graph_media_authorization,execution_contract}';
  part:=contract#>'{manifest,chunks}'->(p_ordinal-1);
  if p_ordinal is null or part is null or part->'ordinal' is distinct from to_jsonb(p_ordinal)
    or part->>'input_sha256' is distinct from p_input_sha256 then
    raise exception 'Exact video source range required' using errcode='42501'; end if;
  if exists(select 1 from private.graph_neural_checkpoint_reuse where successor_job=p_id and ordinal=p_ordinal) then
    select * into prior from private.effective_neural_checkpoint(p_id,p_ordinal);
    if prior.id is null then raise exception 'Reviewed checkpoint no longer retained' using errcode='42501'; end if;
    return private.longform_attempt_view(prior)||jsonb_build_object('ordinal',p_ordinal);
  end if;
  select * into prior from private.neural_media_chunk_attempts where job_id=p_id and ordinal=p_ordinal
    order by attempt desc limit 1 for update;
  if found then
    -- No repeat dispatch, including an interrupted or unacknowledged attempt.
    return jsonb_build_object('ordinal',p_ordinal,'state',case when prior.state='published' then 'published' else 'exhausted' end);
  end if;
  if not private.entitlement_dispatch_allowed(p_id,p_worker,p_fence) then
    raise exception 'Workspace video interval entitlement unavailable' using errcode='42501'; end if;
  update private.neural_media_longform set wall_seconds_admitted=wall_seconds_admitted+330,
    cpu_seconds_admitted=cpu_seconds_admitted+660 where id=p_id
    and wall_seconds_admitted+330<=(contract->>'wall_seconds')::integer
    and cpu_seconds_admitted+660<=(contract->>'cpu_seconds')::integer;
  if not found then raise exception 'Video aggregate processing ceiling exhausted' using errcode='42501'; end if;
  insert into private.neural_media_chunk_attempts(job_id,ordinal,attempt,fence,worker_id,input_sha256,
      wall_seconds_reserved,cpu_seconds_reserved)
    values(p_id,p_ordinal,1,p_fence,p_worker,p_input_sha256,330,660) returning * into prior;
  return private.longform_attempt_view(prior)||jsonb_build_object('ordinal',p_ordinal);
end $$;

create or replace function public.read_neural_video_progress(p_workspace uuid,p_id uuid,p_interval integer default null)
returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); job private.durable_jobs%rowtype; media private.neural_media%rowtype;
  saved private.neural_media_longform%rowtype; leg private.route_legs%rowtype; decision private.route_decisions%rowtype;
  manifest jsonb; part jsonb; attempts jsonb; intervals jsonb:='[]'::jsonb; selected jsonb; document jsonb; summary jsonb;
  completed integer:=0; visual_frames integer:=0; all_complete boolean:=true; current_source boolean; state text; part_index integer;
  latest private.neural_media_chunk_attempts%rowtype; receipt private.neural_media_chunk_attempts%rowtype;
begin
  if actor is null or p_workspace is null or p_id is null or not private.job_actor_allowed(p_workspace,actor)
    or p_interval is not null and p_interval not between 1 and 6 then
    raise exception 'Forbidden private interval request' using errcode='42501'; end if;
  select * into job from private.durable_jobs where id=p_id and workspace_id=p_workspace
    and actor_id=actor and kind='neural_media' for share;
  if not found then raise exception 'Private video job unavailable' using errcode='42501'; end if;
  select * into media from private.neural_media where id=p_id and expires_at>clock_timestamp() for share;
  if not found or media.prompt<>'video-intervals' or media.source is null or media.route->>'family'<>'video-understanding' then
    raise exception 'Private video source unavailable' using errcode='42501'; end if;
  select * into saved from private.neural_media_longform where id=p_id;
  select * into leg from private.route_legs where id=p_id and root_id=saved.root_id;
  select * into decision from private.route_decisions where id=p_id;
  if saved.id is null or saved.contract->>'schema' is distinct from 'thinkframe.neural-video-intervals.v1'
    or leg.id is null or leg.graph_node is null or decision.id is null
    or decision.graph_authorization_digest is distinct from saved.grant_digest
    or decision.graph_operation_review->>'graph_digest' is null then
    raise exception 'Private video graph receipt unavailable' using errcode='42501'; end if;
  manifest:=saved.contract->'manifest';
  current_source:=exists(select 1 from private.vision_sources(p_workspace,actor) source where source=media.source);
  if current_source then
    perform 1 from storage.objects o where o.bucket_id='thinkframe-media'
      and o.id=(media.source->>'object')::uuid and o.version=media.source->>'version'
      and o.name=media.source->>'path' and o.owner_id=actor::text for share;
    current_source:=found;
  end if;
  if p_interval is not null and not current_source then
    raise exception 'Private interval export source unavailable' using errcode='42501'; end if;
  for part in select value from jsonb_array_elements(manifest->'chunks') loop
    part_index:=(part->>'ordinal')::integer; summary:=null;
    select coalesce(jsonb_agg(private.longform_attempt_view(a) order by a.attempt),'[]'::jsonb)
      into attempts from private.neural_media_chunk_attempts a where a.job_id=p_id and a.ordinal=part_index;
    select * into latest from private.neural_media_chunk_attempts a where a.job_id=p_id and a.ordinal=part_index
      order by a.attempt desc limit 1;
    select * into receipt from private.effective_neural_checkpoint(p_id,part_index,false);
    if current_source and receipt.id is not null and receipt.job_id<>p_id then
      select jsonb_agg(private.longform_attempt_view(a) order by a.attempt) into attempts
        from private.neural_media_chunk_attempts a where a.job_id=receipt.job_id and a.ordinal=receipt.ordinal;
    elsif receipt.job_id<>p_id then
      receipt:=null;
    end if;
    if receipt.id is not null then
      if receipt.attempt<>1 or receipt.process_released_at is null or receipt.sha256 is distinct from encode(sha256(receipt.artifact),'hex') then
        raise exception 'Immutable interval receipt unavailable' using errcode='23505'; end if;
      document:=private.video_interval_document(receipt.artifact,media.route,media.source,part);
      summary:=private.video_interval_summary(document);
      visual_frames:=visual_frames+(summary->>'frame_count')::integer;
      all_complete:=all_complete and (document->>'complete')::boolean;
      state:='completed'; completed:=completed+1;
    elsif latest.state='started' and job.state='running' and latest.fence=job.fence
      and latest.worker_id=job.worker_id and job.lease_until>clock_timestamp() then state:='running';
    elsif latest.id is not null then state:='exhausted';
    else state:='pending'; end if;
    intervals:=intervals||jsonb_build_array(jsonb_build_object('ordinal',part_index,
      'start_ms',part->'start_ms','end_ms',part->'end_ms','state',state,'attempts',attempts,'evidence',summary));
    if p_interval=part_index then
      if receipt.id is null then raise exception 'Private interval checkpoint unavailable' using errcode='42501'; end if;
      selected:=jsonb_build_object('ordinal',part_index,'sha256',receipt.sha256,'bytes',octet_length(receipt.artifact),
        'data',replace(encode(receipt.artifact,'base64'),E'\n',''));
    end if;
  end loop;
  if job.state='succeeded' and (completed<>6 or not all_complete or visual_frames=0) then
    raise exception 'Partial source evidence cannot establish complete parent publication' using errcode='23505'; end if;
  return jsonb_build_object('workspace_id',p_workspace,'actor_id',actor,'job_id',p_id,
    'root_id',saved.root_id,'graph_node',leg.graph_node,'graph_digest',decision.graph_operation_review->>'graph_digest',
    'source_token',media.source->>'token','source_sha256',manifest->>'source_sha256','source_current',current_source,
    'state',job.state,'coverage','bounded_source_pts_window','understanding','sampled_frames_with_ctc_audio',
    'full_source_duration_known',false,'continuous_comprehension',false,
    'window_start_ms',0,'window_end_ms',120000,'interval_ms',20000,'interval_count',6,
    'completed_count',completed,'expires_at',media.expires_at,'intervals',intervals,'selected',selected,'export',null);
end $$;

create or replace function private.publish_neural_before_streaming(p_id uuid,p_worker uuid,p_fence bigint,p_route jsonb,
  p_bytes text,p_sha text,p_input text,p_caption_input text,p_execution_contract jsonb)
returns text language plpgsql security definer set search_path='' as $$
declare root uuid; context jsonb; authorization jsonb; part jsonb; intervals jsonb:='[]'::jsonb;
  receipt private.neural_media_chunk_attempts%rowtype; document jsonb; aggregate jsonb; visual_frames integer:=0;
  frame_excerpt text; audio_excerpt text; content bytea; result text;
begin
  if not exists(select 1 from private.neural_media_longform where id=p_id
      and contract->>'schema'='thinkframe.neural-video-intervals.v1') then
    return private.publish_neural_before_video(p_id,p_worker,p_fence,p_route,p_bytes,p_sha,p_input,p_caption_input,p_execution_contract);
  end if;
  if auth.role() is distinct from 'service_role' then raise exception 'Service role required' using errcode='42501'; end if;
  select root_id into root from private.neural_media_longform where id=p_id;
  perform 1 from private.route_roots where root_id=root for update;
  context:=public.neural_context(p_id,p_worker,p_fence);
  if context is null then return 'LOST'; end if;
  authorization:=context->'graph_media_authorization';
  if context->'route' is distinct from p_route or p_caption_input is not null
    or authorization->>'request_id' is distinct from p_id::text
    or authorization->>'source_sha256' is distinct from p_input
    or authorization->'execution_contract' is distinct from p_execution_contract
    or p_execution_contract->>'schema' is distinct from 'thinkframe.neural-video-intervals.v1'
    or p_bytes is null or length(p_bytes)>10924 or coalesce(p_sha,'') !~ '^[a-f0-9]{64}$' then
    raise exception 'Exact aggregate interval publication contract required' using errcode='42501'; end if;
  for part in select value from jsonb_array_elements(p_execution_contract#>'{manifest,chunks}') loop
    select * into receipt from private.effective_neural_checkpoint(p_id,(part->>'ordinal')::integer);
    if not found or receipt.input_sha256 is distinct from part->>'input_sha256'
      or receipt.process_released_at is null or receipt.sha256 is distinct from encode(sha256(receipt.artifact),'hex') then
      raise exception 'Every reviewed interval needs an authenticated checkpoint' using errcode='42501'; end if;
    document:=private.video_interval_document(receipt.artifact,p_route,context->'source',part);
    if document->'complete' is distinct from 'true'::jsonb then
      raise exception 'Incomplete interval evidence cannot produce parent success' using errcode='42501'; end if;
    visual_frames:=visual_frames+jsonb_array_length(document->'frames');
    frame_excerpt:=document#>>'{frames,0,answer}'; audio_excerpt:=document#>>'{audio,cues,0,text}';
    intervals:=intervals||jsonb_build_array(jsonb_build_object('ordinal',part->'ordinal',
      'checkpoint_sha256',receipt.sha256,'evidence',private.video_interval_summary(document),
      'frame_excerpt',left(frame_excerpt,80),'frame_excerpt_limited',coalesce(length(frame_excerpt)>80,false),
      'audio_excerpt',left(audio_excerpt,80),'audio_excerpt_limited',coalesce(length(audio_excerpt)>80,false)));
  end loop;
  if jsonb_array_length(intervals)<>6 or visual_frames=0 then
    raise exception 'Bounded aggregate requires actual released visual evidence' using errcode='42501'; end if;
  aggregate:=jsonb_build_object('schema','thinkframe.video-window-evidence.v1',
    'source_token',context#>>'{source,token}','source_sha256',p_input,
    'model_digest',p_route->'digest','speech_digest',p_route->'speech_digest','device',p_route->'device',
    'coverage','bounded_source_pts_window','continuous_comprehension',false,'full_source_duration_known',false,
    'window_start_ms',0,'window_end_ms',120000,'interval_count',6,'intervals',intervals);
  content:=convert_to('Source '||(context#>>'{source,token}')||E'\nSHA-256 '||p_input||E'\n'||
    private.graph_media_canonical_json(aggregate),'UTF8');
  if octet_length(content)>8192 or content is distinct from decode(p_bytes,'base64')
    or encode(sha256(content),'hex') is distinct from p_sha then
    raise exception 'Final evidence differs from its immutable interval checkpoints' using errcode='23505'; end if;
  result:=private.publish_neural_before_exact_media(p_id,p_worker,p_fence,p_route,p_bytes,p_sha,p_input,null);
  if result='SUCCEEDED' then
    perform private.reconcile_longform_media_hold(p_id);
    if not exists(select 1 from private.route_legs where id=p_id and root_id=root
      and media_reservation_state='published' and media_receipt_sha256=p_sha
      and media_output_bytes=octet_length(content) and media_settlement_fence=p_fence
      and media_storage_erased_at is null) then
      raise exception 'Video aggregate settlement conflict' using errcode='23505'; end if;
  end if;
  return result;
end $$;

create or replace function public.read_neural_streaming_checkpoint(p_id uuid,p_worker uuid,p_fence bigint,
  p_grant_digest text,p_ordinal integer default null)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare context jsonb; manifest jsonb; chunk jsonb; parts jsonb:='[]'::jsonb; attempts jsonb;
  completed private.neural_media_chunk_attempts%rowtype; selected jsonb;
begin
  context:=private.neural_streaming_context(p_id,p_worker,p_fence,p_grant_digest);
  manifest:=context#>'{graph_media_authorization,execution_contract,manifest}';
  if p_ordinal is not null and p_ordinal not between 1 and (manifest->>'chunk_count')::integer then
    raise exception 'Invalid chunk selection' using errcode='22023'; end if;
  for chunk in select value from jsonb_array_elements(manifest->'chunks') loop
    select coalesce(jsonb_agg(private.longform_attempt_view(a) order by a.attempt),'[]'::jsonb)
      into attempts from private.neural_media_chunk_attempts a where a.job_id=p_id and a.ordinal=(chunk->>'ordinal')::integer;
    select * into completed from private.effective_neural_checkpoint(p_id,(chunk->>'ordinal')::integer);
    if completed.id is not null and completed.job_id<>p_id then
      select jsonb_agg(private.longform_attempt_view(a) order by a.attempt) into attempts
      from private.neural_media_chunk_attempts a where a.job_id=completed.job_id and a.ordinal=completed.ordinal;
    end if;
    parts:=parts||jsonb_build_array(chunk||jsonb_build_object('attempts',attempts,'complete',completed.id is not null));
    if completed.id is not null and p_ordinal=completed.ordinal then
      selected:=jsonb_build_object('ordinal',completed.ordinal,'id',completed.id,'fence',completed.fence,
        'sha256',completed.sha256,'bytes',octet_length(completed.artifact),
        'data',replace(encode(completed.artifact,'base64'),E'\n',''));
    end if;
  end loop;
  return jsonb_build_object('schema','thinkframe.neural-streaming-checkpoint.v2','workspace_id',context->'workspace_id',
    'actor_id',context->'actor_id','id',p_id,'grant_digest',p_grant_digest,'contract_digest',context->>'contract_digest',
    'parts',parts,'selected',selected);
end
$body$;

create or replace function public.begin_neural_streaming_chunk(p_id uuid,p_worker uuid,p_fence bigint,
  p_grant_digest text,p_ordinal integer,p_input_sha256 text)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare context jsonb; chunk jsonb; contract jsonb; prior private.neural_media_chunk_attempts%rowtype; next_attempt integer;
begin
  context:=private.neural_streaming_context(p_id,p_worker,p_fence,p_grant_digest);
  contract:=context#>'{graph_media_authorization,execution_contract}';
  chunk:=context#>'{graph_media_authorization,execution_contract,manifest,chunks}'->(p_ordinal-1);
  if p_ordinal is null or chunk is null or chunk->'ordinal' is distinct from to_jsonb(p_ordinal)
    or chunk->>'input_sha256' is distinct from p_input_sha256 then
    raise exception 'Exact chunk source digest required' using errcode='42501'; end if;
  if exists(select 1 from private.graph_neural_checkpoint_reuse where successor_job=p_id and ordinal=p_ordinal) then
    select * into prior from private.effective_neural_checkpoint(p_id,p_ordinal);
    if prior.id is null then raise exception 'Reviewed checkpoint no longer retained' using errcode='42501'; end if;
    return private.longform_attempt_view(prior)||jsonb_build_object('ordinal',p_ordinal);
  end if;
  select * into prior from private.neural_media_chunk_attempts where job_id=p_id and ordinal=p_ordinal
    order by attempt desc limit 1 for update;
  if prior.state='published' then return private.longform_attempt_view(prior)||jsonb_build_object('ordinal',p_ordinal); end if;
  -- An existing invocation is never dispatched again, even on the same fence.
  if prior.id is not null then return jsonb_build_object('ordinal',p_ordinal,'state','exhausted'); end if;
  if not private.entitlement_dispatch_allowed(p_id,p_worker,p_fence) then
    raise exception 'Workspace streaming PCM chunk entitlement unavailable' using errcode='42501'; end if;
  if not exists(select 1 from private.durable_jobs where id=p_id
      and deadline>=clock_timestamp()+interval '100 seconds') then
    raise exception 'Streaming range completion window unavailable' using errcode='42501'; end if;
  next_attempt:=coalesce(prior.attempt,0)+1;
  if next_attempt>1 then return jsonb_build_object('ordinal',p_ordinal,'state','exhausted'); end if;
  if prior.state='started' then
    update private.neural_media_chunk_attempts set state='interrupted',finished_at=clock_timestamp()
      where id=prior.id and state='started';
  end if;
  update private.neural_media_longform set wall_seconds_admitted=wall_seconds_admitted+100,
    cpu_seconds_admitted=cpu_seconds_admitted+180 where id=p_id
    and wall_seconds_admitted+100<=(contract->>'wall_seconds')::integer
    and cpu_seconds_admitted+180<=(contract->>'cpu_seconds')::integer;
  if not found then raise exception 'Streaming PCM aggregate processing ceiling exhausted' using errcode='42501'; end if;
  insert into private.neural_media_chunk_attempts(job_id,ordinal,attempt,fence,worker_id,input_sha256,wall_seconds_reserved,cpu_seconds_reserved)
    values(p_id,p_ordinal,next_attempt,p_fence,p_worker,p_input_sha256,100,180) returning * into prior;
  return private.longform_attempt_view(prior)||jsonb_build_object('ordinal',p_ordinal);
end
$body$;

create or replace function public.read_neural_streaming_progress(p_workspace uuid,p_id uuid,p_chunk integer default null)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare actor uuid:=auth.uid(); job private.durable_jobs%rowtype; media private.neural_media%rowtype;
  saved private.neural_media_longform%rowtype; leg private.route_legs%rowtype; decision private.route_decisions%rowtype;
  manifest jsonb; chunk jsonb; attempts jsonb; chunks jsonb:='[]'::jsonb; selected jsonb;
  completed integer:=0; current_source boolean; state text; chunk_index integer;
  latest private.neural_media_chunk_attempts%rowtype; receipt private.neural_media_chunk_attempts%rowtype;
begin
  if actor is null or p_workspace is null or p_id is null
    or not private.job_actor_allowed(p_workspace,actor)
    or p_chunk is not null and p_chunk not between 1 and 30 then
    raise exception 'Forbidden streaming PCM progress request' using errcode='42501'; end if;
  select * into job from private.durable_jobs where id=p_id and workspace_id=p_workspace
    and actor_id=actor and kind='neural_media' for share;
  if not found then raise exception 'Private streaming PCM job unavailable' using errcode='42501'; end if;
  select * into media from private.neural_media where id=p_id and expires_at>clock_timestamp() for share;
  if not found or media.prompt<>'captions-stream' or media.source is null then
    raise exception 'Private streaming PCM source unavailable' using errcode='42501'; end if;
  select * into saved from private.neural_media_longform where id=p_id;
  select * into leg from private.route_legs where id=p_id and root_id=saved.root_id;
  select * into decision from private.route_decisions where id=p_id;
  if saved.id is null or saved.contract->>'schema' is distinct from 'thinkframe.neural-pcm-streaming.v2' or leg.id is null or leg.graph_node is null or decision.id is null
    or decision.graph_authorization_digest is distinct from saved.grant_digest
    or decision.graph_operation_review->>'graph_digest' is null then
    raise exception 'Streaming PCM graph receipt unavailable' using errcode='42501'; end if;
  manifest:=saved.contract->'manifest';
  current_source:=exists(select 1 from private.streaming_pcm_sources(p_workspace,actor) source where source=media.source);
  if current_source then
    perform 1 from storage.objects o where o.bucket_id='thinkframe-media'
      and o.id=(media.source->>'object')::uuid and o.version=media.source->>'version'
      and o.name=media.source->>'path' and o.owner_id=actor::text for share;
    current_source:=found;
  end if;
  if p_chunk is not null and not current_source then
    raise exception 'Partial export source unavailable' using errcode='42501'; end if;
  if p_chunk is not null and p_chunk>(manifest->>'chunk_count')::integer then
    raise exception 'Unknown source interval' using errcode='22023'; end if;
  for chunk in select value from jsonb_array_elements(manifest->'chunks') loop
    chunk_index:=(chunk->>'ordinal')::integer;
    select coalesce(jsonb_agg(private.longform_attempt_view(a) order by a.attempt),'[]'::jsonb)
      into attempts from private.neural_media_chunk_attempts a where a.job_id=p_id and a.ordinal=chunk_index;
    select * into latest from private.neural_media_chunk_attempts a where a.job_id=p_id and a.ordinal=chunk_index
      order by a.attempt desc limit 1;
    select * into receipt from private.effective_neural_checkpoint(p_id,chunk_index,false);
    if current_source and receipt.id is not null and receipt.job_id<>p_id then
      select jsonb_agg(private.longform_attempt_view(a) order by a.attempt) into attempts
        from private.neural_media_chunk_attempts a where a.job_id=receipt.job_id and a.ordinal=receipt.ordinal;
    elsif receipt.job_id<>p_id then
      receipt:=null;
    end if;
    if receipt.id is not null then
      state:='completed'; completed:=completed+1;
    elsif latest.state='started' and job.state='running' and latest.fence=job.fence
      and latest.worker_id=job.worker_id and job.lease_until>clock_timestamp() then state:='running';
    elsif jsonb_array_length(attempts)=1 then state:='exhausted';
    elsif latest.id is not null then state:='interrupted';
    else state:='pending'; end if;
    chunks:=chunks||jsonb_build_array(jsonb_build_object('ordinal',chunk_index,
      'start_sample',chunk->'start_sample','end_sample',chunk->'end_sample','input_sha256',chunk->'input_sha256',
      'input_bytes',chunk->'input_bytes',
      'state',state,'attempts',attempts));
    if p_chunk=chunk_index then
      if receipt.id is null or receipt.sha256 is distinct from encode(sha256(receipt.artifact),'hex') then
        raise exception 'Partial checkpoint unavailable' using errcode='42501'; end if;
      selected:=jsonb_build_object('ordinal',chunk_index,
        'format',case media.route->>'family' when 'speech-caption-srt' then 'srt' else 'vtt' end,
        'sha256',receipt.sha256,'bytes',octet_length(receipt.artifact),
        'data',replace(encode(receipt.artifact,'base64'),E'\n',''));
    end if;
  end loop;
  if job.state='succeeded' and not exists(
    select 1 from private.graph_neural_checkpoint_reuse where successor_job=p_id)
    and completed<>(manifest->>'chunk_count')::integer then
    raise exception 'Incomplete parent publication receipt' using errcode='23505'; end if;
  return jsonb_build_object('schema','thinkframe.streaming-captions.v2','workspace_id',p_workspace,'actor_id',actor,'job_id',p_id,
    'root_id',saved.root_id,'grant_digest',saved.grant_digest,'graph_node',leg.graph_node,'graph_digest',decision.graph_operation_review->>'graph_digest',
    'source_token',media.source->>'token','source_sha256',manifest->>'source_sha256','source_current',current_source,
    'state',job.state,'origin','generated','timing','ctc_source_sample_offsets',
    'source_bytes',manifest->'source_bytes','channels',manifest->'channels','sample_width',manifest->'sample_width',
    'completion_seconds',saved.contract->'completion_seconds','deadline',job.deadline,
    'sample_rate',manifest->'sample_rate','frame_count',manifest->'frame_count','duration_ms',manifest->'duration_ms',
    'chunk_count',manifest->'chunk_count','completed_count',completed,'expires_at',media.expires_at,
    'chunks',chunks,'selected',selected,'export',null);
end
$body$;

create or replace function public.publish_neural(p_id uuid,p_worker uuid,p_fence bigint,p_route jsonb,
  p_bytes text,p_sha text,p_input text,p_caption_input text,p_execution_contract jsonb)
returns text language plpgsql security definer set search_path='' as $body$
declare root uuid; context jsonb; authorization jsonb; manifest jsonb; chunk jsonb;
  receipt private.neural_media_chunk_attempts%rowtype; document jsonb; cue jsonb; cues jsonb:='[]'::jsonb;
  format text; language text; mixed_language boolean:=false; first_language boolean:=true;
  offset_ms integer; span_ms integer; cue_index integer:=0; rate integer; content bytea; result text;
begin
  if not exists(select 1 from private.neural_media_longform where id=p_id
      and contract->>'schema'='thinkframe.neural-pcm-streaming.v2') then
    return private.publish_neural_before_streaming(p_id,p_worker,p_fence,p_route,p_bytes,p_sha,p_input,p_caption_input,p_execution_contract);
  end if;
  if auth.role() is distinct from 'service_role' then raise exception 'Service role required' using errcode='42501'; end if;
  select root_id into root from private.neural_media_longform where id=p_id;
  perform 1 from private.route_roots where root_id=root for update;
  context:=public.neural_context(p_id,p_worker,p_fence);
  if context is null then return 'LOST'; end if;
  authorization:=context->'graph_media_authorization';
  if context->'route' is distinct from p_route or p_caption_input is not null
    or authorization->>'request_id' is distinct from p_id::text
    or authorization->>'source_sha256' is distinct from p_input
    or authorization->'execution_contract' is distinct from p_execution_contract
    or p_execution_contract->>'schema' is distinct from 'thinkframe.neural-pcm-streaming.v2'
    or p_bytes is null or length(p_bytes)>349528 or coalesce(p_sha,'') !~ '^[a-f0-9]{64}$' then
    raise exception 'Exact streaming PCM publication contract required' using errcode='42501'; end if;
  manifest:=p_execution_contract->'manifest'; rate:=(manifest->>'sample_rate')::integer;
  format:=case p_route->>'family' when 'speech-caption-srt' then 'srt' else 'vtt' end;
  for chunk in select value from jsonb_array_elements(manifest->'chunks') loop
    select * into receipt from private.effective_neural_checkpoint(p_id,(chunk->>'ordinal')::integer);
    if not found or receipt.input_sha256 is distinct from chunk->>'input_sha256'
      or receipt.process_released_at is null or receipt.sha256 is distinct from encode(sha256(receipt.artifact),'hex') then
      raise exception 'Every source interval requires an authenticated checkpoint' using errcode='42501'; end if;
    document:=private.generated_caption_document(receipt.artifact,format);
    if first_language then language:=document->>'language'; first_language:=false;
    elsif language is distinct from document->>'language' then mixed_language:=true; end if;
    offset_ms:=(chunk->>'start_sample')::bigint*1000/rate;
    span_ms:=((chunk->>'end_sample')::bigint-(chunk->>'start_sample')::bigint)*1000/rate;
    for cue in select value from jsonb_array_elements(document->'cues') loop
      cue_index:=cue_index+1;
      if cue_index>2048 or (cue->>'end_ms')::integer>span_ms then
        raise exception 'Bounded aggregation cannot discard or extend source evidence' using errcode='22023'; end if;
      cues:=cues||jsonb_build_array(jsonb_build_object('ordinal',cue_index,
        'start_ms',(cue->>'start_ms')::integer+offset_ms,'end_ms',(cue->>'end_ms')::integer+offset_ms,
        'text',cue->>'text'));
    end loop;
  end loop;
  if mixed_language then language:=null; end if;
  content:=private.caption_bytes(cues,format,language,'generated',private.caption_limits(p_id));
  if content is distinct from decode(p_bytes,'base64') or encode(sha256(content),'hex') is distinct from p_sha then
    raise exception 'Final captions differ from their immutable source checkpoints' using errcode='23505'; end if;
  perform 1 from storage.objects o where o.bucket_id='thinkframe-media'
    and o.id=(context#>>'{source,object}')::uuid and o.version=context#>>'{source,version}'
    and o.name=context#>>'{source,path}' and o.owner_id=context->>'actor_id' for share;
  if not found then return 'LOST'; end if;
  -- Reuse the same durable terminal receipt and private artifact publication.
  -- No caller can reach this branch through the legacy eight-argument RPC.
  result:=private.finish_durable_job_impl(p_id,p_worker,p_fence,'succeeded',
    jsonb_build_object('bytes',octet_length(content),'sha256',p_sha,
      'mime',case format when 'srt' then 'application/x-subrip' else 'text/vtt' end,
      'model_digest',p_route->>'digest','seed',context->'seed','revision',p_route->>'revision','device',p_route->>'device'),null);
  if result='SUCCEEDED' then
    update private.neural_media set artifact=content,source_sha256=p_input,caption_sha256=null
      where id=p_id and artifact is null and source=context->'source' and caption_source is null;
    if not found then raise exception 'Streaming caption publication conflict' using errcode='23505'; end if;
  end if;
  if result='SUCCEEDED' then
    perform private.reconcile_longform_media_hold(p_id);
    if not exists(select 1 from private.route_legs where id=p_id and root_id=root
      and media_reservation_state='published' and media_receipt_sha256=p_sha
      and media_output_bytes=octet_length(content) and media_settlement_fence=p_fence
      and media_storage_erased_at is null) then
      raise exception 'Streaming PCM final receipt settlement conflict' using errcode='23505'; end if;
  end if;
  return result;
end
$body$;

commit;
