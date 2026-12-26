-- Read the existing reservation/receipt ledgers in their own units. Attempt
-- duration receipts supplement them; they never authorize execution or refund
-- an unresolved reservation. No prompts or credentials enter this ledger.
begin;

alter table private.route_roots
  add column resource_budget_revision integer not null default 0 check(resource_budget_revision between 0 and 64),
  add column resource_budget_history jsonb not null default '[]'::jsonb check(
    jsonb_typeof(resource_budget_history)='array' and jsonb_array_length(resource_budget_history)<=64
    and octet_length(resource_budget_history::text)<=131072);
create function private.graph_resource_budget_history_immutable() returns trigger
language plpgsql set search_path='' as $body$
declare entry record;
begin
  if new.resource_budget_revision<old.resource_budget_revision
    or jsonb_array_length(new.resource_budget_history)<>new.resource_budget_revision
    or jsonb_array_length(old.resource_budget_history)>jsonb_array_length(new.resource_budget_history) then
    raise exception 'Resource budget history is append-only' using errcode='23505'; end if;
  for entry in select value,ordinality from jsonb_array_elements(old.resource_budget_history) with ordinality loop
    if new.resource_budget_history->(entry.ordinality::integer-1) is distinct from entry.value then
      raise exception 'Resource budget history is immutable' using errcode='23505'; end if;
  end loop;
  return new;
end
$body$;
revoke all on function private.graph_resource_budget_history_immutable() from public,anon,authenticated,service_role;
create trigger graph_resource_budget_history before update of resource_budget_revision,resource_budget_history on private.route_roots
  for each row execute function private.graph_resource_budget_history_immutable();

create table private.durable_attempt_resources (
  job_id uuid not null references private.durable_jobs(id) on delete cascade,
  fence bigint not null check(fence>0),
  attempt integer not null check(attempt between 1 and 5),
  worker_id uuid not null,
  workspace_id uuid not null,
  actor_id uuid not null,
  kind text not null,
  queued_at timestamptz not null,
  started_at timestamptz not null,
  reserved_until timestamptz not null,
  closed_at timestamptz,
  outcome text,
  worker_elapsed_ms bigint check(worker_elapsed_ms between 0 and 86400000),
  recorded_at timestamptz,
  receipt_digest text check(receipt_digest ~ '^[a-f0-9]{64}$'),
  primary key(job_id,fence),
  check(queued_at<=started_at and reserved_until>=started_at),
  check(closed_at is null or closed_at>=started_at),
  check(num_nonnulls(worker_elapsed_ms,recorded_at,receipt_digest) in (0,3))
);
alter table private.durable_attempt_resources enable row level security;
alter table private.durable_attempt_resources force row level security;
revoke all on private.durable_attempt_resources from public,anon,authenticated,service_role;
create index durable_attempt_resources_workspace on private.durable_attempt_resources(workspace_id,actor_id,started_at);

create function private.capture_durable_attempt_resources() returns trigger
language plpgsql security definer set search_path='' as $body$
declare stamp timestamptz:=clock_timestamp();
begin
  if old.state='running' then
    if new.state='running' and new.fence=old.fence then
      update private.durable_attempt_resources set reserved_until=greatest(started_at,least(new.lease_until,new.deadline))
        where job_id=old.id and fence=old.fence and closed_at is null;
    else
      update private.durable_attempt_resources set
        closed_at=greatest(started_at,least(stamp,reserved_until)),
        outcome=case when new.fence<>old.fence or new.state='queued' or old.lease_until<=stamp
          then 'interrupted' else new.state end
        where job_id=old.id and fence=old.fence and closed_at is null;
    end if;
  end if;
  if new.state='running' and (old.state<>'running' or old.fence<>new.fence) then
    insert into private.durable_attempt_resources(job_id,fence,attempt,worker_id,workspace_id,actor_id,kind,
      queued_at,started_at,reserved_until)
      values(new.id,new.fence,new.attempt,new.worker_id,new.workspace_id,new.actor_id,new.kind,
        least(stamp,greatest(old.available_at,old.created_at)),stamp,greatest(stamp,least(new.lease_until,new.deadline)));
  end if;
  return new;
end
$body$;
revoke all on function private.capture_durable_attempt_resources() from public,anon,authenticated,service_role;
create trigger durable_attempt_resource_capture after update of state,fence,lease_until,deadline on private.durable_jobs
  for each row execute function private.capture_durable_attempt_resources();

