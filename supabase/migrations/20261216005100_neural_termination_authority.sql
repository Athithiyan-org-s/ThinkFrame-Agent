-- Unit 116. Persist the observed authority change separately from the
-- supervisor's signed account of what happened to its own process.
begin;
alter table private.neural_termination_requests add column reason text not null default 'unclassified'
  check (reason in ('unclassified','root_cancelled','branch_cancelled','node_cancelled','job_cancelled',
    'deadline_expired','membership_unavailable','entitlement_unavailable','source_expired',
    'source_unavailable','grant_revoked','grant_expired','graph_revision_changed','worker_shutdown',
    'ownership_lost','transport_interrupted'));

create function public.record_neural_termination_request(p_id uuid,p_worker uuid,p_fence bigint,p_dispatch uuid,
  p_broker_shutdown boolean)
returns text language plpgsql security definer set search_path='' as $body$
declare j private.durable_jobs%rowtype; n private.neural_media%rowtype; tree private.route_roots%rowtype;
  binding jsonb; grant_row jsonb; cancellation jsonb; reason_value text;
begin
  if auth.role() is distinct from 'service_role' or p_broker_shutdown is null then
    raise exception 'Exact termination request binding required' using errcode='42501';
  end if;
  select r.binding into binding from private.neural_compute_holds h
    join private.neural_supervisor_releases r using(dispatch_id)
    where h.dispatch_id=p_dispatch and h.job_id=p_id and h.worker_id=p_worker and h.fence=p_fence;
  if not found then raise exception 'Exact termination request binding required' using errcode='42501'; end if;
  select * into j from private.durable_jobs where id=p_id;
  select * into n from private.neural_media where id=p_id;
  if binding->>'root_id' is not null then
    select * into tree from private.route_roots where root_id=(binding->>'root_id')::uuid;
    grant_row:=private.graph_media_grant((binding->>'root_id')::uuid,binding->>'node',p_id);
    select c into cancellation from jsonb_array_elements(tree.graph_cancellations) with ordinality records(c,ordinal)
      where c->>'node'=binding->>'node' and c->>'graph_digest'=binding->>'graph_digest'
      order by ordinal desc limit 1;
  end if;
  reason_value:=case
    when tree.stopped_at is not null then 'root_cancelled'
    when cancellation is not null and cancellation->>'branch_root' is distinct from cancellation->>'node' then 'branch_cancelled'
    when cancellation is not null then 'node_cancelled'
    when j.cancel_requested_at is not null or j.state='cancelled' then 'job_cancelled'
    when j.deadline<=clock_timestamp() or (binding->>'deadline')::timestamptz<=clock_timestamp() then 'deadline_expired'
    when j.id is not null and not private.job_actor_allowed(j.workspace_id,j.actor_id) then 'membership_unavailable'
    when j.id is not null and not private.entitlement_job_allowed(j.workspace_id,j.kind,j.id,true) then 'entitlement_unavailable'
    when n.expires_at<=clock_timestamp() then 'source_expired'
    when n.id is null or exists(select 1 from jsonb_array_elements(jsonb_build_array(n.source,n.caption_source)) s
      where s<>'null'::jsonb and not exists(select 1 from storage.objects o
        where o.bucket_id='thinkframe-media' and o.id::text=s->>'object' and o.version=s->>'version'
          and o.name=s->>'path' and o.owner_id=j.actor_id::text)) then 'source_unavailable'
    when grant_row->>'revoked_at' is not null then 'grant_revoked'
    when (grant_row->>'expires_at')::timestamptz<=clock_timestamp() then 'grant_expired'
    when binding->>'root_id' is not null and tree.graph_digest is distinct from binding->>'graph_digest' then 'graph_revision_changed'
    when p_broker_shutdown then 'worker_shutdown'
    when j.id is null or j.state<>'running' or (j.worker_id,j.fence) is distinct from (p_worker,p_fence)
      or j.lease_until<=clock_timestamp() then 'ownership_lost'
    else 'transport_interrupted' end;
  insert into private.neural_termination_requests(dispatch_id,reason) values(p_dispatch,reason_value)
    on conflict(dispatch_id) do nothing;
  return 'RECORDED';
end
$body$;
create or replace function public.record_neural_termination_request(p_id uuid,p_worker uuid,p_fence bigint,p_dispatch uuid)
returns text language sql security definer set search_path='' as $body$
  select public.record_neural_termination_request(p_id,p_worker,p_fence,p_dispatch,false)
