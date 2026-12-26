-- Unit 118. Keep the original execution revision distinct from the current
-- reviewed revision, and make the fresh authorization binding durable.
begin;
alter table private.graph_neural_successor_attempts add column execution_binding jsonb
  check (execution_binding is null or jsonb_typeof(execution_binding)='object');
create index neural_supervisor_job_binding on private.neural_supervisor_releases ((binding->>'job_id'));

create function private.graph_neural_successor_reuses_checkpoints(lineage jsonb) returns boolean
language sql immutable set search_path='' as $body$
  select exists(select 1 from jsonb_array_elements(coalesce(lineage->'dispatches','[]'::jsonb)) item
      where item->>'checkpoint_state'='published')
    or jsonb_array_length(coalesce(lineage->'inherited_checkpoints','[]'::jsonb))>0
$body$;
revoke all on function private.graph_neural_successor_reuses_checkpoints(jsonb)
  from public,anon,authenticated,service_role;

create or replace function private.graph_neural_replacement_evidence(p_root uuid,p_node text,p_workspace uuid,p_actor uuid)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare root private.route_roots%rowtype; leg private.route_legs%rowtype;
  prior private.durable_jobs%rowtype; media private.neural_media%rowtype;
  grant_row jsonb; definition jsonb; source_snapshot jsonb; evidence jsonb; reservation jsonb;
  capacity jsonb; completion integer; inherited jsonb; execution_revision integer; execution_definition jsonb;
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
  select (revision->>'revision')::integer,original into execution_revision,execution_definition
    from jsonb_array_elements(root.graph_revisions) revision
    cross join lateral jsonb_array_elements(revision->'plan'->'tasks') original
    where revision->>'graph_digest'=grant_row->>'graph_digest' and original->>'id'=p_node;
  reservation:=grant_row->'resource_reservation';
  completion:=coalesce((grant_row->>'completion_seconds')::integer,(grant_row->>'seconds')::integer);
  if definition->>'action' is distinct from 'media' or grant_row->>'payload_erased_at' is not null
    or execution_revision is null or execution_definition is distinct from definition or reservation is null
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
      where item->>'graph_digest' is distinct from grant_row->>'graph_digest'
        or item->>'graph_revision' is distinct from execution_revision::text) then return null; end if;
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
    'execution_graph_revision',execution_revision,'execution_graph_digest',grant_row->>'graph_digest',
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

create or replace function private.check_graph_neural_successor_grant() returns trigger
language plpgsql security definer set search_path='' as $body$
declare grant_row jsonb; lineage jsonb;
begin
  for grant_row in select value from jsonb_array_elements(new.graph_authorizations) g
    where g->>'action'='media' and g->>'graph_digest'=new.graph_digest
      and g->>'revoked_at' is null and g->>'payload_erased_at' is null
      and not exists(select 1 from jsonb_array_elements(old.graph_authorizations) prior
        where prior->>'request_id'=g->>'request_id' and prior->>'grant_digest'=g->>'grant_digest')
  loop
    select r#>array['neural_replacements',grant_row->>'node'] into lineage
      from jsonb_array_elements(new.graph_revisions) r
      where r->'neural_replacements' ? (grant_row->>'node');
    if lineage is not null and (
      grant_row->>'request_id'=lineage->>'previous_job'
      or grant_row->>'grant_digest'=lineage->>'previous_grant_digest'
      or private.graph_neural_successor_reuses_checkpoints(lineage) and (
        private.graph_media_payload_digest(grant_row->'selection') is distinct from lineage->>'selection_digest'
        or grant_row->'resource_reservation' is distinct from lineage->'resource_reservation'
        or coalesce(grant_row->'completion_seconds',grant_row->'seconds') is distinct from lineage->'completion_seconds')) then
      raise exception 'Fresh exact media successor authorization required' using errcode='42501';
    end if;
  end loop;
  return new;
end
$body$;