create function private.guard_durable_resource_receipt() returns trigger
language plpgsql set search_path='' as $body$
begin
  if (old.job_id,old.fence,old.attempt,old.worker_id,old.workspace_id,old.actor_id,old.kind,old.queued_at,old.started_at)
    is distinct from (new.job_id,new.fence,new.attempt,new.worker_id,new.workspace_id,new.actor_id,new.kind,new.queued_at,new.started_at)
    or (old.closed_at is not null and (old.closed_at,old.outcome) is distinct from (new.closed_at,new.outcome))
    or (old.receipt_digest is not null and (old.worker_elapsed_ms,old.recorded_at,old.receipt_digest)
      is distinct from (new.worker_elapsed_ms,new.recorded_at,new.receipt_digest)) then
    raise exception 'Attempt resource identity and receipts are immutable' using errcode='23505'; end if;
  return new;
end
$body$;
revoke all on function private.guard_durable_resource_receipt() from public,anon,authenticated,service_role;
create trigger durable_attempt_resource_immutable before update on private.durable_attempt_resources
  for each row execute function private.guard_durable_resource_receipt();

create function public.record_job_resource_usage(p_id uuid,p_worker uuid,p_fence bigint,p_elapsed_ms bigint)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare job private.durable_jobs%rowtype; attempt private.durable_attempt_resources%rowtype;
  digest text; stamp timestamptz:=clock_timestamp();
begin
  if auth.role() is distinct from 'service_role' or p_worker is null or p_id is null
    or p_fence is null or p_fence<1 or p_elapsed_ms is null or p_elapsed_ms not between 0 and 86400000 then
    raise exception 'Invalid worker resource receipt' using errcode='42501'; end if;
  select * into job from private.durable_jobs where id=p_id for update;
  select * into attempt from private.durable_attempt_resources
    where job_id=p_id and fence=p_fence and worker_id=p_worker for update;
  if job.id is null or attempt.job_id is null or job.fence<>p_fence or job.attempt<>attempt.attempt
    or (job.state='running' and (job.worker_id is distinct from p_worker or job.lease_until<=stamp or job.deadline<=stamp))
    or p_elapsed_ms>greatest(0,floor(extract(epoch from stamp-attempt.started_at)*1000))::bigint+5000 then
    return jsonb_build_object('state','stale','job_id',p_id,'fence',p_fence);
  end if;
  digest:=encode(sha256(convert_to(jsonb_build_object('schema','thinkframe.worker-duration.v1',
    'job_id',p_id,'workspace_id',attempt.workspace_id,'actor_id',attempt.actor_id,
    'worker_id',p_worker,'fence',p_fence,'attempt',attempt.attempt,'kind',attempt.kind,
    'worker_elapsed_ms',p_elapsed_ms)::text,'UTF8')),'hex');
  if attempt.receipt_digest is not null then
    if attempt.receipt_digest<>digest then raise exception 'Worker duration receipt conflict' using errcode='23505'; end if;
    return jsonb_build_object('state','already_recorded','job_id',p_id,'fence',p_fence,'receipt_digest',digest);
  end if;
  update private.durable_attempt_resources set worker_elapsed_ms=p_elapsed_ms,recorded_at=stamp,receipt_digest=digest
    where job_id=p_id and fence=p_fence and worker_id=p_worker and receipt_digest is null;
  return jsonb_build_object('state','recorded','job_id',p_id,'fence',p_fence,'receipt_digest',digest);
end
$body$;
revoke all on function public.record_job_resource_usage(uuid,uuid,bigint,bigint) from public,anon,authenticated,service_role;
grant execute on function public.record_job_resource_usage(uuid,uuid,bigint,bigint) to service_role;

-- Per-operation observations distinguish a retry from one logical completed
-- node. This is an append-only receipt ledger over the existing worker queue.
create table private.workflow_operation_resources (
  job_id uuid not null,
  fence bigint not null,
  node text not null check(node ~ '^[a-z][a-z0-9_-]{0,39}$'),
  attempt integer not null check(attempt between 1 and 5),
  worker_id uuid not null,
  workspace_id uuid not null,
  actor_id uuid not null,
  tool text not null,
  input_digest text not null check(input_digest ~ '^[a-f0-9]{64}$'),
  elapsed_ms bigint not null check(elapsed_ms between 0 and 3600000),
  outcome text not null check(outcome in ('succeeded','failed','cancelled','outcome_unknown')),
  response_received boolean not null,
  receipt_digest text not null check(receipt_digest ~ '^[a-f0-9]{64}$'),
  recorded_at timestamptz not null default clock_timestamp(),
  primary key(job_id,fence,node),
  foreign key(job_id,fence) references private.durable_attempt_resources(job_id,fence) on delete cascade
);
alter table private.workflow_operation_resources enable row level security;
alter table private.workflow_operation_resources force row level security;
revoke all on private.workflow_operation_resources from public,anon,authenticated,service_role;
create function private.guard_workflow_resource_receipt() returns trigger
language plpgsql set search_path='' as $body$
begin
  raise exception 'Operation resource receipts are immutable' using errcode='23505';
