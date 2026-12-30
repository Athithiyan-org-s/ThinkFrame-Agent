-- Immutable revisions extend the existing route root, not the execution queue.
-- A plan acceptance never grants execution or transfers hosted context.
begin;

alter table private.route_roots
  add column graph_revision integer not null default 0 check(graph_revision between 0 and 8),
  add column graph_planner_digest text check(graph_planner_digest is null or graph_planner_digest ~ '^[a-f0-9]{64}$'),
  add column graph_revisions jsonb not null default '[]'::jsonb,
  add column graph_proposals jsonb not null default '[]'::jsonb,
  add column graph_observations jsonb not null default '[]'::jsonb,
  add column graph_adaptation_at timestamptz,
  add constraint graph_observation_bounds check(jsonb_typeof(graph_observations)='array'
    and jsonb_array_length(graph_observations)<=64 and octet_length(graph_observations::text)<=32768),
  add constraint graph_revision_history_bounds check(
    jsonb_typeof(graph_revisions)='array' and jsonb_array_length(graph_revisions)<=8
    and octet_length(graph_revisions::text)<=262144),
  add constraint graph_proposal_history_bounds check(
    jsonb_typeof(graph_proposals)='array' and jsonb_array_length(graph_proposals)<=16
    and octet_length(graph_proposals::text)<=524288);

create function private.graph_revision_capabilities(p_plan jsonb)
returns jsonb language sql immutable set search_path='' as $body$
  select coalesce(jsonb_agg(jsonb_strip_nulls(jsonb_build_object(
    'node',n->>'id','action',n->>'action','tool',n->>'tool','family',n->>'family',
    'max_output',n->'max_output')) order by ordinal),'[]'::jsonb)
  from jsonb_array_elements(p_plan->'tasks') with ordinality ordered(n,ordinal)
$body$;

create function private.graph_revision_erased_entry(p_entry jsonb,p_stamp timestamptz)
returns jsonb language sql immutable strict set search_path='' as $body$
  select (p_entry-array['plan','observation','alternatives'])||jsonb_build_object('payload_erased_at',p_stamp)
$body$;

create function private.graph_revision_history_guard() returns trigger
language plpgsql set search_path='' as $body$
declare entry record; replacement jsonb; stamp timestamptz:=clock_timestamp(); last_entry jsonb;
  root_workspace uuid; root_actor uuid;
begin
  -- The first existing planner binding also becomes revision one. Its source
  -- digest remains separate from the current revised-plan identity.
  if old.graph_plan is null and new.graph_plan is not null then
    if old.graph_revision<>0 or old.graph_revisions<>'[]'::jsonb
      or new.graph_revision<>0 or new.graph_revisions<>'[]'::jsonb then
      raise exception 'Initial graph revision conflict' using errcode='40001'; end if;
    select workspace_id,actor_id into root_workspace,root_actor from private.durable_jobs where id=new.root_id;
    new.graph_revision:=1;
    new.graph_planner_digest:=new.graph_digest;
    new.graph_revisions:=jsonb_build_array(jsonb_build_object(
      'schema','thinkframe.graph-revision.v1','root_id',new.root_id,'workspace_id',root_workspace,'actor_id',root_actor,
      'previous_revision',0,'revision',1,'previous_graph_digest',null,'graph_digest',new.graph_digest,
      'plan_digest',private.graph_model_payload_digest(new.graph_plan),'plan',new.graph_plan,
      'reason','initial_plan','proposing_agent',jsonb_build_object('kind','master_orchestrator','root_id',new.root_id),
      'changed_nodes','[]'::jsonb,'added_nodes',(select jsonb_agg(n->>'id') from jsonb_array_elements(new.graph_plan->'tasks') n),
      'removed_nodes','[]'::jsonb,'replacements','{}'::jsonb,
      'dependencies',(select jsonb_agg(jsonb_build_object('node',n->>'id','after',n->'after')) from jsonb_array_elements(new.graph_plan->'tasks') n),
      'capability_requirements',private.graph_revision_capabilities(new.graph_plan),
      'released_evidence','[]'::jsonb,'authorization_state',jsonb_build_object('plan_only',true,'carried_grants','[]'::jsonb),
      'partial_result',false,'created_at',stamp));
  elsif old.graph_plan is not null then
    if new.graph_planner_digest is distinct from old.graph_planner_digest then
      raise exception 'Planner evidence identity is immutable' using errcode='23505'; end if;
    if (new.graph_plan,new.graph_digest) is distinct from (old.graph_plan,old.graph_digest) then
      last_entry:=new.graph_revisions->(jsonb_array_length(new.graph_revisions)-1);
      if new.graph_plan is null or new.graph_revision<>old.graph_revision+1
        or jsonb_array_length(new.graph_revisions)<>jsonb_array_length(old.graph_revisions)+1
        or last_entry->>'root_id' is distinct from old.root_id::text
        or (last_entry->>'previous_revision')::integer is distinct from old.graph_revision
        or (last_entry->>'revision')::integer is distinct from new.graph_revision
        or last_entry->>'previous_graph_digest' is distinct from old.graph_digest
        or last_entry->>'graph_digest' is distinct from new.graph_digest
        or last_entry->'plan' is distinct from new.graph_plan
        or last_entry->>'plan_digest' is distinct from private.graph_model_payload_digest(new.graph_plan)
        or new.graph_digest is distinct from private.graph_model_payload_digest(jsonb_build_object('root_id',new.root_id,
          'revision',new.graph_revision,'previous_graph_digest',old.graph_digest,'plan',new.graph_plan)) then
        raise exception 'Immutable graph revision required' using errcode='40001'; end if;
    elsif new.graph_revision is distinct from old.graph_revision
      or jsonb_array_length(new.graph_revisions)<>jsonb_array_length(old.graph_revisions) then
      raise exception 'Graph revision does not change its plan' using errcode='40001';
    end if;
  end if;
  if jsonb_array_length(new.graph_revisions)<jsonb_array_length(old.graph_revisions)
    or jsonb_array_length(new.graph_proposals)<jsonb_array_length(old.graph_proposals) then
    raise exception 'Graph history is append-only' using errcode='23505'; end if;
  for entry in select value,ordinality from jsonb_array_elements(old.graph_revisions) with ordinality loop
    replacement:=new.graph_revisions->(entry.ordinality::integer-1);
    if replacement is distinct from entry.value and not (
      entry.value->>'payload_erased_at' is null and replacement->>'payload_erased_at' is not null
      and (replacement->>'payload_erased_at')::timestamptz<=stamp
      and replacement=private.graph_revision_erased_entry(entry.value,(replacement->>'payload_erased_at')::timestamptz)) then
      raise exception 'Graph revision history is immutable' using errcode='23505'; end if;
  end loop;
  for entry in select value,ordinality from jsonb_array_elements(old.graph_proposals) with ordinality loop
    replacement:=new.graph_proposals->(entry.ordinality::integer-1);
    if replacement is distinct from entry.value and not (
      entry.value->>'payload_erased_at' is null and replacement->>'payload_erased_at' is not null
      and (replacement->>'payload_erased_at')::timestamptz<=stamp
      and replacement=private.graph_revision_erased_entry(entry.value,(replacement->>'payload_erased_at')::timestamptz)) then
      raise exception 'Graph proposal history is immutable' using errcode='23505'; end if;
  end loop;
  if jsonb_array_length(new.graph_observations)<jsonb_array_length(old.graph_observations) then
    raise exception 'Graph observations are append-only' using errcode='23505'; end if;
  for entry in select value,ordinality from jsonb_array_elements(old.graph_observations) with ordinality loop
    if new.graph_observations->(entry.ordinality::integer-1) is distinct from entry.value then
      raise exception 'Graph observations are immutable' using errcode='23505'; end if;
  end loop;
  return new;
end
$body$;

