-- Unit 115. Attribute signed supervisor duration and ledger occupancy
-- to their original attempt, using the existing scoped root report totals.
begin;
create or replace function private.neural_receipt_interruption_valid(body jsonb) returns boolean
language sql immutable set search_path='' as $body$
  select (case when body ? 'supervisor_elapsed_ms' then
    case when jsonb_typeof(body->'supervisor_elapsed_ms')='number'
        and body->>'supervisor_elapsed_ms'~'^[0-9]{1,7}$'
      then (body->>'supervisor_elapsed_ms')::integer between 0 and 3060000
        and (body->>'outcome'<>'not_started' or body->>'supervisor_elapsed_ms'='0')
      else false end
    else true end) and case
    when body->>'outcome'='completed' then body->>'interruption_reason' is null
    when body->>'outcome'='not_started' then
      (body->>'schema'='thinkframe.delegated-speech-release.v1' and not body ? 'interruption_reason')
      or coalesce(body->>'interruption_reason' in ('sealed_before_start','deadline_before_start'),false)
    when body->>'outcome'='stopped_without_output' then not body ? 'interruption_reason'
      or coalesce(body->>'interruption_reason' in (
        'process_error','peer_disconnected','launch_timeout','execution_deadline','supervisor_shutdown'),false)
    else false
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
      case when row.primary_receipt is not null or row.prevented then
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
          case when row.speech_receipt is not null then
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