end
$body$;
revoke all on function private.guard_workflow_resource_receipt() from public,anon,authenticated,service_role;
create trigger workflow_resource_receipt_immutable before update on private.workflow_operation_resources
  for each row execute function private.guard_workflow_resource_receipt();

create function public.record_workflow_operation_usage(
  p_id uuid,p_worker uuid,p_fence bigint,p_node text,p_tool text,p_input_digest text,
  p_elapsed_ms bigint,p_outcome text,p_response_received boolean
) returns jsonb language plpgsql security definer set search_path='' as $body$
declare job private.durable_jobs%rowtype; attempt private.durable_attempt_resources%rowtype;
  prior private.workflow_operation_resources%rowtype; definition jsonb; digest text; stamp timestamptz:=clock_timestamp();
begin
  if auth.role() is distinct from 'service_role' or p_id is null or p_worker is null
    or p_fence is null or p_fence<1 or coalesce(p_node,'') !~ '^[a-z][a-z0-9_-]{0,39}$'
    or coalesce(p_input_digest,'') !~ '^[a-f0-9]{64}$' or p_elapsed_ms is null
    or p_elapsed_ms not between 0 and 3600000 or p_response_received is null
    or coalesce(p_outcome,'') not in ('succeeded','failed','cancelled','outcome_unknown') then
    raise exception 'Invalid operation resource receipt' using errcode='42501'; end if;
  select * into job from private.durable_jobs where id=p_id for update;
  select * into attempt from private.durable_attempt_resources
    where job_id=p_id and fence=p_fence and worker_id=p_worker;
  if job.id is null or job.kind<>'workflow_run' or attempt.job_id is null
    or job.fence<>p_fence or job.attempt<>attempt.attempt
    or (job.state='running' and (job.worker_id is distinct from p_worker or job.lease_until<=stamp or job.deadline<=stamp))
    or p_elapsed_ms>greatest(0,floor(extract(epoch from stamp-attempt.started_at)*1000))::bigint+5000 then
    return jsonb_build_object('state','stale','job_id',p_id,'node',p_node,'fence',p_fence);
  end if;
  select n into definition from private.tool_workflow_runs w,lateral jsonb_array_elements(w.plan) n
    where w.id=p_id and n->>'id'=p_node;
  if definition is null or definition->>'tool' is distinct from p_tool or p_tool='graph_advance'
    or (definition->>'input' is not null and
      encode(sha256(convert_to(definition->>'input','UTF8')),'hex') is distinct from p_input_digest) then
    raise exception 'Operation resource scope changed' using errcode='42501'; end if;
  digest:=encode(sha256(convert_to(jsonb_build_object('schema','thinkframe.workflow-resource.v1',
    'job_id',p_id,'node',p_node,'workspace_id',job.workspace_id,'actor_id',job.actor_id,
    'worker_id',p_worker,'fence',p_fence,'attempt',job.attempt,'tool',p_tool,'input_digest',p_input_digest,
    'elapsed_ms',p_elapsed_ms,'outcome',p_outcome,'response_received',p_response_received)::text,'UTF8')),'hex');
  select * into prior from private.workflow_operation_resources where job_id=p_id and fence=p_fence and node=p_node;
  if prior.job_id is not null then
    if prior.receipt_digest<>digest then raise exception 'Operation resource receipt conflict' using errcode='23505'; end if;
    return jsonb_build_object('state','already_recorded','job_id',p_id,'node',p_node,'fence',p_fence,'receipt_digest',digest);
  end if;
  insert into private.workflow_operation_resources(job_id,fence,node,attempt,worker_id,workspace_id,actor_id,
    tool,input_digest,elapsed_ms,outcome,response_received,receipt_digest)
    values(p_id,p_fence,p_node,job.attempt,p_worker,job.workspace_id,job.actor_id,
      p_tool,p_input_digest,p_elapsed_ms,p_outcome,p_response_received,digest);
  return jsonb_build_object('state','recorded','job_id',p_id,'node',p_node,'fence',p_fence,'receipt_digest',digest);
end
$body$;
revoke all on function public.record_workflow_operation_usage(uuid,uuid,bigint,text,text,text,bigint,text,boolean)
  from public,anon,authenticated,service_role;
grant execute on function public.record_workflow_operation_usage(uuid,uuid,bigint,text,text,text,bigint,text,boolean) to service_role;