-- Existing bound plans are recorded without replacing their plan, source or
-- admission counter. No reservation or execution grant is backfilled.
update private.route_roots r set graph_revision=1,graph_planner_digest=r.graph_digest,
  graph_revisions=jsonb_build_array(jsonb_build_object(
    'schema','thinkframe.graph-revision.v1','root_id',r.root_id,
    'workspace_id',(select workspace_id from private.durable_jobs where id=r.root_id),
    'actor_id',(select actor_id from private.durable_jobs where id=r.root_id),
    'previous_revision',0,'revision',1,'previous_graph_digest',null,'graph_digest',r.graph_digest,
    'plan_digest',private.graph_model_payload_digest(r.graph_plan),'plan',r.graph_plan,'reason','retained_initial_plan',
    'proposing_agent',jsonb_build_object('kind','master_orchestrator','root_id',r.root_id),
    'changed_nodes','[]'::jsonb,'added_nodes',(select jsonb_agg(n->>'id') from jsonb_array_elements(r.graph_plan->'tasks') n),
    'removed_nodes','[]'::jsonb,'replacements','{}'::jsonb,
    'dependencies',(select jsonb_agg(jsonb_build_object('node',n->>'id','after',n->'after')) from jsonb_array_elements(r.graph_plan->'tasks') n),
    'capability_requirements',private.graph_revision_capabilities(r.graph_plan),
    'released_evidence','[]'::jsonb,'authorization_state',jsonb_build_object('plan_only',true,'carried_grants','[]'::jsonb),
    'partial_result',false,'created_at',clock_timestamp()))
  where r.graph_plan is not null;
alter table private.route_roots add constraint graph_history_binding_complete check(
  (graph_plan is null and graph_revision=0 and graph_planner_digest is null and graph_revisions='[]'::jsonb)
  or (graph_plan is not null and graph_revision between 1 and 8 and graph_planner_digest is not null
    and graph_revision=jsonb_array_length(graph_revisions)));
create trigger route_graph_revision_history before update on private.route_roots
  for each row execute function private.graph_revision_history_guard();

-- Terminal job state alone is not evidence that a remote or model effect was
-- resolved. These checks retain every unresolved reservation conservatively.
create function private.graph_revision_job_unresolved(p_id uuid)
returns boolean language sql stable security definer set search_path='' as $body$
  select exists(select 1 from private.durable_jobs j where j.id=p_id and (
    j.state='reconciliation_required'
    or exists(select 1 from private.local_prompt_reservations p where p.run_id=j.id
      and p.dispatch_state in ('dispatched','uncertain'))
    or exists(select 1 from public.ai_free_quota_reservations q
      left join private.gemini_chat_runs g on g.id=q.request_id
      where (q.request_id=j.id or g.objective_root_id=j.id)
        and q.execution_state in ('claimed','ambiguous'))
    or j.state='succeeded' and j.kind='gemini_chat' and not exists(
      select 1 from public.ai_free_quota_reservations q join private.gemini_zero_cost_receipts receipt
        on receipt.request_id=q.request_id and receipt.id=q.reconciliation_id
          and receipt.account_id=q.account_id and receipt.credential_id=q.credential_id
          and (receipt.input_tokens,receipt.output_tokens,receipt.total_tokens)=(q.input_tokens,q.output_tokens,q.total_tokens)
      where q.request_id=j.id and q.execution_state='settled' and q.cost_status='zero_verified')))
$body$;

create function private.graph_revision_activation_blockers(p_root uuid)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare tree private.route_roots%rowtype; result jsonb:='[]'::jsonb;
begin
  select * into tree from private.route_roots where root_id=p_root;
  if tree.root_id is null then return jsonb_build_array('OBJECTIVE_UNAVAILABLE'); end if;
  if tree.stopped_at is not null then result:=result||jsonb_build_array('OBJECTIVE_CANCELLED'); end if;
  if tree.expires_at<=clock_timestamp() then result:=result||jsonb_build_array('OBJECTIVE_EXPIRED'); end if;
  if tree.graph_revision>=8 then result:=result||jsonb_build_array('PLAN_REVISION_LIMIT'); end if;
  if tree.revision>=16 then result:=result||jsonb_build_array('OBJECTIVE_ATTEMPT_LIMIT'); end if;
  if exists(select 1 from private.route_legs l join private.durable_jobs j on j.id=l.id
      where l.root_id=p_root and j.state in ('queued','running')) then
    result:=result||jsonb_build_array('ACTIVE_ATTEMPTS_REQUIRE_QUIESCENCE'); end if;
  if exists(select 1 from private.route_legs l where l.root_id=p_root
      and private.graph_revision_job_unresolved(l.id)) then
    result:=result||jsonb_build_array('UNCERTAIN_EFFECT_REQUIRES_RECONCILIATION'); end if;
  if exists(select 1 from private.route_legs l where l.root_id=p_root and l.graph_node='finish') then
    result:=result||jsonb_build_array('FINAL_ATTEMPT_ALREADY_BOUND'); end if;
  return result;
end
$body$;

create function private.graph_adaptation_observation(p_workspace uuid,p_actor uuid,p_root uuid,p_graph jsonb)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare tree private.route_roots%rowtype; node jsonb; observed jsonb:='[]'::jsonb; job private.durable_jobs%rowtype;
  item jsonb; retained boolean; source jsonb; grant_row jsonb; release_refs jsonb:='[]'::jsonb; budget jsonb; capabilities jsonb;
  local_routes jsonb; hosted_routes jsonb; payload jsonb; input_left integer; output_left integer; output_ceiling integer;