create or replace function private.record_graph_neural_successor_admission() returns trigger
language plpgsql security definer set search_path='' as $body$
declare tree private.route_roots%rowtype; lineage jsonb; grant_row jsonb; decision_digest text;
begin
  if new.media_reservation_state<>'reserved' or new.graph_node is null then return new; end if;
  if tg_op='UPDATE' and old.media_reservation_state='reserved' then return new; end if;
  select * into tree from private.route_roots where root_id=new.root_id for update;
  select r#>array['neural_replacements',new.graph_node] into lineage
    from jsonb_array_elements(tree.graph_revisions) r where r->'neural_replacements' ? new.graph_node;
  if lineage is null then return new; end if;
  grant_row:=private.graph_media_grant(new.root_id,new.graph_node,new.id);
  select graph_authorization_digest into decision_digest from private.route_decisions where id=new.id;
  if grant_row is null or grant_row->>'graph_digest' is distinct from tree.graph_digest
    or grant_row->>'grant_digest' is distinct from decision_digest
    or private.graph_neural_successor_reuses_checkpoints(lineage) and (
      private.graph_media_payload_digest(grant_row->'selection') is distinct from lineage->>'selection_digest'
      or grant_row->'resource_reservation' is distinct from lineage->'resource_reservation')
    or private.graph_node_unresolved(new.root_id,lineage->>'previous_node',(lineage->>'previous_job')::uuid)
    or exists(select 1 from private.neural_compute_holds h where h.job_id=(lineage->>'previous_job')::uuid
      and h.released_at is null)
    or exists(select 1 from private.neural_delegated_speech_holds h where h.job_id=(lineage->>'previous_job')::uuid
      and h.released_at is null) then
    raise exception 'Media successor admission evidence changed' using errcode='42501';
  end if;
  insert into private.graph_neural_successor_attempts
    (successor_job,previous_job,root_id,graph_revision,successor_node,grant_digest,successor_reservation,execution_binding)
  values (new.id,(lineage->>'previous_job')::uuid,new.root_id,tree.graph_revision,new.graph_node,decision_digest,
    grant_row->'resource_reservation',jsonb_build_object(
      'graph_digest',tree.graph_digest,'graph_revision',tree.graph_revision,'review_digest',grant_row->>'review_digest',
      'definition_digest',grant_row->>'definition_digest','previous_execution_graph_digest',lineage->>'execution_graph_digest',
      'selection_digest',private.graph_media_payload_digest(grant_row->'selection'),
      'model',grant_row#>'{selection,route,model}','artifact_digest',grant_row#>'{selection,route,digest}',
      'model_revision',grant_row#>'{selection,route,revision}','device',grant_row#>'{selection,route,device}',
      'source_sha256',grant_row#>'{selection,source_sha256}','caption_sha256',grant_row#>'{selection,caption_sha256}',
      'source_version_token',grant_row->>'source_token','caption_version_token',grant_row->>'caption_source_token',
      'execution_contract_digest',private.graph_media_payload_digest(grant_row#>'{selection,execution_contract}'),
      'seconds',grant_row->'seconds','delay',grant_row->'delay','expires_at',grant_row->'expires_at'));
  return new;
end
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
  if lineage is null then raise exception 'Missing successor checkpoint lineage' using errcode='42501'; end if;
  if not private.graph_neural_successor_reuses_checkpoints(lineage) then return new; end if;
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

create or replace function private.neural_replacement_blocker(p_job uuid)
returns text language plpgsql security definer set search_path='' as $body$
declare j private.durable_jobs%rowtype; n private.neural_media%rowtype;
  l private.route_legs%rowtype; root private.route_roots%rowtype;
  g jsonb; resources jsonb; definition jsonb; sources jsonb;
  known_binding boolean; expected_device text;
begin
  select * into j from private.durable_jobs where id=p_job and kind='neural_media';
  if j.id is not null and j.state not in ('failed','cancelled','reconciliation_required') then return null; end if;
  if exists(select 1 from private.neural_replacement_lineage where previous_job=p_job)
    or exists(select 1 from private.graph_neural_successor_attempts where previous_job=p_job) then return null; end if;
  if exists(select 1 from private.neural_compute_holds h
    left join private.neural_supervisor_releases r using(dispatch_id)
    where h.job_id=p_job and r.receipt_id is null
      and not exists(select 1 from private.neural_pretransfer_prevention p where p.dispatch_id=h.dispatch_id) and (r.dispatch_id is null or h.released_at is not null)) then
    return 'missing_release_receipt';
  end if;
  if exists(select 1 from private.neural_compute_holds where job_id=p_job and released_at is null) then
    return 'primary_hold';
  end if;
  if exists(select 1 from private.neural_delegated_speech_holds where job_id=p_job and released_at is null) then
    return 'delegated_hold';
  end if;
  if j.id is null then return 'evaluation_unavailable'; end if;
  select * into n from private.neural_media where id=p_job and expires_at>clock_timestamp() and artifact is null;
  if n.id is null then return 'source_not_retained'; end if;
  if not private.job_actor_allowed(j.workspace_id,j.actor_id)
    or not private.entitlement_job_allowed(j.workspace_id,'neural_media',p_job,true) then
    return 'entitlement_restricted';
  end if;
  select * into l from private.route_legs where id=p_job and graph_node is not null;
  select exists(select 1 from private.neural_supervisor_releases where binding->>'job_id'=p_job::text
      and binding->>'root_id' is not null) into known_binding;
  if l.id is not null then
    select * into root from private.route_roots where root_id=l.root_id;
    g:=private.graph_media_grant(l.root_id,l.graph_node,p_job);
    if root.root_id is null or not exists(
      select 1 from jsonb_array_elements(root.graph_revisions) revision
      cross join lateral jsonb_array_elements(revision->'plan'->'tasks') original
      cross join lateral jsonb_array_elements(root.graph_plan->'tasks') current_node
      where revision->>'graph_digest'=g->>'graph_digest'
        and original->>'id'=l.graph_node and current_node=original) then
      return 'stale_graph_revision';
    end if;
    if root.stopped_at is not null or g->>'payload_erased_at' is not null then return 'authorization_unavailable'; end if;
    if l.media_reservation_state not in ('settled_without_publication','released')
      and private.graph_neural_release_evidence(p_job,l.root_id,l.graph_node) is null then
      return 'uncertain_execution';
    end if;
    if g->'resource_reservation' is null then return 'evaluation_unavailable'; end if;
    resources:=g->'resource_reservation';
    if root.revision>=16 or root.graph_media_requests_reserved+1>root.graph_media_request_limit
      or root.graph_media_wall_seconds_reserved+(resources->>'wall_seconds')::integer>root.graph_media_wall_seconds_limit
      or root.graph_media_cpu_seconds_reserved+(resources->>'cpu_seconds')::integer>root.graph_media_cpu_seconds_limit
      or root.graph_media_storage_bytes_reserved+(resources->>'storage_bytes')::integer>root.graph_media_storage_bytes_limit then
      return 'insufficient_budget';
    end if;
    if root.expires_at<=clock_timestamp()+make_interval(secs=>coalesce(
        (g->>'completion_seconds')::integer,(g->>'seconds')::integer)) then
      return 'authorization_unavailable';
    end if;
    select value into definition from jsonb_array_elements(root.graph_plan->'tasks') where value->>'id'=l.graph_node;
    if definition is null then return 'stale_graph_revision'; end if;
    begin
      sources:=private.graph_media_sources(j.workspace_id,j.actor_id,definition,g->>'source_token',g->>'caption_source_token');
    exception when sqlstate '42501' or sqlstate '22023' then return 'source_not_retained';
    end;
    if sources->'source' is distinct from g#>'{selection,source}'
      or sources->'caption_source' is distinct from g#>'{selection,caption}' then return 'source_not_retained'; end if;
  elsif known_binding then
    return 'stale_graph_revision';
  else
    if not exists(select 1 from private.neural_invocation_attempts a join private.neural_release_decisions d
      on d.dispatch_id=a.dispatch_id and d.decision='confirm_release'
      where a.job_id=p_job and a.state='reconciled')
      and not exists(select 1 from private.neural_pretransfer_prevention where job_id=p_job)
      then return 'uncertain_execution'; end if;
    if (n.source is not null and not exists(select 1 from private.vision_sources(j.workspace_id,j.actor_id) s where s=n.source))
      or (n.caption_source is not null and not exists(select 1 from private.vision_sources(j.workspace_id,j.actor_id) s where s=n.caption_source)) then
      return 'source_not_retained';
    end if;
  end if;
  expected_device:=n.route->>'device';
  if expected_device is null then return 'evaluation_unavailable'; end if;
  if not exists(select 1 from private.compute_listeners c where c.route=n.route and c.device=expected_device
    and j.workspace_id=any(c.workspaces) and c.seen_at>clock_timestamp()-interval '45 seconds'
    and private.compute_free(c.device,c.identity,c.slots)) then return 'device_unavailable'; end if;
  if n.route->>'family' in ('speech-caption-srt','speech-caption-vtt','video-understanding')
    and (exists(select 1 from private.neural_delegated_speech_holds where released_at is null)
      or exists(select 1 from private.neural_compute_holds where device='cpu' and released_at is null)
      or exists(select 1 from private.compute_allocations a join private.durable_jobs running
        on running.id=a.job_id and running.fence=a.fence where a.device='cpu' and running.state='running'
          and running.lease_until>clock_timestamp())
      or exists(select 1 from private.durable_jobs running where running.kind='local_speech' and running.state='running')) then
    return 'device_unavailable';
  end if;
  if l.id is null then
    if private.neural_replacement_allowed(j.id,j.workspace_id,j.actor_id) then return 'awaiting_review'; end if;
    return 'evaluation_unavailable';
  end if;
  if exists(select 1 from jsonb_array_elements(root.graph_proposals) proposal
    cross join lateral jsonb_each(coalesce(proposal->'neural_replacements','{}'::jsonb)) replacement
    where replacement.value->>'previous_job'=p_job::text and proposal->>'previous_graph_digest'=root.graph_digest
      and not exists(select 1 from private.graph_neural_proposal_rejections d
        where d.root_id=root.root_id and d.proposal_id::text=proposal->>'id')
      and proposal->>'payload_erased_at' is null and (proposal->>'expires_at')::timestamptz>clock_timestamp()) then
    return 'awaiting_review';
  end if;
  -- A private observer has no caller-scoped operation review. Never promote
  -- its lower-level facts to graph execution eligibility.
  return 'evaluation_unavailable';
end
$body$;

commit;