-- Historical intervals without a retained matching allocation remain unknown;
-- assigning today's device to an earlier replacement fence would be false.
alter table private.compute_intervals add column device_identity text,add column route_identity text;
update private.compute_intervals i set device_identity=a.device,route_identity=a.identity
  from private.compute_allocations a where a.job_id=i.job_id and a.fence=i.fence;
create or replace function private.compute_interval_open() returns trigger
language plpgsql security definer set search_path='' as $body$
begin
  insert into private.compute_intervals(job_id,fence,workspace_id,workload,device_class,started,reserved_until,device_identity,route_identity)
    select j.id,j.fence,j.workspace_id,j.kind,case when new.device='cpu' then 'cpu' else 'cuda' end,
      new.opened_at,least(j.lease_until,j.deadline),new.device,new.identity
    from private.durable_jobs j where j.id=new.job_id and j.fence=new.fence
      and j.state='running' and j.lease_until>new.opened_at;
  if not found then raise exception 'Unbound compute lease' using errcode='42501'; end if;
  return new;
end
$body$;

create function private.graph_resource_line(p_key text,p_job uuid,p_node text,p_resource text,p_unit text,p_basis text,
  p_reserved bigint,p_observed bigint,p_state text,p_attempt integer default null,p_fence bigint default null,
  p_device text default null,p_receipt text default null)
returns jsonb language sql immutable set search_path='' as $body$
  select jsonb_build_object('key',p_key,'job_id',p_job,'node',p_node,'resource',p_resource,'unit',p_unit,
    'basis',p_basis,'reserved',p_reserved,'observed',p_observed,'state',p_state,'attempt',p_attempt,'fence',p_fence,
    'device',p_device,'receipt_digest',p_receipt)
$body$;
revoke all on function private.graph_resource_line(text,uuid,text,text,text,text,bigint,bigint,text,integer,bigint,text,text)
  from public,anon,authenticated,service_role;