begin
  select r.* into strict tree from private.route_roots r join private.durable_jobs j on j.id=r.root_id
    where r.root_id=p_root and j.workspace_id=p_workspace and j.actor_id=p_actor;
  for node in select value from jsonb_array_elements(coalesce(p_graph->'nodes','[]'::jsonb)) loop
    select * into job from private.durable_jobs where id=(node->>'job_id')::uuid
      and workspace_id=p_workspace and actor_id=p_actor;
    retained:=job.id is null or case job.kind
      when 'local_chat' then exists(select 1 from private.local_ai_runs where id=job.id and expires_at>clock_timestamp())
      when 'gemini_chat' then exists(select 1 from private.gemini_chat_runs where id=job.id and expires_at>clock_timestamp())
      when 'neural_media' then exists(select 1 from private.neural_media where id=job.id and expires_at>clock_timestamp())
      when 'workflow_run' then exists(select 1 from private.tool_workflow_runs where id=job.id)
      else false end;
    source:=case when job.id is not null then private.route_source(p_workspace,p_actor,job.id) end;
    if source is not null then
      release_refs:=release_refs||jsonb_build_array(jsonb_build_object(
        'node',node->>'id','id',job.id,'digest',source->>'digest','kind',source->>'kind'));
    end if;
    grant_row:=private.graph_model_grant(p_root,node->>'id');
    item:=jsonb_build_object('id',node->>'id','action',node->>'action','state',node->>'state',
      'job_id',job.id,'attempt',job.attempt,'fence',job.fence,'error_code',job.error_code,
      'model_id',grant_row->'selection'->>'model_id','device',grant_row->'selection'->'route'->>'device_identity',
      'context_capacity',grant_row->'selection'->'context_profile'->'effective',
      'execution_state',node->>'execution_state','blocked_reason',node->>'blocked_reason',
      'resource_wait_reason',node->>'resource_wait_reason','authorization_required',node->'authorization_required',
      'retained',retained,'released',source is not null,
      'unresolved',case when job.id is null then false else private.graph_revision_job_unresolved(job.id) end,
      'pre_dispatch_failure',job.id is not null and job.state in ('failed','cancelled') and job.effect_started_at is null,
      'failure_class',case when job.id is not null and private.graph_revision_job_unresolved(job.id) then 'uncertain_effect'
        when not retained then 'retention_unavailable'
        when job.state in ('failed','cancelled') and job.effect_started_at is null then 'safe_pre_dispatch_failure'
        when job.state='failed' then 'settled_execution_failure'
        when job.state='cancelled' then 'cancelled'
        when node->>'resource_wait_reason' is not null then 'resource_wait'
        when node->>'blocked_reason' is not null then 'authorization_or_dependency_blocked' else null end);
    observed:=observed||jsonb_build_array(item);
  end loop;
  select input_limit-input_reserved,output_limit-output_reserved,output_limit into input_left,output_left,output_ceiling
    from private.local_prompt_budgets where root_id=p_root;
  budget:=jsonb_build_object('remaining_attempts',16-tree.revision,
    'local_input_remaining',coalesce(input_left,65536),
    'local_output_remaining',least(coalesce(output_ceiling,5120)-tree.local_output_reserved,coalesce(output_left,5120)),
    'hosted_tokens_remaining',tree.hosted_limit-tree.hosted_reserved);
  select coalesce(jsonb_agg(to_jsonb(candidate) order by candidate.model,candidate.device,candidate.route::text,candidate.context_profile::text),'[]'::jsonb)
    into local_routes from (
      select l.route->>'alias' as model,l.route as route,l.context_profile as context_profile,
        l.device,private.compute_free(l.device,l.identity,l.slots) as available
      from private.compute_listeners l where p_workspace=any(l.workspaces)
        and l.seen_at>clock_timestamp()-interval '45 seconds'
        and l.profile_at>clock_timestamp()-interval '45 seconds'
        and l.context_at>clock_timestamp()-interval '45 seconds'
        and l.context_profile is not null order by l.device limit 16
    ) candidate;
  select coalesce(jsonb_agg(m order by m->>'model_id'),'[]'::jsonb) into hosted_routes
    from jsonb_array_elements(private.route_models(p_workspace)) m
    where m->>'primary_model'='true';
  capabilities:=jsonb_build_object('local',local_routes,'gemini',hosted_routes);
  payload:=jsonb_build_object('graph_revision',tree.graph_revision,'graph_digest',tree.graph_digest,
    'nodes',observed,'released_evidence',release_refs,'budget',budget,'capabilities',capabilities,
    'activation_blockers',private.graph_revision_activation_blockers(p_root));
  return payload||jsonb_build_object('digest',private.graph_model_payload_digest(payload));
end
$body$;

create function public.read_graph_adaptation(p_workspace uuid,p_root uuid)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare actor uuid:=auth.uid(); tree private.route_roots%rowtype; graph jsonb; observation jsonb;
  proposals jsonb; allowed_actions text[];
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor) then
    raise exception 'Forbidden' using errcode='42501'; end if;
  select r.* into tree from private.route_roots r join private.durable_jobs j on j.id=r.root_id
    where r.root_id=p_root and j.workspace_id=p_workspace and j.actor_id=actor
      and r.graph_plan is not null for share of r;
  if not found then raise exception 'Bound graph unavailable' using errcode='42501'; end if;
  graph:=public.review_route_graph(p_workspace,p_root,false,null);
  if graph->>'state' is distinct from 'bound' then
    return jsonb_build_object('workspace_id',p_workspace,'actor_id',actor,'id',p_root,
      'graph_revision',tree.graph_revision,'graph_digest',tree.graph_digest,
      'state',graph->>'state','plan',null,'observation',null,'proposals','[]'::jsonb,'history','[]'::jsonb);
  end if;
  observation:=private.graph_adaptation_observation(p_workspace,actor,p_root,graph);
  select array_agg(distinct value->>'action') into allowed_actions
    from jsonb_array_elements(tree.graph_revisions->0->'plan'->'tasks');
  select coalesce(jsonb_agg(p||jsonb_build_object('status',case
    when exists(select 1 from jsonb_array_elements(tree.graph_revisions) r where r->>'proposal_id'=p->>'id') then 'accepted'
    when p->>'payload_erased_at' is not null then 'erased'
    when (p->>'expires_at')::timestamptz<=clock_timestamp() then 'expired'
    when p->>'previous_graph_digest' is distinct from tree.graph_digest then 'superseded'
    when p->>'observation_digest' is distinct from observation->>'digest' then 'observation_changed'
    else 'review_required' end) order by ordinal),'[]'::jsonb) into proposals
    from jsonb_array_elements(tree.graph_proposals) with ordinality ordered(p,ordinal);
  return jsonb_build_object('workspace_id',p_workspace,'actor_id',actor,'id',p_root,
    'state','bound','graph_revision',tree.graph_revision,'graph_digest',tree.graph_digest,
    'plan',tree.graph_plan,'allowed_actions',allowed_actions,'observation',observation,
    'proposals',proposals,'history',tree.graph_revisions,'graph',graph);
end
$body$;

revoke all on function private.graph_revision_capabilities(jsonb),private.graph_revision_erased_entry(jsonb,timestamptz),
  private.graph_revision_history_guard(),private.graph_revision_job_unresolved(uuid),
  private.graph_revision_activation_blockers(uuid),private.graph_adaptation_observation(uuid,uuid,uuid,jsonb)
  from public,anon,authenticated,service_role;