$body$;
revoke all on function public.record_neural_termination_request(uuid,uuid,bigint,uuid,boolean)
  from public,anon,authenticated,service_role;
grant execute on function public.record_neural_termination_request(uuid,uuid,bigint,uuid,boolean) to service_role;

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
        'termination_requested_at',t.requested_at,'termination_request_reason',t.reason,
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

create or replace function public.read_graph_resource_usage(p_workspace uuid,p_root uuid)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare actor uuid:=auth.uid(); tree private.route_roots%rowtype; job record; row record; item jsonb;
  lines jsonb:='[]'::jsonb; totals jsonb; limits jsonb; stamp timestamptz:=clock_timestamp();
  node text; reserved bigint; observed bigint; local_budget private.local_prompt_budgets%rowtype;
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor) then raise exception 'Forbidden' using errcode='42501'; end if;
  select r.* into tree from private.route_roots r join private.durable_jobs j on j.id=r.root_id
    where r.root_id=p_root and j.workspace_id=p_workspace and j.actor_id=actor;
  if not found then raise exception 'Objective resources unavailable' using errcode='42501'; end if;
  perform private.reconcile_graph_media_holds(p_root);
  select * into tree from private.route_roots where root_id=p_root;
  for job in select j.*,coalesce(l.graph_node,g.objective_node) as graph_node
      from private.durable_jobs j left join private.route_legs l on l.id=j.id
      left join private.gemini_chat_runs g on g.id=j.id
      where j.workspace_id=p_workspace and j.actor_id=actor and (l.root_id=p_root or g.objective_root_id in
        (select id from private.route_legs where root_id=p_root)) order by j.created_at,j.id loop
    node:=coalesce(job.graph_node,case when job.id=p_root then 'planner' else 'route' end);
    lines:=lines||jsonb_build_array(private.graph_resource_line('queue:'||job.id,job.id,node,'queue_occupancy','slots',
      'durable_job',case when job.state='queued' then 1 else 0 end,
      case when job.state='queued' then 1 else 0 end,job.state,job.attempt,job.fence));
    if job.state='queued' then
      lines:=lines||jsonb_build_array(private.graph_resource_line('queue_wait:'||job.id,job.id,node,'queue_wait','milliseconds',
        'database_clock',null,greatest(0,floor(extract(epoch from stamp-greatest(job.available_at,job.created_at))*1000))::bigint,
        'waiting',job.attempt,job.fence));
    end if;
    for row in select pr.* from private.local_prompt_reservations pr where pr.run_id=job.id order by pr.node loop
      lines:=lines||jsonb_build_array(
        private.graph_resource_line('local_input:'||job.id||':'||row.node,job.id,node,'local_input','tokens',
          'tokenizer_reservation',row.input_tokens,case when row.dispatch_state='settled' then row.input_tokens end,row.dispatch_state,
          null,row.fence,row.route->>'device_identity',row.prompt_digest),
        private.graph_resource_line('local_output:'||job.id||':'||row.node,job.id,node,'local_output','tokens',
          'tokenizer_reservation',row.output_tokens,row.actual_output_tokens,row.dispatch_state,
          null,row.fence,row.route->>'device_identity',row.prompt_digest));
    end loop;
    for row in select q.* from public.ai_free_quota_reservations q where q.request_id=job.id
      and q.workspace_id=p_workspace and q.user_id=actor loop
      select case when count(*)=4 and min(token_ceiling)=max(token_ceiling) then min(token_ceiling) end into reserved
        from private.ai_scoped_quota_charges where request_id=job.id;
      lines:=lines||jsonb_build_array(
        private.graph_resource_line('gemini_total:'||job.id,job.id,node,'gemini_total','tokens','provider_usage',
          reserved,row.total_tokens,row.execution_state,job.attempt,job.fence,null,
          (select evidence_sha256 from private.gemini_zero_cost_receipts receipt
            where receipt.id=row.reconciliation_id and receipt.request_id=job.id
              and receipt.account_id=row.account_id and receipt.credential_id=row.credential_id
              and row.execution_state='settled' and row.cost_status='zero_verified'
              and (receipt.input_tokens,receipt.output_tokens,receipt.total_tokens)=
                (row.input_tokens,row.output_tokens,row.total_tokens))),
        private.graph_resource_line('gemini_input:'||job.id,job.id,node,'gemini_input','tokens','provider_usage',
          null,row.input_tokens,row.execution_state,job.attempt,job.fence),
        private.graph_resource_line('gemini_output:'||job.id,job.id,node,'gemini_output','tokens','provider_usage',
          null,row.output_tokens,row.execution_state,job.attempt,job.fence),
        private.graph_resource_line('external_effect:'||job.id,job.id,node,'unresolved_external_effects','effects','provider_lifecycle',
          case when row.execution_state in ('reserved','claimed','ambiguous') then 1 else 0 end,
          case when row.execution_state='ambiguous' or job.state='reconciliation_required' then 1 else 0 end,row.execution_state,
          job.attempt,job.fence));
    end loop;
    for row in select * from private.compute_intervals where job_id=job.id order by fence loop
      observed:=greatest(0,floor(extract(epoch from least(stamp,coalesce(row.closed,row.reserved_until))-row.started)*1000))::bigint;
      lines:=lines||jsonb_build_array(private.graph_resource_line('compute:'||job.id||':'||row.fence,job.id,node,
        case when row.device_class='cuda' then 'gpu_allocation' else 'cpu_allocation' end,'milliseconds','compute_lease',
        greatest(0,floor(extract(epoch from row.reserved_until-row.started)*1000))::bigint,observed,
        coalesce(row.outcome,case when row.reserved_until>stamp then 'occupied' else 'lease_expired' end),
        null,row.fence,row.device_identity,row.route_identity));
    end loop;
    for row in select * from private.durable_attempt_resources where job_id=job.id order by fence loop
      lines:=lines||jsonb_build_array(
        private.graph_resource_line('worker:'||job.id||':'||row.fence,job.id,node,
          case job.kind when 'neural_media' then 'media_processing' when 'workflow_run' then 'tool_workflow_processing'
            else 'worker_processing' end,'milliseconds','worker_monotonic_clock',null,row.worker_elapsed_ms,
          coalesce(row.outcome,'running'),row.attempt,row.fence,null,row.receipt_digest),
        private.graph_resource_line('attempt_queue:'||job.id||':'||row.fence,job.id,node,'queue_wait','milliseconds','database_clock',
          null,greatest(0,floor(extract(epoch from row.started_at-row.queued_at)*1000))::bigint,
          'observed',row.attempt,row.fence));
    end loop;
    if job.kind='workflow_run' then
      for item in select value from private.tool_workflow_runs w,lateral jsonb_array_elements(w.plan)
        where w.id=job.id loop
        if item->>'tool'='graph_advance' then continue; end if;
        observed:=case when job.state='succeeded' and job.result->'nodes' ? (item->>'id')
            and job.result->'nodes'->(item->>'id')->>'skipped' is distinct from 'true' then 1
          when job.state='succeeded' and job.result->'nodes'->(item->>'id')->>'skipped'='true' then 0 else null end;
        lines:=lines||jsonb_build_array(private.graph_resource_line('operation:'||job.id||':'||(item->>'id'),job.id,node,
          'workflow_node_completion',
          'operations','workflow_receipt',1,observed,job.state,job.attempt,job.fence));
      end loop;
      for row in select wr.* from private.workflow_operation_resources wr where wr.job_id=job.id order by wr.fence,wr.node loop
        lines:=lines||jsonb_build_array(
          private.graph_resource_line('operation_attempt:'||job.id||':'||row.fence||':'||row.node,job.id,node,
            case when row.tool='knowledge_search' then 'knowledge_attempts' else 'tool_attempts' end,
            'operations','worker_monotonic_clock',null,1,row.outcome,row.attempt,row.fence,null,row.receipt_digest),
          private.graph_resource_line('operation_response:'||job.id||':'||row.fence||':'||row.node,job.id,node,
            case when row.tool='knowledge_search' then 'knowledge_retrieval' else 'tool_invocations' end,
            'operations','workflow_receipt',null,case when row.response_received then 1 else null end,
            row.outcome,row.attempt,row.fence,null,row.receipt_digest),
          private.graph_resource_line('operation_duration:'||job.id||':'||row.fence||':'||row.node,job.id,node,
            case when row.tool='knowledge_search' then 'knowledge_operation_duration' else 'tool_operation_duration' end,
            'milliseconds','worker_monotonic_clock',null,row.elapsed_ms,row.outcome,
            row.attempt,row.fence,null,row.receipt_digest));
      end loop;
    end if;
    for row in select n.*,encode(sha256(n.artifact),'hex') as artifact_digest from private.neural_media n
      where n.id=job.id loop
      lines:=lines||jsonb_build_array(private.graph_resource_line('storage:'||job.id,job.id,node,'media_storage','bytes','private_artifact',
        null,case when row.artifact is not null and job.result->>'sha256'=row.artifact_digest
          then octet_length(row.artifact) else null end,
        case when row.artifact is not null and job.result->>'sha256'=row.artifact_digest then 'retained' else 'unpublished' end,job.attempt,job.fence,
        coalesce(row.route->>'device_identity',row.route->>'device'),row.artifact_digest));
    end loop;
    for row in select * from private.route_legs where id=job.id and media_reservation_state<>'none' loop
      lines:=lines||jsonb_build_array(
        private.graph_resource_line('media_wall:'||job.id,job.id,node,'media_generation_wall','milliseconds','execution_ceiling',
          row.media_wall_seconds_reserved*1000,null,row.media_reservation_state,job.attempt,row.media_settlement_fence,
          null,row.media_receipt_sha256),
        private.graph_resource_line('media_cpu:'||job.id,job.id,node,'media_cpu_budget','milliseconds','execution_ceiling',
          row.media_cpu_seconds_reserved*1000,null,row.media_reservation_state,job.attempt,row.media_settlement_fence,
          null,row.media_receipt_sha256));
    end loop;
    -- Chunk ceilings are admitted before each invocation. Observed request
    -- wall time is separate from CPU ceilings and from process-release proof.
    -- No lock, elapsed duration or reservation is a hardware utilization sample.
    for row in select a.*,n.route from private.neural_media_chunk_attempts a
      join private.neural_media n on n.id=a.job_id where a.job_id=job.id order by a.ordinal,a.attempt loop
      lines:=lines||jsonb_build_array(
        private.graph_resource_line('chunk_wall:'||row.id,job.id,node,'media_chunk_wall','milliseconds','execution_ceiling',
          row.wall_seconds_reserved*1000,null,
          case when row.process_released_at is null then 'process_unconfirmed' else 'process_released' end,
          row.attempt,row.fence,coalesce(row.route->>'device_identity',row.route->>'device'),row.sha256),
        private.graph_resource_line('chunk_cpu:'||row.id,job.id,node,'media_chunk_cpu','milliseconds','execution_ceiling',
          row.cpu_seconds_reserved*1000,null,
          case when row.process_released_at is null then 'process_unconfirmed' else 'process_released' end,
          row.attempt,row.fence,coalesce(row.route->>'device_identity',row.route->>'device'),row.sha256),
        private.graph_resource_line('chunk_duration:'||row.id,job.id,node,'media_chunk_duration','milliseconds','worker_monotonic_clock',
          null,row.elapsed_ms,row.state,row.attempt,row.fence,
          coalesce(row.route->>'device_identity',row.route->>'device'),row.sha256),
        private.graph_resource_line('chunk_storage:'||row.id,job.id,node,'media_checkpoint_storage','bytes','private_artifact',
          null,octet_length(row.artifact),case when row.state='published' then 'retained' else 'unpublished' end,
          row.attempt,row.fence,coalesce(row.route->>'device_identity',row.route->>'device'),row.sha256));
    end loop;
    for row in select revision,coalesce(octet_length(artifact),0) as bytes,sha256,erased_at from private.neural_caption_revisions
      where job_id=job.id and workspace_id=p_workspace and actor_id=actor order by revision loop
      lines:=lines||jsonb_build_array(private.graph_resource_line('caption:'||job.id||':'||row.revision,job.id,node,
        'caption_storage','bytes','private_artifact',null,row.bytes,
        case when row.erased_at is null then 'retained' else 'erased' end,null,null,null,row.sha256));
    end loop;
  end loop;
  -- Every actual child reservation stays attributable to its own ledger row.
  -- Coordinator overhead is not a model token or a GPU utilization estimate.
  for row in select j.id,j.state,a.worker_elapsed_ms,a.receipt_digest,a.attempt,a.fence
    from private.tool_workflow_runs w join private.durable_jobs j on j.id=w.id
    left join private.durable_attempt_resources a on a.job_id=j.id
    where j.workspace_id=p_workspace and j.actor_id=actor
      and case when w.plan->0->>'tool'='graph_advance'
        then (w.plan->0->>'input')::jsonb->>'root'=p_root::text else false end
    order by j.created_at,j.id,a.fence loop
    -- Aggregate totals below remain complete; bounded pages are selected only
    -- after summing all retained controller receipts.
    lines:=lines||jsonb_build_array(private.graph_resource_line('controller:'||row.id||':'||coalesce(row.fence,0),
      row.id,'controller','coordination_overhead','milliseconds','worker_monotonic_clock',null,
      row.worker_elapsed_ms,row.state,row.attempt,row.fence,null,row.receipt_digest));
  end loop;
  -- Keep occupation of the release-ledger hold distinct from monotonic
  -- supervisor duration, graph processing reservations and hardware samples.
  -- A reused range links to its original evidence without adding occupancy.
  for row in
    select h.*,s.opened_at as speech_opened_at,s.released_at as speech_released_at,s.receipt_id as speech_receipt,
      s.receipt_body::jsonb as speech_body,r.receipt_body::jsonb as primary_body,
      r.receipt_id as primary_receipt,stopped.dispatch_id is not null as prevented,
      coalesce(l.graph_node,r.binding->>'node','historical_media') as graph_node,
      (r.binding->>'attempt')::integer as durable_attempt,
      r.binding->>'request_sha256' as request_digest
    from private.neural_compute_holds h
    left join private.route_legs l on l.id=h.job_id
    left join private.neural_supervisor_releases r on r.dispatch_id=h.dispatch_id
    left join private.neural_delegated_speech_holds s on s.dispatch_id=h.dispatch_id
    left join private.neural_pretransfer_prevention stopped on stopped.dispatch_id=h.dispatch_id
    where l.root_id=p_root or r.binding->>'root_id'=p_root::text and r.binding->>'workspace_id'=p_workspace::text
    order by h.opened_at,h.dispatch_id
  loop
    lines:=lines||jsonb_build_array(private.graph_resource_line('primary_hold:'||row.dispatch_id,row.job_id,row.graph_node,
      case when row.device='cpu' then 'neural_primary_cpu_hold' else 'neural_primary_gpu_hold' end,
      'milliseconds','database_clock',null,
      case when row.released_at is not null and (row.primary_receipt is not null or row.prevented) then
        greatest(0,floor(extract(epoch from row.released_at-row.opened_at)*1000))::bigint end,
      case when row.prevented then 'prevented_before_execution' when row.released_at is null then 'unresolved'
        when row.primary_receipt is null then 'release_evidence_unavailable' else 'released' end,
      row.durable_attempt,row.fence,row.device,row.request_digest));
    if row.primary_receipt is not null or row.prevented then
      lines:=lines||jsonb_build_array(private.graph_resource_line('primary_duration:'||row.dispatch_id,row.job_id,row.graph_node,
        'neural_primary_supervisor_duration','milliseconds','worker_monotonic_clock',null,
        case when row.prevented then 0 else (row.primary_body->>'supervisor_elapsed_ms')::bigint end,
        case when row.prevented then 'prevented_before_execution' else row.primary_body->>'outcome' end,
        row.durable_attempt,row.fence,row.device,row.request_digest));
    end if;
    if row.speech_opened_at is not null then
      lines:=lines||jsonb_build_array(
        private.graph_resource_line('speech_hold:'||row.dispatch_id,row.job_id,row.graph_node,
          'neural_delegated_cpu_hold','milliseconds','database_clock',null,
          case when row.speech_receipt is not null and row.speech_released_at is not null then
            greatest(0,floor(extract(epoch from row.speech_released_at-row.speech_opened_at)*1000))::bigint end,
          case when row.speech_receipt is null then 'unresolved' else 'released' end,
          row.durable_attempt,row.fence,'cpu',row.request_digest),
        private.graph_resource_line('speech_duration:'||row.dispatch_id,row.job_id,row.graph_node,
          'neural_delegated_supervisor_duration','milliseconds','worker_monotonic_clock',null,
          (row.speech_body->>'supervisor_elapsed_ms')::bigint,coalesce(row.speech_body->>'outcome','unresolved'),
          row.durable_attempt,row.fence,'cpu',row.request_digest));
    end if;
  end loop;
  for row in
    select r.*,a.successor_node from private.graph_neural_checkpoint_reuse r
      join private.graph_neural_successor_attempts a on a.successor_job=r.successor_job
      where a.root_id=p_root order by r.successor_job,r.ordinal
  loop
    lines:=lines||jsonb_build_array(private.graph_resource_line(
      'checkpoint_reuse:'||row.successor_job||':'||row.ordinal,row.successor_job,row.successor_node,
      'neural_checkpoint_reuse','operations','workflow_receipt',null,1,'reviewed_reference',
      null,null,null,row.output_sha256));
  end loop;
  select coalesce(jsonb_agg(jsonb_build_object('resource',resource,'unit',unit,'basis',basis,'reserved',reserved,
      'observed',observed,'records',records,'unobserved_records',unobserved) order by resource,unit,basis),'[]'::jsonb)
    into totals from (select value->>'resource' resource,value->>'unit' unit,value->>'basis' basis,
      sum((value->>'reserved')::bigint) reserved,sum((value->>'observed')::bigint) observed,
      count(*) records,count(*) filter(where value->>'observed' is null) unobserved
      from jsonb_array_elements(lines) group by 1,2,3) grouped;
  select * into local_budget from private.local_prompt_budgets where root_id=p_root;
  limits:=jsonb_build_array(
    jsonb_build_object('resource','local_input','unit','tokens','ceiling',coalesce(local_budget.input_limit,65536),
      'reserved',coalesce(local_budget.input_reserved,0),'remaining',coalesce(local_budget.input_limit-local_budget.input_reserved,65536)),
    jsonb_build_object('resource','local_output','unit','tokens','ceiling',coalesce(local_budget.output_limit,5120),
      'reserved',greatest(tree.local_output_reserved,coalesce(local_budget.output_reserved,0)),
      'remaining',greatest(0,coalesce(local_budget.output_limit,5120)-greatest(tree.local_output_reserved,coalesce(local_budget.output_reserved,0)))),
    jsonb_build_object('resource','gemini_total','unit','tokens','ceiling',tree.hosted_limit,'reserved',tree.hosted_reserved,
      'remaining',greatest(0,tree.hosted_limit-tree.hosted_reserved)),
    jsonb_build_object('resource','media_requests','unit','operations','ceiling',tree.graph_media_request_limit,
      'reserved',tree.graph_media_requests_reserved,'remaining',greatest(0,tree.graph_media_request_limit-tree.graph_media_requests_reserved)),
    jsonb_build_object('resource','media_generation_wall','unit','milliseconds','ceiling',tree.graph_media_wall_seconds_limit*1000,
      'reserved',tree.graph_media_wall_seconds_reserved*1000,'remaining',greatest(0,tree.graph_media_wall_seconds_limit-tree.graph_media_wall_seconds_reserved)*1000),
    jsonb_build_object('resource','media_cpu_budget','unit','milliseconds','ceiling',tree.graph_media_cpu_seconds_limit*1000,
      'reserved',tree.graph_media_cpu_seconds_reserved*1000,'remaining',greatest(0,tree.graph_media_cpu_seconds_limit-tree.graph_media_cpu_seconds_reserved)*1000),
    jsonb_build_object('resource','media_storage','unit','bytes','ceiling',tree.graph_media_storage_bytes_limit,
      'reserved',tree.graph_media_storage_bytes_reserved,'remaining',greatest(0,tree.graph_media_storage_bytes_limit-tree.graph_media_storage_bytes_reserved)));
  select jsonb_agg(value||jsonb_build_object(
      'remaining',greatest(0,(value->>'ceiling')::bigint-(value->>'reserved')::bigint),
      'overcommitted',greatest(0,(value->>'reserved')::bigint-(value->>'ceiling')::bigint)) order by ordinal)
    into limits from jsonb_array_elements(limits) with ordinality limit_items(value,ordinal);
  return jsonb_build_object('workspace_id',p_workspace,'actor_id',actor,'root_id',p_root,'graph_digest',tree.graph_digest,
    'observed_at',stamp,'budget_revision',tree.resource_budget_revision,
    'budget_digest',private.graph_model_payload_digest(limits),'limits',limits,'totals',totals,'records_total',jsonb_array_length(lines),
    'records',(select coalesce(jsonb_agg(value order by ordinal),'[]'::jsonb) from jsonb_array_elements(lines)
      with ordinality ordered(value,ordinal) where ordinal<=512),
    'records_truncated',jsonb_array_length(lines)>512,
    'history_scope','retained_records','media_history_uncertain',tree.graph_media_history_uncertain,
    'hardware_utilization',null,'hardware_utilization_status','not_reported');
end
$body$;

commit;