create function public.read_graph_resource_usage(p_workspace uuid,p_root uuid)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare actor uuid:=auth.uid(); tree private.route_roots%rowtype; job record; row record; item jsonb;
  lines jsonb:='[]'::jsonb; totals jsonb; limits jsonb; stamp timestamptz:=clock_timestamp();
  node text; reserved bigint; observed bigint; local_budget private.local_prompt_budgets%rowtype;
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor) then raise exception 'Forbidden' using errcode='42501'; end if;
  select r.* into tree from private.route_roots r join private.durable_jobs j on j.id=r.root_id
    where r.root_id=p_root and j.workspace_id=p_workspace and j.actor_id=actor;
  if not found then raise exception 'Objective resources unavailable' using errcode='42501'; end if;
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
    for row in select revision,octet_length(artifact) as bytes,sha256 from private.neural_caption_revisions
      where job_id=job.id and workspace_id=p_workspace and actor_id=actor order by revision loop
      lines:=lines||jsonb_build_array(private.graph_resource_line('caption:'||job.id||':'||row.revision,job.id,node,
        'caption_storage','bytes','private_artifact',null,row.bytes,'retained',null,null,null,row.sha256));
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
revoke all on function public.read_graph_resource_usage(uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function public.read_graph_resource_usage(uuid,uuid) to authenticated;

create function public.configure_graph_resource_limits(
  p_workspace uuid,p_root uuid,p_expected integer,p_digest text,p_limits jsonb,p_consent boolean
) returns jsonb language plpgsql security definer set search_path='' as $body$
declare actor uuid:=auth.uid(); tree private.route_roots%rowtype; budget private.local_prompt_budgets%rowtype;
  before_view jsonb; after_view jsonb; key text; limits jsonb; stamp timestamptz:=clock_timestamp();
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor) or p_consent is distinct from true
    or p_expected is null or p_expected not between 0 and 63 or coalesce(p_digest,'') !~ '^[a-f0-9]{64}$'
    or jsonb_typeof(p_limits) is distinct from 'object'
    or not(p_limits ?& array['local_input_tokens','local_output_tokens','gemini_total_tokens','media_requests',
      'media_wall_seconds','media_cpu_seconds','media_storage_bytes'])
    or p_limits-array['local_input_tokens','local_output_tokens','gemini_total_tokens','media_requests',
      'media_wall_seconds','media_cpu_seconds','media_storage_bytes']<>'{}'::jsonb then
    raise exception 'Exact resource limit confirmation required' using errcode='42501'; end if;
  for key in select jsonb_object_keys(p_limits) loop
    if jsonb_typeof(p_limits->key) is distinct from 'number' or coalesce(p_limits->>key,'') !~ '^[0-9]{1,8}$' then
      raise exception 'Invalid resource limit unit' using errcode='22023'; end if;
  end loop;
  if (p_limits->>'local_input_tokens')::integer not between 1 and 65536
    or (p_limits->>'local_output_tokens')::integer not between 1 and 5120
    or (p_limits->>'gemini_total_tokens')::integer not between 2 and 4001280
    or (p_limits->>'media_requests')::integer not between 1 and 14
    or (p_limits->>'media_wall_seconds')::integer not between 1 and 3220
    or (p_limits->>'media_cpu_seconds')::integer not between 1 and 6160
    or (p_limits->>'media_storage_bytes')::integer not between 44 and 7340032 then
    raise exception 'Resource limits exceed platform bounds' using errcode='22023'; end if;
  select r.* into tree from private.route_roots r join private.durable_jobs j on j.id=r.root_id
    where r.root_id=p_root and j.workspace_id=p_workspace and j.actor_id=actor for update of r;
  if not found or tree.stopped_at is not null or tree.expires_at<=stamp or tree.resource_budget_revision<>p_expected then
    raise exception 'Resource budget revision changed' using errcode='40001'; end if;
  select * into budget from private.local_prompt_budgets where root_id=p_root for update;
  before_view:=public.read_graph_resource_usage(p_workspace,p_root);
  if before_view->>'budget_digest' is distinct from p_digest then
    raise exception 'Resource reservations changed; review current limits' using errcode='40001'; end if;
  if (p_limits->>'local_input_tokens')::integer<coalesce(budget.input_reserved,0)
    or (p_limits->>'local_output_tokens')::integer<greatest(tree.local_output_reserved,coalesce(budget.output_reserved,0))
    or (p_limits->>'gemini_total_tokens')::integer<tree.hosted_reserved
    or (p_limits->>'media_requests')::integer<tree.graph_media_requests_reserved
    or (p_limits->>'media_wall_seconds')::integer<tree.graph_media_wall_seconds_reserved
    or (p_limits->>'media_cpu_seconds')::integer<tree.graph_media_cpu_seconds_reserved
    or (p_limits->>'media_storage_bytes')::integer<tree.graph_media_storage_bytes_reserved then
    raise exception 'Outstanding reservations cannot be reduced or forgiven' using errcode='23505'; end if;
  insert into private.local_prompt_budgets(root_id,workspace_id,actor_id,input_limit,output_limit)
    values(p_root,p_workspace,actor,(p_limits->>'local_input_tokens')::integer,(p_limits->>'local_output_tokens')::integer)
    on conflict(root_id) do update set input_limit=excluded.input_limit,output_limit=excluded.output_limit;
  update private.route_roots set hosted_limit=(p_limits->>'gemini_total_tokens')::integer,
    graph_media_request_limit=(p_limits->>'media_requests')::integer,
    graph_media_wall_seconds_limit=(p_limits->>'media_wall_seconds')::integer,
    graph_media_cpu_seconds_limit=(p_limits->>'media_cpu_seconds')::integer,
    graph_media_storage_bytes_limit=(p_limits->>'media_storage_bytes')::integer,
    resource_budget_revision=resource_budget_revision+1,
    resource_budget_history=resource_budget_history||jsonb_build_array(jsonb_build_object(
      'revision',p_expected+1,'previous_revision',p_expected,'actor_id',actor,'workspace_id',p_workspace,
      'root_id',p_root,'graph_digest',graph_digest,'created_at',stamp,'previous_limits',before_view->'limits',
      'requested_limits',p_limits,'previous_digest',p_digest)) where root_id=p_root and resource_budget_revision=p_expected;
  if not found then raise exception 'Resource budget fence changed' using errcode='40001'; end if;
  -- This updates ceilings only. Existing exact grants, account quotas, worker
  -- admission, model activation and hosted consent remain separate checks.
  after_view:=public.read_graph_resource_usage(p_workspace,p_root);
  return after_view;
end
$body$;
revoke all on function public.configure_graph_resource_limits(uuid,uuid,integer,text,jsonb,boolean)
  from public,anon,authenticated,service_role;
grant execute on function public.configure_graph_resource_limits(uuid,uuid,integer,text,jsonb,boolean) to authenticated;