revoke all on function public.read_graph_adaptation(uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function public.read_graph_adaptation(uuid,uuid) to authenticated;

create function private.propose_graph_revision_impl(
  p_workspace uuid,p_root uuid,p_graph_digest text,p_revision integer,p_observation_digest text,
  p_plan jsonb,p_reason text,p_replacements jsonb,p_alternatives jsonb,p_agent jsonb
) returns jsonb language plpgsql security definer set search_path='' as $body$
declare actor uuid:=auth.uid(); tree private.route_roots%rowtype; graph jsonb; observation jsonb;
  validated jsonb; node jsonb; previous jsonb; added jsonb:='[]'::jsonb; changed jsonb:='[]'::jsonb;
  removed jsonb:='[]'::jsonb; dependencies jsonb:='[]'::jsonb; entry jsonb; proposal jsonb; prior jsonb;
  allowed_actions text[]; new_digest text; proposal_digest text; new_count integer:=0; output_sum integer:=0;
  stamp timestamptz:=clock_timestamp(); proposal_id uuid:=gen_random_uuid(); partial_result boolean;
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor)
    or p_revision is null or p_revision not between 1 and 7
    or coalesce(p_graph_digest,'') !~ '^[a-f0-9]{64}$'
    or coalesce(p_observation_digest,'') !~ '^[a-f0-9]{64}$'
    or p_reason is null or p_reason not in ('specialist_failure','capability_unavailable','dependency_failure',
      'context_changed','resource_changed','budget_changed','partial_results','owner_revision')
    or jsonb_typeof(p_replacements) is distinct from 'object' or octet_length(p_replacements::text)>2048
    or jsonb_typeof(p_alternatives) is distinct from 'array' or jsonb_array_length(p_alternatives)>15
    or octet_length(p_alternatives::text)>8192 or jsonb_typeof(p_agent) is distinct from 'object' then
    raise exception 'Invalid graph revision proposal' using errcode='22023'; end if;
  select r.* into tree from private.route_roots r join private.durable_jobs j on j.id=r.root_id
    where r.root_id=p_root and j.workspace_id=p_workspace and j.actor_id=actor
      and r.graph_requested and r.graph_digest=p_graph_digest and r.graph_revision=p_revision
      and r.stopped_at is null and r.expires_at>stamp for update of r;
  if not found then raise exception 'Graph revision changed or unavailable' using errcode='40001'; end if;
  validated:=private.reviewable_graph(p_plan::text);
  if validated is null or validated is distinct from p_plan or p_plan=tree.graph_plan then
    raise exception 'Bounded alternative graph required' using errcode='22023'; end if;
  graph:=public.review_route_graph(p_workspace,p_root,false,null);
  if graph->>'state' is distinct from 'bound' then raise exception 'Retained planner unavailable' using errcode='40001'; end if;
  observation:=private.graph_adaptation_observation(p_workspace,actor,p_root,graph);
  if observation->>'digest' is distinct from p_observation_digest then
    raise exception 'Objective observation changed' using errcode='40001'; end if;
  select array_agg(distinct value->>'action') into allowed_actions
    from jsonb_array_elements(tree.graph_revisions->0->'plan'->'tasks');
  allowed_actions:=array_append(coalesce(allowed_actions,'{}'::text[]),'local');
  if exists(select 1 from jsonb_array_elements(p_plan->'tasks') n where not n->>'action'=any(allowed_actions)) then
    raise exception 'Revision expands the original capability policy' using errcode='42501'; end if;
  for node in select value from jsonb_array_elements(p_plan->'tasks') loop
    select value into previous from jsonb_array_elements(tree.graph_plan->'tasks') where value->>'id'=node->>'id';
    if previous is null then
      if exists(select 1 from private.route_legs l where l.root_id=p_root and l.graph_node=node->>'id')
        or exists(select 1 from jsonb_array_elements(tree.graph_revisions) h,
          lateral jsonb_array_elements_text(h->'added_nodes') historical_id where historical_id=node->>'id') then
        raise exception 'Replacement requires a new immutable node identity' using errcode='23505'; end if;
      added:=added||jsonb_build_array(node->>'id');
    elsif previous is distinct from node then
      if exists(select 1 from private.route_legs l where l.root_id=p_root and l.graph_node=node->>'id') then
        raise exception 'Attempted node definitions are immutable' using errcode='23505'; end if;
      changed:=changed||jsonb_build_array(node->>'id');
    end if;
    dependencies:=dependencies||jsonb_build_array(jsonb_build_object('node',node->>'id','after',node->'after'));
    if not exists(select 1 from private.route_legs l where l.root_id=p_root and l.graph_node=node->>'id') then
      new_count:=new_count+1;
      if node->>'action'='local' then output_sum:=output_sum+(node->>'max_output')::integer; end if;
      if node->>'action'='gemini' and (observation->'budget'->>'hosted_tokens_remaining')::integer<=0 then
        raise exception 'Objective hosted budget exhausted' using errcode='22023'; end if;
    end if;
  end loop;
  for previous in select value from jsonb_array_elements(tree.graph_plan->'tasks') loop
    if not exists(select 1 from jsonb_array_elements(p_plan->'tasks') n where n->>'id'=previous->>'id') then
      removed:=removed||jsonb_build_array(previous->>'id');
    end if;
  end loop;
  if new_count>(observation->'budget'->>'remaining_attempts')::integer
    or output_sum>(observation->'budget'->>'local_output_remaining')::integer
    or output_sum>0 and (observation->'budget'->>'local_input_remaining')::integer<=0 then
    raise exception 'Alternative plan exceeds remaining root resources' using errcode='22023'; end if;
  if exists(select 1 from jsonb_each(p_replacements) r where jsonb_typeof(r.value)<>'string'
    or not removed ? r.key or not added ? (r.value#>>'{}'))
    or exists(select 1 from jsonb_each_text(p_replacements) r group by r.value having count(*)>1) then
    raise exception 'Invalid specialist replacement lineage' using errcode='22023'; end if;
  -- Proposed deployment alternatives are metadata, not accepted model routes.
  -- Every eventual operation still uses its own registry/tokenizer review.
  if exists(select 1 from jsonb_array_elements(p_alternatives) a where
    jsonb_typeof(a) is distinct from 'object' or a-array['node','action','model','device','reason']<>'{}'::jsonb
    or not exists(select 1 from jsonb_array_elements(p_plan->'tasks') n where n->>'id'=a->>'node')
    or coalesce(a->>'action','') not in ('local','gemini')
    or length(coalesce(a->>'model','')) not between 1 and 160
    or length(coalesce(a->>'reason','')) not between 1 and 120
    or (a->>'action'='local' and not exists(select 1 from jsonb_array_elements(observation->'capabilities'->'local') c
      where c->'route'->>'alias'=a->>'model' and c->>'device'=a->>'device'))
    or (a->>'action'='gemini' and not exists(select 1 from jsonb_array_elements(observation->'capabilities'->'gemini') c
      where c->>'model_id'=a->>'model'))) then
    raise exception 'Invalid alternative capability metadata' using errcode='22023'; end if;
  partial_result:=exists(select 1 from jsonb_array_elements_text(removed) r where not p_replacements ? r);
  new_digest:=private.graph_model_payload_digest(jsonb_build_object('root_id',p_root,
    'revision',p_revision+1,'previous_graph_digest',p_graph_digest,'plan',p_plan));
  -- Idempotence is the exact observation and candidate, not a caller-selected
  -- request ID. A retry never appends another copy or changes prior metadata.
  select p into prior from jsonb_array_elements(tree.graph_proposals) p
    where p->>'previous_graph_digest'=p_graph_digest and p->>'new_graph_digest'=new_digest
      and p->>'observation_digest'=p_observation_digest and p->>'reason'=p_reason
      and p->'replacements'=p_replacements and p->>'payload_erased_at' is null
      and (p->>'expires_at')::timestamptz>stamp limit 1;
  if prior is not null then return prior||jsonb_build_object('status','review_required'); end if;
  if jsonb_array_length(tree.graph_proposals)>=16 then raise exception 'Objective proposal limit reached' using errcode='22023'; end if;
  proposal:=jsonb_build_object('schema','thinkframe.graph-proposal.v1','id',proposal_id,
    'root_id',p_root,'workspace_id',p_workspace,'actor_id',actor,
    'previous_revision',p_revision,'revision',p_revision+1,'previous_graph_digest',p_graph_digest,
    'new_graph_digest',new_digest,'plan_digest',private.graph_model_payload_digest(p_plan),'plan',p_plan,
    'reason',p_reason,'proposing_agent',p_agent,'changed_nodes',changed,'added_nodes',added,
    'removed_nodes',removed,'replacements',p_replacements,
    'replacement_attempts',(select coalesce(jsonb_agg(jsonb_build_object('previous_node',r.key,'replacement_node',r.value,
      'previous_attempt_id',l.id,'attempt',j.attempt,'fence',j.fence,'state',j.state) order by r.key),'[]'::jsonb)
      from jsonb_each_text(p_replacements) r left join private.route_legs l on l.root_id=p_root and l.graph_node=r.key
        left join private.durable_jobs j on j.id=l.id),
    'dependencies',dependencies,
    'capability_requirements',private.graph_revision_capabilities(p_plan),'alternatives',p_alternatives,
    'released_evidence',observation->'released_evidence','observation_digest',p_observation_digest,
    'observation',observation,'partial_result',partial_result,
    'authorization_state',jsonb_build_object('plan_only',true,'carried_grants','[]'::jsonb,
      'renewal_required',(select jsonb_agg(n->>'id') from jsonb_array_elements(p_plan->'tasks') n
        where not exists(select 1 from private.route_legs l where l.root_id=p_root and l.graph_node=n->>'id'))),
    'created_at',stamp,'expires_at',least(tree.expires_at,stamp+interval '30 minutes'));
  proposal_digest:=private.graph_model_payload_digest(proposal);
  proposal:=proposal||jsonb_build_object('digest',proposal_digest);
  if octet_length((tree.graph_proposals||jsonb_build_array(proposal))::text)>524288 then
    raise exception 'Objective proposal storage capacity reached' using errcode='22023'; end if;
  update private.route_roots set graph_proposals=graph_proposals||jsonb_build_array(proposal) where root_id=p_root;
  return proposal||jsonb_build_object('status','review_required');
end
$body$;

create function public.propose_graph_revision(
  p_workspace uuid,p_root uuid,p_graph_digest text,p_revision integer,p_observation_digest text,
  p_plan jsonb,p_reason text,p_replacements jsonb,p_alternatives jsonb
) returns jsonb language sql security definer set search_path='' as $body$
  select private.propose_graph_revision_impl(p_workspace,p_root,p_graph_digest,p_revision,p_observation_digest,
    p_plan,p_reason,p_replacements,p_alternatives,jsonb_build_object('kind','authenticated_proposal','actor_id',auth.uid()))
$body$;

create function public.accept_graph_revision(
  p_workspace uuid,p_root uuid,p_graph_digest text,p_proposal uuid,p_proposal_digest text,p_consent boolean
) returns jsonb language plpgsql security definer set search_path='' as $body$
declare actor uuid:=auth.uid(); tree private.route_roots%rowtype; proposal jsonb; accepted jsonb; observation jsonb;
  graph jsonb; grant_row jsonb; grants jsonb:='[]'::jsonb; blockers jsonb; prior_revision integer;
  stamp timestamptz:=clock_timestamp(); source jsonb; receipt jsonb;
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor) or p_consent is distinct from true
    or coalesce(p_graph_digest,'') !~ '^[a-f0-9]{64}$'
    or coalesce(p_proposal_digest,'') !~ '^[a-f0-9]{64}$' or p_proposal is null then
    raise exception 'Exact plan acceptance required' using errcode='42501'; end if;
  select r.* into tree from private.route_roots r join private.durable_jobs j on j.id=r.root_id
    where r.root_id=p_root and j.workspace_id=p_workspace and j.actor_id=actor for update of r;
  if not found then raise exception 'Graph unavailable' using errcode='42501'; end if;
  select p into proposal from jsonb_array_elements(tree.graph_proposals) p where p->>'id'=p_proposal::text;
  if proposal is null or proposal->>'digest' is distinct from p_proposal_digest
    or proposal->>'previous_graph_digest' is distinct from p_graph_digest then
    raise exception 'Reviewed revision identity changed' using errcode='40001'; end if;
  select h into accepted from jsonb_array_elements(tree.graph_revisions) h where h->>'proposal_id'=p_proposal::text;
  if accepted is not null then
    return jsonb_build_object('workspace_id',p_workspace,'actor_id',actor,'id',p_root,
      'operation','accept_revision','proposal_id',p_proposal,'proposal_digest',p_proposal_digest,
      'previous_graph_digest',p_graph_digest,'graph_digest',accepted->>'graph_digest',
      'previous_revision',accepted->'previous_revision','graph_revision',accepted->'revision','state','accepted',
      'execution_authorized',false);
  end if;
  if tree.graph_digest is distinct from p_graph_digest
    or tree.graph_revision is distinct from (proposal->>'previous_revision')::integer
    or proposal->>'payload_erased_at' is not null or (proposal->>'expires_at')::timestamptz<=stamp then
    raise exception 'Revision expired or superseded' using errcode='40001'; end if;
  blockers:=private.graph_revision_activation_blockers(p_root);
  if blockers<>'[]'::jsonb then raise exception 'Revision activation blocked: %',blockers using errcode='40001'; end if;
  graph:=public.review_route_graph(p_workspace,p_root,false,null);
  if graph->>'state' is distinct from 'bound' then raise exception 'Retained planner unavailable' using errcode='40001'; end if;
  observation:=private.graph_adaptation_observation(p_workspace,actor,p_root,graph);
  if observation->>'digest' is distinct from proposal->>'observation_digest' then
    raise exception 'Observation changed; review a new exact proposal' using errcode='40001'; end if;
  -- Retained receipts are independently re-read at acceptance. Deletion or
  -- revoked membership cannot be repaired by copying evidence from a proposal.
  for receipt in select value from jsonb_array_elements(proposal->'released_evidence') loop
    source:=private.route_source(p_workspace,actor,(receipt->>'id')::uuid);
    if source is null or source->>'digest' is distinct from receipt->>'digest'
      or source->>'kind' is distinct from receipt->>'kind' then
      raise exception 'Released evidence changed or was deleted' using errcode='40001'; end if;
  end loop;
  for grant_row in select value from jsonb_array_elements(tree.graph_authorizations) loop
    if grant_row->>'graph_digest'=p_graph_digest and grant_row->>'revoked_at' is null then
      grant_row:=grant_row||jsonb_build_object('revoked_at',stamp);
    end if;
    grants:=grants||jsonb_build_array(grant_row);
  end loop;
  accepted:=(proposal-array['id','digest','new_graph_digest','expires_at','observation','alternatives'])||jsonb_build_object(
    'schema','thinkframe.graph-revision.v1','proposal_id',p_proposal,'proposal_digest',p_proposal_digest,
    'graph_digest',proposal->>'new_graph_digest','accepted_by',actor,'accepted_at',stamp);
  prior_revision:=tree.graph_revision;
  update private.route_roots set graph_plan=proposal->'plan',graph_digest=proposal->>'new_graph_digest',
    graph_revision=prior_revision+1,graph_revisions=graph_revisions||jsonb_build_array(accepted),
    graph_authorizations=grants,graph_scan_at=null where root_id=p_root and graph_digest=p_graph_digest;
  return jsonb_build_object('workspace_id',p_workspace,'actor_id',actor,'id',p_root,
    'operation','accept_revision','proposal_id',p_proposal,'proposal_digest',p_proposal_digest,
    'previous_graph_digest',p_graph_digest,'graph_digest',proposal->>'new_graph_digest',
    'previous_revision',prior_revision,'graph_revision',prior_revision+1,'state','accepted','execution_authorized',false);
end
$body$;
revoke all on function private.propose_graph_revision_impl(uuid,uuid,text,integer,text,jsonb,text,jsonb,jsonb,jsonb)
  from public,anon,authenticated,service_role;
revoke all on function public.propose_graph_revision(uuid,uuid,text,integer,text,jsonb,text,jsonb,jsonb),
  public.accept_graph_revision(uuid,uuid,text,uuid,text,boolean) from public,anon,authenticated,service_role;
grant execute on function public.propose_graph_revision(uuid,uuid,text,integer,text,jsonb,text,jsonb,jsonb),
  public.accept_graph_revision(uuid,uuid,text,uuid,text,boolean) to authenticated;

create function private.graph_adaptation_controller_scope(p_id uuid,p_worker uuid,p_fence bigint,p_root uuid)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare context jsonb;
begin
  if auth.role() is distinct from 'service_role' then raise exception 'Service role required' using errcode='42501'; end if;
  context:=private.read_tool_workflow_context_impl(p_id,p_worker,p_fence);
  if jsonb_typeof(context->'plan') is distinct from 'array' or jsonb_array_length(context->'plan')<>1
    or context->'plan'->0->>'tool' is distinct from 'graph_advance'
    or (context->'plan'->0->>'input')::jsonb is distinct from jsonb_build_object('root',p_root) then
    raise exception 'Internal graph controller scope required' using errcode='42501'; end if;
  perform 1 from private.route_roots r join private.durable_jobs j on j.id=r.root_id
    where r.root_id=p_root and j.workspace_id=(context->>'workspace_id')::uuid
      and j.actor_id=(context->>'actor_id')::uuid and r.stopped_at is null and r.expires_at>clock_timestamp();
  if not found then raise exception 'Graph unavailable' using errcode='42501'; end if;
  return context;
end
$body$;

create function public.read_graph_adaptation_context(p_id uuid,p_worker uuid,p_fence bigint,p_root uuid)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare context jsonb; result jsonb; used_ids jsonb;
  prior_actor text:=current_setting('request.jwt.claim.sub',true);
begin
  context:=private.graph_adaptation_controller_scope(p_id,p_worker,p_fence,p_root);
  perform set_config('request.jwt.claim.sub',context->>'actor_id',true);
  result:=public.read_graph_adaptation((context->>'workspace_id')::uuid,p_root);
  if result->>'state'='bound' then
    select coalesce(jsonb_agg(distinct node),'[]'::jsonb) into used_ids
      from private.route_roots r,lateral jsonb_array_elements(r.graph_revisions) h,
        lateral jsonb_array_elements_text(h->'added_nodes') node where r.root_id=p_root;
    update private.route_roots set graph_adaptation_at=clock_timestamp() where root_id=p_root;
    result:=(result-array['history','proposals','graph'])||jsonb_build_object('used_node_ids',used_ids,
      'observed',(select exists(select 1 from private.route_roots r,lateral jsonb_array_elements(r.graph_observations) o
        where r.root_id=p_root and o->>'digest'=result->'observation'->>'digest')));
  end if;
  perform set_config('request.jwt.claim.sub',coalesce(prior_actor,''),true);
  return result;
exception when others then
  perform set_config('request.jwt.claim.sub',coalesce(prior_actor,''),true); raise;
end
$body$;

create function public.record_graph_adaptation(
  p_id uuid,p_worker uuid,p_fence bigint,p_root uuid,p_graph_digest text,p_revision integer,
  p_observation_digest text,p_plan jsonb,p_reason text,p_replacements jsonb,p_alternatives jsonb
) returns jsonb language plpgsql security definer set search_path='' as $body$
declare context jsonb; tree private.route_roots%rowtype; result jsonb; graph jsonb; observation jsonb;
  workspace uuid; actor uuid; stamp timestamptz:=clock_timestamp();
  prior_actor text:=current_setting('request.jwt.claim.sub',true);
begin
  context:=private.graph_adaptation_controller_scope(p_id,p_worker,p_fence,p_root);
  workspace:=(context->>'workspace_id')::uuid; actor:=(context->>'actor_id')::uuid;
  perform set_config('request.jwt.claim.sub',actor::text,true);
  select * into tree from private.route_roots where root_id=p_root for update;
  if tree.graph_revision is distinct from p_revision or tree.graph_digest is distinct from p_graph_digest then
    raise exception 'Graph observation superseded' using errcode='40001'; end if;
  if exists(select 1 from jsonb_array_elements(tree.graph_observations) o where o->>'digest'=p_observation_digest) then
    result:=jsonb_build_object('root_id',p_root,'graph_digest',p_graph_digest,'observation_digest',p_observation_digest,'state','already_observed');
  else
    if jsonb_array_length(tree.graph_observations)>=64 then raise exception 'Observation limit reached' using errcode='22023'; end if;
    graph:=public.review_route_graph(workspace,p_root,false,null);
    observation:=private.graph_adaptation_observation(workspace,actor,p_root,graph);
    if observation->>'digest' is distinct from p_observation_digest then
      raise exception 'Graph observation changed' using errcode='40001'; end if;
    if p_plan is not null then
      begin
        result:=private.propose_graph_revision_impl(workspace,p_root,p_graph_digest,p_revision,p_observation_digest,
          p_plan,p_reason,p_replacements,p_alternatives,jsonb_build_object('kind','master_orchestrator',
            'root_id',p_root,'controller_id',p_id,'worker_id',p_worker,'fence',p_fence));
      exception when invalid_parameter_value then
        -- A bounded candidate rejected by graph/resource validation is an
        -- observation, not a reason to spin another controller or relax policy.
        result:=null;
      end;
    end if;
    update private.route_roots set graph_observations=graph_observations||jsonb_build_array(jsonb_build_object(
      'digest',p_observation_digest,'graph_digest',p_graph_digest,'revision',p_revision,
      'controller_id',p_id,'worker_id',p_worker,'fence',p_fence,'created_at',stamp,
      'outcome',case when result is null then 'no_safe_alternative' else 'proposal_created' end,'proposal_id',result->>'id')),
      graph_adaptation_at=stamp where root_id=p_root;
    result:=jsonb_build_object('root_id',p_root,'graph_digest',p_graph_digest,'observation_digest',p_observation_digest,
      'state',case when result is null then 'observed' else 'proposed' end,'proposal_id',result->>'id');
  end if;
  perform set_config('request.jwt.claim.sub',coalesce(prior_actor,''),true);
  return result;
exception when others then
  perform set_config('request.jwt.claim.sub',coalesce(prior_actor,''),true); raise;
end
$body$;
revoke all on function private.graph_adaptation_controller_scope(uuid,uuid,bigint,uuid)
  from public,anon,authenticated,service_role;
revoke all on function public.read_graph_adaptation_context(uuid,uuid,bigint,uuid),
  public.record_graph_adaptation(uuid,uuid,bigint,uuid,text,integer,text,jsonb,text,jsonb,jsonb)
  from public,anon,authenticated,service_role;
grant execute on function public.read_graph_adaptation_context(uuid,uuid,bigint,uuid),
  public.record_graph_adaptation(uuid,uuid,bigint,uuid,text,integer,text,jsonb,text,jsonb,jsonb) to service_role;

-- The existing fair scanner also admits a bounded observer pass for blocked
-- objectives. Unchanged observations do not enqueue another controller.
alter function private.graph_node_auto_eligible(uuid,jsonb,boolean) rename to graph_node_auto_eligible_before_adaptation;
revoke all on function private.graph_node_auto_eligible_before_adaptation(uuid,jsonb,boolean)
  from public,anon,authenticated,service_role;
create function private.graph_node_auto_eligible(p_root uuid,p_node jsonb,p_tools_enabled boolean)
returns boolean language plpgsql security definer set search_path='' as $body$
declare tree private.route_roots%rowtype; workspace uuid; actor uuid; graph jsonb; observation jsonb;
begin
  if private.graph_node_auto_eligible_before_adaptation(p_root,p_node,p_tools_enabled) then return true; end if;
  if not (coalesce(p_node->>'state' in ('failed','blocked','unavailable'),false)
    or p_node->>'resource_wait_reason' is not null
    or p_node->>'blocked_reason' in ('LOCAL_MODEL_CONTRACT_UNAVAILABLE','GEMINI_ELIGIBILITY_UNAVAILABLE',
      'GEMINI_WORKER_UNAVAILABLE','MODEL_DEPENDENCIES_CHANGED')) then return false; end if;
  select * into tree from private.route_roots where root_id=p_root;
  select workspace_id,actor_id into workspace,actor from private.durable_jobs where id=p_root;
  if tree.root_id is null or tree.stopped_at is not null or tree.expires_at<=clock_timestamp()
    or tree.graph_revision>=8 or jsonb_array_length(tree.graph_proposals)>=16
    or jsonb_array_length(tree.graph_observations)>=64
    or tree.graph_adaptation_at>clock_timestamp()-interval '30 seconds'
    or not private.job_actor_allowed(workspace,actor) then return false; end if;
  graph:=public.review_route_graph(workspace,p_root,false,null);
  if graph->>'state' is distinct from 'bound' then return false; end if;
  observation:=private.graph_adaptation_observation(workspace,actor,p_root,graph);
  return not exists(select 1 from jsonb_array_elements(tree.graph_observations) o where o->>'digest'=observation->>'digest');
end
$body$;
revoke all on function private.graph_node_auto_eligible(uuid,jsonb,boolean) from public,anon,authenticated,service_role;

-- Replace only the original projection beneath all dispatch, cancellation,
-- media and exact model wrappers. Released dependency checks stay unchanged.
create or replace function private.review_route_graph_before_dispatch_guards(
  p_workspace uuid,p_root uuid,p_bind boolean default false,p_digest text default null
) returns jsonb language plpgsql security definer set search_path='' as $fn$
declare
  actor uuid:=auth.uid();
  t private.route_roots%rowtype;
  q private.durable_jobs%rowtype;
  src jsonb;
  plan jsonb;
  digest text;
  status text;
  nodes jsonb:='[]';
  node jsonb;
  leg uuid;
  leg_state text;
  deps text[];
  dep text;
  dep_leg uuid;
  dep_state text;
  dep_src jsonb;
  sources jsonb;
  skipped jsonb;
  unavailable jsonb;
  node_states jsonb:='{}'::jsonb;
  node_ready boolean;
  final_node boolean;
  node_state text;
  dependencies_ready boolean;
  dependencies_blocked boolean;
  dependencies_skipped boolean;
  condition jsonb;
  condition_source jsonb;
  condition_value text;
  condition_met boolean;
  first_source uuid;
begin
  if actor is null or p_bind is null or not private.job_actor_allowed(p_workspace,actor)
    then raise exception 'Forbidden' using errcode='42501'; end if;
  select j.* into q from private.durable_jobs j join private.route_roots r on r.root_id=j.id
    where j.id=p_root and j.workspace_id=p_workspace and j.actor_id=actor and j.kind='local_chat'
      and r.graph_requested;
  if not found then raise exception 'Graph unavailable' using errcode='42501'; end if;
  if p_bind then
    select * into strict t from private.route_roots where root_id=p_root for update;
  else
    select * into strict t from private.route_roots where root_id=p_root;
  end if;
  src:=private.route_source(p_workspace,actor,p_root);
  if t.stopped_at is not null or t.expires_at<=clock_timestamp() then
    status:='closed';
  elsif src is null then
    status:=case when q.state in ('queued','running') then 'planning' else 'unavailable' end;
  else
    digest:=src->>'digest';
    if t.graph_plan is not null then
      if t.graph_planner_digest is distinct from digest then status:='unavailable';
      else plan:=t.graph_plan; digest:=t.graph_digest; status:='bound'; end if;
    else
      plan:=private.reviewable_graph(q.result->>'text');
      if plan is not null and exists(
        select 1 from jsonb_array_elements(plan->'tasks') n where n->>'action'='gemini'
      ) and not exists(select 1 from private.local_ai_runs r where r.id=p_root
        and left(r.prompt,128) like E'THINKFRAME PRIVATE GRAPH PLAN:\nAllowed actions: local, gemini%') then
        plan:=null;
      end if;
      if plan is not null and exists(
        select 1 from jsonb_array_elements(plan->'tasks') n where n->>'action'='tool'
      ) and not exists(select 1 from private.local_ai_runs r where r.id=p_root
        and left(r.prompt,128) like E'THINKFRAME PRIVATE GRAPH PLAN:\nAllowed actions: %tool%') then
        plan:=null;
      end if;
      if plan is not null and exists(
        select 1 from jsonb_array_elements(plan->'tasks') n where n->>'action'='knowledge'
      ) and not exists(select 1 from private.local_ai_runs r where r.id=p_root
        and left(r.prompt,128) like E'THINKFRAME PRIVATE GRAPH PLAN:\nAllowed actions: %knowledge%') then
        plan:=null;
      end if;
      if plan is not null and exists(
        select 1 from jsonb_array_elements(plan->'tasks') n where n->>'action'='media'
      ) and not exists(select 1 from private.local_ai_runs r where r.id=p_root
        and left(r.prompt,128) like E'THINKFRAME PRIVATE GRAPH PLAN:\nAllowed actions: %media%') then
        plan:=null;
      end if;
      status:=case when plan is null then 'invalid' else 'review' end;
    end if;
  end if;
  if p_bind then
    if status not in ('review','bound') or p_digest is null or p_digest is distinct from digest
      or (status='review' and t.revision<>1) then
      raise exception 'Plan changed or unavailable' using errcode='23505';
    end if;
    if status='review' then
      update private.route_roots set graph_plan=plan,graph_digest=digest where root_id=p_root;
      status:='bound';
    end if;
  end if;

  if status in ('review','bound') then
    for node in select value from jsonb_array_elements(plan->'tasks') loop
      select coalesce(array_agg(value),'{}'::text[]) into deps
        from jsonb_array_elements_text(node->'after');
      sources:='[]'::jsonb;
      skipped:='[]'::jsonb;
      unavailable:='[]'::jsonb;
      dependencies_ready:=true;
      dependencies_blocked:=false;
      dependencies_skipped:=false;

      if cardinality(deps)=0 then
        dep_src:=private.route_source(p_workspace,actor,p_root);
        if dep_src is null then
          dependencies_ready:=false;
        else
          sources:=jsonb_build_array(jsonb_build_object('node','planner','id',p_root,
            'digest',dep_src->>'digest','kind',dep_src->>'kind','excerpt',left(dep_src->>'excerpt',240)));
        end if;
      else
        foreach dep in array deps loop
          dep_state:=node_states->>dep;
          if dep_state='released' then
            select l.id into dep_leg from private.route_legs l
              where l.root_id=p_root and l.graph_node=dep;
            dep_src:=case when dep_leg is null then null
              else private.route_source(p_workspace,actor,dep_leg) end;
            if dep_src is null then
              dependencies_blocked:=true;
            else
              sources:=sources||jsonb_build_array(jsonb_build_object('node',dep,'id',dep_leg,
                'digest',dep_src->>'digest','kind',dep_src->>'kind','excerpt',left(dep_src->>'excerpt',240)));
            end if;
          elsif dep_state='skipped' then
            dependencies_skipped:=true;
            skipped:=skipped||jsonb_build_array(dep);
          elsif dep_state in ('failed','blocked','unavailable','closed') then
            if node->>'id'='finish' then
              unavailable:=unavailable||jsonb_build_array(dep);
            else
              dependencies_blocked:=true;
            end if;
          else
            dependencies_ready:=false;
          end if;
          dep_leg:=null;
        end loop;
      end if;

      condition_met:=true;
      condition:=node->'when';
      if condition is not null then
        select value into condition_source from jsonb_array_elements(sources)
          where value->>'node'=condition->>'node';
        if condition_source is null then
          condition_met:=false;
        elsif condition->>'op'='exists' then
          condition_met:=true;
        else
          condition_value:=case when condition->>'field'='kind'
            then condition_source->>'kind' else condition_source->>'excerpt' end;
          condition_met:=case condition->>'op'
            when 'equals' then condition_value=condition->>'value'
            when 'not_equals' then condition_value is distinct from condition->>'value'
            when 'contains' then position(condition->>'value' in coalesce(condition_value,''))>0
            when 'not_contains' then position(condition->>'value' in coalesce(condition_value,''))=0
            else false end;
        end if;
      end if;

      select l.id,j.state into leg,leg_state from private.route_legs l
        left join private.durable_jobs j on j.id=l.id and j.workspace_id=p_workspace and j.actor_id=actor
        where l.root_id=p_root and l.graph_node=node->>'id';
      final_node:=node->>'id'='finish';
      if leg is not null then
        if private.route_source(p_workspace,actor,leg) is not null then
          node_state:='released';
        elsif leg_state in ('failed','cancelled','reconciliation_required') then
          node_state:=case when leg_state='reconciliation_required' then 'blocked' else 'failed' end;
        elsif leg_state in ('queued','running') then
          node_state:=leg_state;
        else
          node_state:='unavailable';
        end if;
        node_ready:=false;
      elsif dependencies_blocked and not final_node then
        node_state:='blocked';
        node_ready:=false;
      elsif not dependencies_ready then
        node_state:='waiting';
        node_ready:=false;
      elsif not condition_met or (dependencies_skipped and not final_node) then
        node_state:='skipped';
        node_ready:=false;
      elsif final_node and (dependencies_skipped or jsonb_array_length(unavailable)>0)
          and jsonb_array_length(sources)=0 then
        dep_src:=private.route_source(p_workspace,actor,p_root);
        if dep_src is null then
          node_state:='blocked';
          node_ready:=false;
        else
          sources:=jsonb_build_array(jsonb_build_object('node','planner','id',p_root,
            'digest',dep_src->>'digest','kind',dep_src->>'kind','excerpt',left(dep_src->>'excerpt',240)));
          node_state:='ready';
          node_ready:=status='bound';
        end if;
      else
        node_state:='ready';
        node_ready:=status='bound';
      end if;

      first_source:=case when jsonb_array_length(sources)>0
        then (sources->0->>'id')::uuid else null end;
      nodes:=nodes||jsonb_build_array(node||jsonb_build_object(
        'job_id',leg,'state',node_state,'ready',node_ready,'source_id',first_source,
        'dependency_sources',sources,'skipped_dependencies',skipped,
        'unavailable_dependencies',unavailable,
        'join_released',jsonb_array_length(sources)>1));
      node_states:=node_states||jsonb_build_object(node->>'id',node_state);
    end loop;
  end if;
  return jsonb_build_object('workspace_id',p_workspace,'actor_id',actor,'id',p_root,
    'state',status,'graph_digest',case when status in ('review','bound') then digest end,'nodes',nodes);
end
$fn$;

alter function public.review_route_graph(uuid,uuid,boolean,text) rename to review_route_graph_before_adaptive_revisions;
alter function public.review_route_graph_before_adaptive_revisions(uuid,uuid,boolean,text) set schema private;
revoke all on function private.review_route_graph_before_adaptive_revisions(uuid,uuid,boolean,text)
  from public,anon,authenticated,service_role;
create function public.review_route_graph(
  p_workspace uuid,p_root uuid,p_bind boolean default false,p_digest text default null
) returns jsonb language plpgsql security definer set search_path='' as $body$
declare report jsonb; tree private.route_roots%rowtype; final_node jsonb; outcome text; omitted boolean;
begin
  report:=private.review_route_graph_before_adaptive_revisions(p_workspace,p_root,p_bind,p_digest);
  select r.* into tree from private.route_roots r join private.durable_jobs j on j.id=r.root_id
    where r.root_id=p_root and j.workspace_id=p_workspace and j.actor_id=auth.uid();
  if not found then return report; end if;
  select value into final_node from jsonb_array_elements(coalesce(report->'nodes','[]'::jsonb)) where value->>'id'='finish';
  omitted:=exists(select 1 from jsonb_array_elements(tree.graph_revisions) h where h->>'partial_result'='true');
  outcome:=case
    when exists(select 1 from private.route_legs l where l.root_id=p_root and private.graph_revision_job_unresolved(l.id))
      then 'reconciliation_required'
    when tree.stopped_at is not null then 'cancelled'
    when tree.expires_at<=clock_timestamp() then 'expired'
    when final_node->>'state'='released' and omitted then 'partially_completed'
    when final_node->>'state'='failed' then 'failed'
    when report->>'objective_state' in ('partial','partially_completed') then 'partially_completed'
    when report->>'objective_state'='awaiting_reconciliation' then 'reconciliation_required'
    else report->>'objective_state' end;
  return report||jsonb_build_object('graph_revision',tree.graph_revision,'objective_state',outcome,
    'omitted_work',omitted,'revision_proposal_count',jsonb_array_length(tree.graph_proposals),
    'plan_authorization_is_execution_authorization',false);
end
$body$;
revoke all on function public.review_route_graph(uuid,uuid,boolean,text) from public,anon,authenticated,service_role;
grant execute on function public.review_route_graph(uuid,uuid,boolean,text) to authenticated;

-- Proposals have shorter private-payload retention than the root. Historic
-- identity and receipt digests survive erasure; erased plans cannot be revived.
create function private.erase_graph_revision_payloads(p_root uuid,p_removed uuid default null)
returns integer language plpgsql security definer set search_path='' as $body$
declare tree private.route_roots%rowtype; entry jsonb; revisions jsonb:='[]'::jsonb; proposals jsonb:='[]'::jsonb;
  stamp timestamptz:=clock_timestamp(); changed integer:=0; affected boolean;
begin
  select * into tree from private.route_roots where root_id=p_root for update;
  if not found then return 0; end if;
  for entry in select value from jsonb_array_elements(tree.graph_revisions) loop
    affected:=tree.expires_at<=stamp or p_removed=p_root or (p_removed is not null and exists(
      select 1 from jsonb_array_elements(coalesce(entry->'released_evidence','[]'::jsonb)) receipt where receipt->>'id'=p_removed::text));
    if entry->>'payload_erased_at' is null and coalesce(affected,false) then
      entry:=private.graph_revision_erased_entry(entry,stamp); changed:=changed+1;
    end if;
    revisions:=revisions||jsonb_build_array(entry);
  end loop;
  for entry in select value from jsonb_array_elements(tree.graph_proposals) loop
    affected:=tree.expires_at<=stamp or (entry->>'expires_at')::timestamptz<=stamp or p_removed=p_root
      or (p_removed is not null and exists(select 1 from jsonb_array_elements(coalesce(entry->'released_evidence','[]'::jsonb)) receipt
        where receipt->>'id'=p_removed::text));
    if entry->>'payload_erased_at' is null and coalesce(affected,false) then
      entry:=private.graph_revision_erased_entry(entry,stamp); changed:=changed+1;
    end if;
    proposals:=proposals||jsonb_build_array(entry);
  end loop;
  if changed>0 then update private.route_roots set graph_revisions=revisions,graph_proposals=proposals where root_id=p_root; end if;
  return changed;
end
$body$;

create function private.erase_graph_revisions_before_source_delete() returns trigger
language plpgsql security definer set search_path='' as $body$
declare target uuid;
begin
  for target in select r.root_id from private.route_roots r where r.graph_revision>0 and (
    r.root_id=old.id or exists(select 1 from jsonb_array_elements(r.graph_proposals||r.graph_revisions) h,
      lateral jsonb_array_elements(coalesce(h->'released_evidence','[]'::jsonb)) receipt
      where receipt->>'id'=old.id::text)) order by r.root_id loop
    perform private.erase_graph_revision_payloads(target,old.id);
  end loop;
  return old;
end
$body$;
create trigger erase_graph_revisions_before_job_delete before delete on private.durable_jobs
  for each row execute function private.erase_graph_revisions_before_source_delete();
create trigger erase_graph_revisions_before_media_delete before delete on private.neural_media
  for each row execute function private.erase_graph_revisions_before_source_delete();

alter function private.purge_expired_graph_model_payloads(integer) rename to purge_graph_model_payloads_before_revisions;
revoke all on function private.purge_graph_model_payloads_before_revisions(integer) from public,anon,authenticated,service_role;
create function private.purge_expired_graph_model_payloads(p_limit integer) returns integer
language plpgsql security definer set search_path='' as $body$
declare target uuid; changed integer;
begin
  if p_limit is null or p_limit not between 1 and 100 then raise exception 'Invalid retention batch' using errcode='22023'; end if;
  changed:=private.purge_graph_model_payloads_before_revisions(p_limit);
  for target in select r.root_id from private.route_roots r where r.graph_revision>0 and (
    r.expires_at<=clock_timestamp() and exists(select 1 from jsonb_array_elements(r.graph_revisions) h where h->>'payload_erased_at' is null)
    or exists(select 1 from jsonb_array_elements(r.graph_proposals) p where p->>'payload_erased_at' is null
      and (p->>'expires_at')::timestamptz<=clock_timestamp()))
    order by r.expires_at,r.root_id limit p_limit for update skip locked loop
    changed:=changed+private.erase_graph_revision_payloads(target);
  end loop;
  return changed;
end
$body$;
revoke all on function private.erase_graph_revision_payloads(uuid,uuid),
  private.erase_graph_revisions_before_source_delete(),private.purge_expired_graph_model_payloads(integer)
  from public,anon,authenticated,service_role;

commit;

