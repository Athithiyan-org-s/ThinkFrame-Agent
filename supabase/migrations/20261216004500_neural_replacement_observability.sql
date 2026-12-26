-- Unit 110. One primary replacement blocker per retained candidate job.
begin;
create function private.neural_replacement_blocker(p_job uuid)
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
    where h.job_id=p_job and r.receipt_id is null and (r.dispatch_id is null or h.released_at is not null)) then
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
    if root.root_id is null or root.graph_digest is distinct from g->>'graph_digest' then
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
      where a.job_id=p_job and a.state='reconciled') then return 'uncertain_execution'; end if;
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
      and proposal->>'payload_erased_at' is null and (proposal->>'expires_at')::timestamptz>clock_timestamp()) then
    return 'awaiting_review';
  end if;
  -- A private observer has no caller-scoped operation review. Never promote
  -- its lower-level facts to graph execution eligibility.
  return 'evaluation_unavailable';
end
$body$;
revoke all on function private.neural_replacement_blocker(uuid) from public,anon,authenticated,service_role;

alter function public.worker_pressure(text) rename to worker_pressure_before_neural_blockers;
alter function public.worker_pressure_before_neural_blockers(text) set schema private;
revoke all on function private.worker_pressure_before_neural_blockers(text) from public,anon,authenticated,service_role;
create function public.worker_pressure(p_kind text) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare base jsonb; counts jsonb;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode='42501';
  end if;
  base:=private.worker_pressure_before_neural_blockers(p_kind);
  if p_kind is distinct from 'neural_media' then return base; end if;
  with candidates as (
    select j.id as job_id from private.durable_jobs j
      where j.kind='neural_media' and j.state in ('failed','cancelled','reconciliation_required')
        and j.result is null
    union
    select h.job_id from private.neural_compute_holds h where not exists(
      select 1 from private.durable_jobs j where j.id=h.job_id)
  ), observations as materialized (
    select private.neural_replacement_blocker(job_id) as blocker from candidates
  )
  select jsonb_build_object(
    'neural_replacement_candidates',count(*) filter (where blocker is not null),
    'neural_blocked_replacement',count(*) filter (where blocker not in ('awaiting_review','evaluation_unavailable')),
    'neural_replacement_primary_hold',count(*) filter(where blocker='primary_hold'),
    'neural_replacement_delegated_hold',count(*) filter(where blocker='delegated_hold'),
    'neural_replacement_missing_release_receipt',count(*) filter(where blocker='missing_release_receipt'),
    'neural_replacement_uncertain_execution',count(*) filter(where blocker='uncertain_execution'),
    'neural_replacement_insufficient_budget',count(*) filter(where blocker='insufficient_budget'),
    'neural_replacement_device_unavailable',count(*) filter(where blocker='device_unavailable'),
    'neural_replacement_entitlement_restricted',count(*) filter(where blocker='entitlement_restricted'),
    'neural_replacement_authorization_unavailable',count(*) filter(where blocker='authorization_unavailable'),
    'neural_replacement_stale_graph_revision',count(*) filter(where blocker='stale_graph_revision'),
    'neural_replacement_source_not_retained',count(*) filter(where blocker='source_not_retained'),
    'neural_replacement_awaiting_review',count(*) filter(where blocker='awaiting_review'),
    'neural_replacement_evaluation_unavailable',count(*) filter(where blocker='evaluation_unavailable'))
  into counts from observations;
  return base||counts;
end
$body$;
revoke all on function public.worker_pressure(text) from public,anon,authenticated,service_role;
grant execute on function public.worker_pressure(text) to service_role;

-- Add caller-scoped blocker explanations to the digest-covered observation.
alter function private.graph_adaptation_observation(uuid,uuid,uuid,jsonb)
  rename to graph_adaptation_before_neural_blockers;
create function private.graph_adaptation_observation(p_workspace uuid,p_actor uuid,p_root uuid,p_graph jsonb)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare result jsonb; blockers jsonb;
begin
  result:=private.graph_adaptation_before_neural_blockers(p_workspace,p_actor,p_root,p_graph);
  select jsonb_object_agg(n->>'id',observed.reason) into blockers
    from jsonb_array_elements(result->'nodes') n
    cross join lateral (
      select case when result->'neural_replacements' ? (n->>'id') then 'awaiting_review'
        else private.neural_replacement_blocker((n->>'job_id')::uuid) end as reason
    ) observed
    where n->>'action'='media' and n->>'job_id' is not null and observed.reason is not null;
  if blockers is null then return result; end if;
  result:=(result-'digest')||jsonb_build_object('neural_replacement_blockers',blockers);
  return result||jsonb_build_object('digest',private.graph_model_payload_digest(result));
end
$body$;
revoke all on function private.graph_adaptation_before_neural_blockers(uuid,uuid,uuid,jsonb),
  private.graph_adaptation_observation(uuid,uuid,uuid,jsonb) from public,anon,authenticated,service_role;
commit;