-- Preserve the original reservation and specialist wrappers while honoring
-- explicitly configured lower root ceilings in the same existing budget row.
create or replace function private.reserve_local_prompt_tokens_before_specialist(
  p_id uuid,p_worker uuid,p_fence bigint,p_node text,p_prompt_digest text,
  p_input_tokens integer,p_output_tokens integer,p_route jsonb,p_profile jsonb
) returns jsonb language plpgsql security definer set search_path='' as $$
declare
  r private.local_ai_runs%rowtype;
  j private.durable_jobs%rowtype;
  b private.local_prompt_budgets%rowtype;
  prior private.local_prompt_reservations%rowtype;
  root uuid;
  context_limit integer;
  v_input_limit integer;
  v_output_limit integer;
  route_digest text;
  profile_digest text;
  has_route_root boolean;
begin
  if p_id is null or p_worker is null or p_fence is null or p_fence<1
    or coalesce(p_node,'') !~ '^(planner|answer|[a-z][a-z0-9_-]{0,23})$'
    or coalesce(p_prompt_digest,'') !~ '^[a-f0-9]{64}$'
    or p_input_tokens is null or p_input_tokens not between 1 and 4096
    or p_output_tokens is null or p_output_tokens not between 1 and 512
    or jsonb_typeof(p_route) is distinct from 'object'
    or jsonb_typeof(p_profile) is distinct from 'object' then
    raise exception 'Invalid local prompt reservation' using errcode='22023';
  end if;

  perform private.read_local_ai_context_impl(p_id,p_worker,p_fence);
  select * into strict j from private.durable_jobs
    where id=p_id and worker_id=p_worker and fence=p_fence
      and state='running' and lease_until>clock_timestamp()
      and deadline>clock_timestamp() and cancel_requested_at is null
    for update;
  select * into strict r from private.local_ai_runs where id=p_id for update;

  if p_route->>'mode' is distinct from 'registered'
    or r.model_route is distinct from p_route
    or r.context_binding is null
    or r.context_binding->'route' is distinct from p_route
    or r.context_binding->'profile' is distinct from p_profile
    or private.local_context_current(p_id,p_worker,p_fence) is not true
    or private.valid_loaded_profile(p_profile,p_route,
         (p_profile->>'effective')::integer,(p_profile->>'slots')::integer) is not true then
    raise exception 'Registered context binding changed' using errcode='42501';
  end if;

  context_limit:=(p_profile->>'effective')::integer;
  if p_input_tokens+p_output_tokens>context_limit then
    raise exception 'Exact prompt exceeds loaded context' using errcode='22023';
  end if;

  root:=coalesce((r.context_binding->>'root')::uuid,
    (select l.root_id from private.route_legs l where l.id=p_id),p_id);
  if root is distinct from p_id and not exists(
    select from private.route_legs l where l.id=p_id and l.root_id=root
  ) then
    raise exception 'Objective root binding changed' using errcode='42501';
  end if;

  select exists(select from private.route_roots where root_id=root) into has_route_root;
  if has_route_root then
    perform 1 from private.route_roots where root_id=root for update;
    -- The shared route tree has a fixed 5,120-token local-output ceiling.
    -- Its local_output_reserved column already tracks consumed output capacity;
    -- it is not the ceiling itself.
    v_output_limit:=5120;
    -- Four graph nodes, each with at most four local model calls, at the
    -- platform's bounded maximum context. This is an aggregate root budget,
    -- not a substitute for each loaded model's actual context.
    v_input_limit:=65536;
  else
    v_input_limit:=context_limit*4;
    v_output_limit:=r.max_output+coalesce((r.agent_policy->>'support_tokens')::integer,768);
  end if;
  if v_output_limit is null or v_output_limit not between 1 and 5120 then
    raise exception 'Local output allocation unavailable' using errcode='42501';
  end if;

  insert into private.local_prompt_budgets(root_id,workspace_id,actor_id,input_limit,output_limit)
    values(root,j.workspace_id,j.actor_id,v_input_limit,v_output_limit)
    on conflict(root_id) do nothing;
  select * into strict b from private.local_prompt_budgets where root_id=root for update;
  if (b.workspace_id,b.actor_id) is distinct from (j.workspace_id,j.actor_id) then
    raise exception 'Objective budget scope changed' using errcode='42501';
  end if;
  if has_route_root then
    -- A reviewed root ceiling can be lower than the platform ceiling. Never
    -- silently raise it while a coordinator or specialist reserves a prompt.
    if b.input_limit>v_input_limit or b.output_limit>v_output_limit then
      raise exception 'Objective budget exceeds platform bounds' using errcode='23505';
    end if;
  elsif b.input_limit is distinct from v_input_limit or b.output_limit is distinct from v_output_limit then
    raise exception 'Objective budget profile changed' using errcode='23505';
  end if;

  route_digest:=encode(sha256(convert_to(p_route::text,'UTF8')),'hex');
  profile_digest:=encode(sha256(convert_to(p_profile::text,'UTF8')),'hex');
  select * into prior from private.local_prompt_reservations
    where run_id=p_id and node=p_node for update;
  if found then
    -- A replacement worker/fence may adopt the exact same measured prompt.
    -- Preserve the original reservation identity and never charge it twice.
    -- Any changed payload, route, profile or token count is a new request and
    -- cannot reuse the original node reservation.
    if (prior.root_id,prior.prompt_digest,prior.route_digest,
        prior.profile_digest,prior.route,prior.profile,prior.input_tokens,prior.output_tokens)
      is distinct from
       (root,p_prompt_digest,route_digest,profile_digest,p_route,p_profile,
        p_input_tokens,p_output_tokens) then
      raise exception 'Prompt reservation replay changed' using errcode='23505';
    end if;
    return jsonb_build_object('root_id',root,'prompt_digest',prior.prompt_digest,
      'route_digest',prior.route_digest,'profile_digest',prior.profile_digest,
      'input_tokens',prior.input_tokens,'output_tokens',prior.output_tokens,
      'input_reserved',b.input_reserved,'output_reserved',b.output_reserved,
      'input_limit',b.input_limit,'output_limit',b.output_limit,
      'route',prior.route,'profile',prior.profile);
  end if;

  update private.local_prompt_budgets set
    input_reserved=input_reserved+p_input_tokens,
    output_reserved=output_reserved+p_output_tokens
    where root_id=root
      and input_reserved<=input_limit-p_input_tokens
      and output_reserved<=output_limit-p_output_tokens
    returning * into b;
  if not found then
    raise exception 'Shared local prompt budget exhausted' using errcode='42501';
  end if;

  insert into private.local_prompt_reservations(
    run_id,node,root_id,worker_id,fence,prompt_digest,route_digest,profile_digest,
    route,profile,input_tokens,output_tokens
  ) values (
    p_id,p_node,root,p_worker,p_fence,p_prompt_digest,route_digest,profile_digest,
    p_route,p_profile,p_input_tokens,p_output_tokens
  );
  return jsonb_build_object('root_id',root,'prompt_digest',p_prompt_digest,
    'route_digest',route_digest,'profile_digest',profile_digest,
    'input_tokens',p_input_tokens,'output_tokens',p_output_tokens,
    'input_reserved',b.input_reserved,'output_reserved',b.output_reserved,
    'input_limit',b.input_limit,'output_limit',b.output_limit,
    'route',p_route,'profile',p_profile);
end
$$;


-- Apply the same configured ceiling at route admission, before a queued model
-- reaches its exact prompt reservation. The two counters are overlapping views.
create or replace function private.submit_intelligence_route(
  p_workspace uuid,p_id uuid,p_prompt text,p_maximum integer,p_model text,p_route jsonb,
  p_binding text,p_evidence text,p_source uuid,p_source_digest text,p_decision text,
  p_seconds integer,p_consent boolean,p_tree_limit integer,p_revision integer,p_hosted_tokens integer
) returns jsonb language plpgsql security definer set search_path='' as $fn$
declare
  t private.route_roots%rowtype;
  root uuid:=p_id;
  hosted integer:=0;
  local_tokens integer:=0;
  payload jsonb;
  exact_grant jsonb;
  actor uuid:=auth.uid();
  prior private.route_decisions%rowtype;
  src jsonb;
  j private.durable_jobs%rowtype;
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor) or p_consent is distinct from true
    or p_id is null or p_seconds is null or p_seconds not between 30 and 300 then
    raise exception 'Forbidden' using errcode='42501';
  end if;
  perform pg_advisory_xact_lock(hashtextextended(p_id::text,0));
  select * into j from private.durable_jobs where id=p_id for update;
  if found then
    select * into prior from private.route_decisions where id=p_id;
    if not found or (j.actor_id,j.workspace_id,prior.decision,prior.model,prior.source_id,prior.binding)
      is distinct from (actor,p_workspace,p_decision,p_model,p_source,p_binding) or not (
        exists(select from private.local_ai_runs where id=p_id and prompt=p_prompt and max_output=p_maximum
          and model_route=p_route and expires_at>clock_timestamp()) or
        exists(select from private.gemini_chat_runs where id=p_id and prompt=p_prompt and max_output=p_maximum
          and p_route is null and expires_at>clock_timestamp())) then
      raise exception 'Decision conflict' using errcode='23505';
    end if;
  else
    if p_source is not null then
      src:=private.route_source(p_workspace,actor,p_source);
      if src is null or src->>'digest' is distinct from p_source_digest
        or (src->>'kind'='gemini_chat' and p_route is null) then
        raise exception 'Source changed' using errcode='42501';
      end if;
    end if;
    if src->'budget' is not null then
      root:=(src->'budget'->>'root_id')::uuid;
      select * into strict t from private.route_roots where root_id=root for update;
      if t.revision is distinct from p_revision or t.hosted_limit is distinct from p_tree_limit
        or t.expires_at<=clock_timestamp() or t.revision>=16 then
        raise exception 'Preview expired' using errcode='40001';
      end if;
    elsif p_revision is distinct from 0 then
      raise exception 'Source changed' using errcode='40001';
    end if;

    if p_route is null then
      payload:=private.hosted_objective_payload(p_prompt);
      hosted:=p_hosted_tokens;
      if payload is null or payload->>'root' is distinct from p_id::text
        or hosted is null or hosted<2
        or payload->'aggregate_total_limit' is distinct from to_jsonb(hosted) then
        raise exception 'Missing root allocation' using errcode='42501';
      end if;
      perform 1 from private.ai_gemini_owner_connections
        where user_id=actor and workspace_id=p_workspace for share;
      if p_evidence is null or not exists(
        select from jsonb_array_elements(private.route_models(p_workspace)) m
        where m->>'binding'=p_binding and m->>'model_id'=p_model and m->>'primary_model'='true'
      ) then
        raise exception 'Route changed' using errcode='42501';
      end if;
      perform public.submit_authorized_gemini(p_id,p_workspace,p_prompt,p_maximum,p_model,true);
    else
      local_tokens:=p_maximum+768;
      exact_grant:=private.graph_model_queued_grant(p_workspace,actor,p_id);
      if exact_grant is not null then
        if exact_grant->>'action' is distinct from 'local'
          or exact_grant->>'root_id' is distinct from root::text
          or exact_grant->>'review_digest' is distinct from p_decision
          or exact_grant->'selection'->>'prompt' is distinct from p_prompt
          or exact_grant->'selection'->'route' is distinct from p_route
          or (exact_grant->'selection'->>'max_output')::integer is distinct from p_maximum then
          raise exception 'Exact graph output allocation changed' using errcode='23505'; end if;
        local_tokens:=p_maximum;
      end if;
      if p_route->>'mode' is distinct from 'registered' or p_route->>'alias' is distinct from p_model
        or p_binding is not null or p_evidence is not null then
        raise exception 'Invalid deployment' using errcode='22023';
      end if;
      perform private.submit_local_ai_run_impl(p_id,p_workspace,'team',p_prompt,p_maximum,null);
      update private.local_ai_runs set model_route=p_route where id=p_id and model_route is null;
      if not found then raise exception 'Deployment conflict' using errcode='23505'; end if;
    end if;

    update private.durable_jobs set deadline=least(deadline,created_at+make_interval(secs=>p_seconds))
      where id=p_id and state='queued' and actor_id=actor and workspace_id=p_workspace
        and created_at>=transaction_timestamp() returning * into j;
    if not found then raise exception 'Decision conflict' using errcode='23505'; end if;

    insert into private.route_decisions(
      id,model,decision,binding,evidence,source_id,source_digest,grouped
    ) values(p_id,p_model,p_decision,p_binding,p_evidence,p_source,p_source_digest,true);

    if root=p_id then
      insert into private.route_roots(root_id,hosted_limit,expires_at)
        values(root,p_tree_limit,j.created_at+interval '1 hour');
    end if;
    update private.route_roots set revision=revision+1,
        hosted_reserved=hosted_reserved+hosted,
        local_output_reserved=local_output_reserved+local_tokens
      where root_id=root and revision=p_revision and revision<16
        and expires_at>j.deadline
        and hosted<=hosted_limit-hosted_reserved
        and local_tokens<=coalesce((select b.output_limit from private.local_prompt_budgets b
          where b.root_id=root),5120)-greatest(local_output_reserved,
          coalesce((select b.output_reserved from private.local_prompt_budgets b where b.root_id=root),0))
      returning * into t;
    if not found then raise exception 'Shared budget exhausted' using errcode='42501'; end if;

    insert into private.route_legs(id,root_id,revision,hosted_tokens,local_output)
      values(p_id,root,t.revision,hosted,local_tokens);
  end if;

  select b.* into t from private.route_legs l
    join private.route_roots b using(root_id) where l.id=p_id;
  return jsonb_build_object('budget',private.route_budget_view(to_jsonb(t)),'id',j.id,
    'workspace_id',j.workspace_id,'actor_id',j.actor_id,'kind',j.kind,
    'state',j.state,'deadline',j.deadline,'decision',p_decision);
end
$fn$;

commit;
