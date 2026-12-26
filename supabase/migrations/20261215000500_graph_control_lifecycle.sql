-- Extend the existing graph ledger: cancellation before admission, fair bounded
-- scans, and resource-wait presentation. Historical migrations are unchanged.
begin;

alter table private.route_roots
  add column graph_scan_at timestamptz,
  add column graph_cancellations jsonb not null default '[]'::jsonb,
  add constraint route_roots_graph_cancellations_check check(
    jsonb_typeof(graph_cancellations)='array'
    and jsonb_array_length(graph_cancellations)<=240
    and octet_length(graph_cancellations::text)<=65536);
create index route_roots_graph_scan_idx on private.route_roots(graph_scan_at nulls first,root_id)
  where graph_requested and graph_digest is not null and stopped_at is null;

create function private.graph_cancellation_history_immutable() returns trigger
language plpgsql set search_path='' as $body$
declare entry record;
begin
  if jsonb_array_length(new.graph_cancellations)<jsonb_array_length(old.graph_cancellations) then
    raise exception 'Graph cancellation history is append-only' using errcode='23505'; end if;
  for entry in select value,ordinality from jsonb_array_elements(old.graph_cancellations) with ordinality loop
    if new.graph_cancellations->(entry.ordinality::integer-1) is distinct from entry.value then
      raise exception 'Graph cancellation history is immutable' using errcode='23505'; end if;
  end loop;
  return new;
end
$body$;
revoke all on function private.graph_cancellation_history_immutable() from public,anon,authenticated,service_role;
create trigger route_roots_graph_cancellation_history before update of graph_cancellations on private.route_roots
  for each row execute function private.graph_cancellation_history_immutable();

create function private.graph_node_cancelled(p_root uuid,p_node text)
returns boolean language sql stable security definer set search_path='' as $body$
  select exists(select 1 from private.route_roots r,
    lateral jsonb_array_elements(r.graph_cancellations) c
    where r.root_id=p_root and c->>'graph_digest'=r.graph_digest and c->>'node'=p_node)
$body$;
revoke all on function private.graph_node_cancelled(uuid,text) from public,anon,authenticated,service_role;

alter function public.authorize_graph_nodes(uuid,uuid,text,text[],boolean) rename to authorize_graph_nodes_before_cancellation;
alter function public.authorize_graph_nodes_before_cancellation(uuid,uuid,text,text[],boolean) set schema private;
revoke all on function private.authorize_graph_nodes_before_cancellation(uuid,uuid,text,text[],boolean)
  from public,anon,authenticated,service_role;
create function public.authorize_graph_nodes(
  p_workspace uuid,p_root uuid,p_graph_digest text,p_nodes text[],p_consent boolean
) returns jsonb language plpgsql security definer set search_path='' as $body$
begin
  if auth.uid() is null or not private.job_actor_allowed(p_workspace,auth.uid()) then
    raise exception 'Forbidden' using errcode='42501'; end if;
  perform 1 from private.route_roots r join private.durable_jobs j on j.id=r.root_id
    where r.root_id=p_root and j.workspace_id=p_workspace and j.actor_id=auth.uid()
      and r.graph_digest=p_graph_digest for update of r;
  if not found then raise exception 'Graph revision unavailable' using errcode='42501'; end if;
  if exists(select 1 from unnest(p_nodes) node where private.graph_node_cancelled(p_root,node)) then
    raise exception 'Cancelled nodes require a separately reviewed plan revision' using errcode='42501'; end if;
  return private.authorize_graph_nodes_before_cancellation(p_workspace,p_root,p_graph_digest,p_nodes,p_consent);
end
$body$;
revoke all on function public.authorize_graph_nodes(uuid,uuid,text,text[],boolean) from public,anon,authenticated,service_role;
grant execute on function public.authorize_graph_nodes(uuid,uuid,text,text[],boolean) to authenticated;

alter function private.graph_operation_dispatch_current(uuid,uuid,bigint) rename to graph_operation_dispatch_before_cancellation;
revoke all on function private.graph_operation_dispatch_before_cancellation(uuid,uuid,bigint) from public,anon,authenticated,service_role;
create function private.graph_operation_dispatch_current(p_id uuid,p_worker uuid,p_fence bigint)
returns boolean language plpgsql security definer set search_path='' as $body$
declare leg private.route_legs%rowtype;
begin
  if not private.graph_operation_dispatch_before_cancellation(p_id,p_worker,p_fence) then return false; end if;
  select * into leg from private.route_legs where id=p_id and graph_node is not null;
  if not found then return true; end if;
  return not private.graph_node_cancelled(leg.root_id,leg.graph_node);
end
$body$;
revoke all on function private.graph_operation_dispatch_current(uuid,uuid,bigint) from public,anon,authenticated,service_role;

create function public.cancel_reviewed_graph_nodes(
  p_workspace uuid,p_root uuid,p_graph_digest text,p_node text,p_branch boolean,p_consent boolean
) returns jsonb language plpgsql security definer set search_path='' as $body$
declare
  actor uuid:=auth.uid(); tree private.route_roots%rowtype; node jsonb; changed boolean;
  targets text[]:=array[p_node]; cancellations jsonb; receipts jsonb:='[]'::jsonb;
  job private.durable_jobs%rowtype; outcome text; stamp timestamptz:=clock_timestamp();
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor)
    or p_consent is distinct from true or p_branch is null
    or coalesce(p_node,'') !~ '^[a-z][a-z0-9_-]{0,15}$'
    or coalesce(p_graph_digest,'') !~ '^[a-f0-9]{64}$' then
    raise exception 'Invalid graph cancellation' using errcode='22023'; end if;
  select r.* into tree from private.route_roots r join private.durable_jobs j on j.id=r.root_id
    where r.root_id=p_root and j.workspace_id=p_workspace and j.actor_id=actor
      and r.graph_requested and r.graph_digest=p_graph_digest for update of r;
  if not found or not exists(select 1 from jsonb_array_elements(tree.graph_plan->'tasks') n where n->>'id'=p_node) then
    raise exception 'Graph node unavailable' using errcode='42501'; end if;
  if p_branch then
    loop
      changed:=false;
      for node in select value from jsonb_array_elements(tree.graph_plan->'tasks') loop
        if not(node->>'id'=any(targets)) and exists(
          select 1 from jsonb_array_elements_text(node->'after') dependency where dependency=any(targets)) then
          targets:=array_append(targets,node->>'id'); changed:=true;
        end if;
      end loop;
      exit when not changed;
    end loop;
    if p_node<>'finish' then targets:=array_remove(targets,'finish'); end if;
  end if;
  cancellations:=tree.graph_cancellations;
  for node in select value from jsonb_array_elements(tree.graph_plan->'tasks') with ordinality ordered(value,position)
      where value->>'id'=any(targets) order by position desc loop
    if not exists(select 1 from jsonb_array_elements(cancellations) c
        where c->>'graph_digest'=p_graph_digest and c->>'node'=node->>'id') then
      cancellations:=cancellations||jsonb_build_array(jsonb_build_object(
        'graph_digest',p_graph_digest,'node',node->>'id','actor_id',actor,'workspace_id',p_workspace,
        'requested_at',stamp,'branch_root',p_node));
    end if;
    -- The same revocation function remains the authority for every grant type.
    perform public.revoke_graph_node_authorization(p_workspace,p_root,p_graph_digest,node->>'id',true);
    select j.* into job from private.route_legs l join private.durable_jobs j on j.id=l.id
      where l.root_id=p_root and l.graph_node=node->>'id' and j.workspace_id=p_workspace and j.actor_id=actor;
    if found then
      if job.state in ('queued','running') then outcome:=public.cancel_durable_job(job.id,p_workspace);
      else outcome:=upper(job.state); end if;
      receipts:=receipts||jsonb_build_array(jsonb_build_object('node',node->>'id','job_id',job.id,'state',outcome));
    end if;
  end loop;
  update private.route_roots set graph_cancellations=cancellations where root_id=p_root;
  return jsonb_build_object('workspace_id',p_workspace,'actor_id',actor,'id',p_root,
    'graph_node',p_node,'graph_digest',p_graph_digest,
    'operation',case when p_branch then 'cancel_branch' else 'cancel_node' end,
    'state','cancel_requested','cancelled_nodes',to_jsonb(targets),'cancellations',receipts,
    'signal','Node admission is stopped. In-flight work still requires fenced settlement or reconciliation.');
end
$body$;
revoke all on function public.cancel_reviewed_graph_nodes(uuid,uuid,text,text,boolean,boolean)
  from public,anon,authenticated,service_role;
grant execute on function public.cancel_reviewed_graph_nodes(uuid,uuid,text,text,boolean,boolean) to authenticated;

alter function public.review_route_graph(uuid,uuid,boolean,text) rename to review_route_graph_before_control_lifecycle;
alter function public.review_route_graph_before_control_lifecycle(uuid,uuid,boolean,text) set schema private;
revoke all on function private.review_route_graph_before_control_lifecycle(uuid,uuid,boolean,text)
  from public,anon,authenticated,service_role;
create function public.review_route_graph(
  p_workspace uuid,p_root uuid,p_bind boolean default false,p_digest text default null
) returns jsonb language plpgsql security definer set search_path='' as $body$
declare
  report jsonb; tree private.route_roots%rowtype; node jsonb; nodes jsonb:='[]'::jsonb;
  active integer; recent integer; reason text; partial boolean:=false; unresolved boolean:=false;
  final_state text; running boolean:=false;
begin
  report:=private.review_route_graph_before_control_lifecycle(p_workspace,p_root,p_bind,p_digest);
  if report->>'state' not in ('review','bound') then return report; end if;
  select r.* into strict tree from private.route_roots r join private.durable_jobs j on j.id=r.root_id
    where r.root_id=p_root and j.workspace_id=p_workspace and j.actor_id=auth.uid();
  select count(*) into active from private.durable_jobs
    where workspace_id=p_workspace and actor_id=auth.uid() and kind='workflow_run' and state in ('queued','running');
  select count(*) into recent from private.tool_workflow_runs w
    where w.workspace_id=p_workspace and w.actor_id=auth.uid() and w.created_at>clock_timestamp()-interval '1 hour'
      and not exists(select 1 from jsonb_array_elements(w.plan) step where step->>'tool'='graph_advance');
  for node in select value from jsonb_array_elements(report->'nodes') loop
    reason:=null;
    if private.graph_node_cancelled(p_root,node->>'id') then
      node:=node||jsonb_build_object('ready',false,'cancellation_requested',true,
        'blocked_reason','NODE_CANCELLATION_REQUESTED');
      if node->>'job_id' is null then node:=node||jsonb_build_object('state','cancelled'); end if;
    elsif tree.stopped_at is not null or tree.expires_at<=clock_timestamp() then
      node:=node||jsonb_build_object('ready',false,'blocked_reason',case
        when tree.stopped_at is not null then 'OBJECTIVE_CANCELLED' else 'OBJECTIVE_EXPIRED' end);
    elsif node->>'ready'='true' and node->>'auto_authorized'='true' and node->>'action' in ('tool','knowledge') then
      if recent>=20 then reason:='WORKFLOW_RATE_LIMIT';
      elsif active>=3 then reason:='WORKFLOW_PROCESS_CAPACITY'; end if;
    end if;
    node:=node||jsonb_build_object('resource_wait_reason',reason);
    nodes:=nodes||jsonb_build_array(node);
    partial:=partial or coalesce(node->>'state' in ('failed','cancelled','unavailable'),false);
    unresolved:=unresolved or coalesce(node->>'execution_state'='reconciliation_required',false)
      or jsonb_array_length(coalesce(node->'uncertain_dependencies','[]'::jsonb))>0;
    running:=running or coalesce(node->>'execution_state' in ('queued','running'),false);
    if node->>'id'='finish' then final_state:=node->>'state'; end if;
  end loop;
  return report||jsonb_build_object('nodes',nodes,'objective_state',case
    when unresolved then 'reconciliation_required'
    when final_state='released' then case when partial then 'partially_completed' else 'completed' end
    when tree.stopped_at is not null then 'cancelled'
    when tree.expires_at<=clock_timestamp() then 'expired'
    when running then 'running'
    when final_state='cancelled' then 'cancelled'
    else report->>'objective_state' end);
end
$body$;
revoke all on function public.review_route_graph(uuid,uuid,boolean,text) from public,anon,authenticated,service_role;
grant execute on function public.review_route_graph(uuid,uuid,boolean,text) to authenticated;

-- One scanner, with an operation-specific read-only eligibility predicate.
-- Later exact operation contracts extend this predicate, never start a queue.
create function private.graph_node_auto_eligible(p_root uuid,p_node jsonb,p_tools_enabled boolean)
returns boolean language plpgsql security definer set search_path='' as $body$
declare tree private.route_roots%rowtype; definition jsonb; grant_row jsonb;
begin
  if p_node->>'ready' is distinct from 'true' or p_node->>'job_id' is not null
    or p_node->>'action' not in ('tool','knowledge')
    or (p_node->>'action'='tool' and not coalesce(p_tools_enabled,false))
    or private.graph_node_cancelled(p_root,p_node->>'id') then return false; end if;
  select * into tree from private.route_roots where root_id=p_root;
  if not found or tree.stopped_at is not null or tree.expires_at<=clock_timestamp() then return false; end if;
  select value into definition from jsonb_array_elements(tree.graph_plan->'tasks') where value->>'id'=p_node->>'id';
  if definition is null then return false; end if;
  select value into grant_row from jsonb_array_elements(tree.graph_authorizations) value
    where value->>'node'=p_node->>'id' and value->>'graph_digest'=tree.graph_digest
      and value->>'definition_digest'=encode(sha256(convert_to(definition::text,'UTF8')),'hex')
      and value->>'revoked_at' is null
    order by (value->>'approved_at')::timestamptz desc limit 1;
  if grant_row is null then return false; end if;
  return private.graph_authorization_current(p_root,p_node->>'id',grant_row->>'grant_digest',
    grant_row->>'definition_digest',(grant_row->>'workspace_id')::uuid,(grant_row->>'actor_id')::uuid);
end
$body$;
revoke all on function private.graph_node_auto_eligible(uuid,jsonb,boolean) from public,anon,authenticated,service_role;

-- The scanner replacement below retains the original admission implementation.
create or replace function public.enqueue_pending_graph_advances(p_tools_enabled boolean)
returns integer language plpgsql security definer set search_path='' as $body$
declare
  root record; graph jsonb; node jsonb; definition jsonb; grant_row jsonb;
  definition_digest text; ready_count integer; active_count integer; recent_count integer;
  controller_id uuid; plan jsonb; queued integer:=0;
  prior_actor text:=current_setting('request.jwt.claim.sub',true);
  prior_role text:=current_setting('request.jwt.claim.role',true);
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode='42501'; end if;
  for root in
    select r.root_id,r.graph_digest,r.graph_plan,r.graph_authorizations,r.stopped_at,r.expires_at,
      q.workspace_id,q.actor_id
    from private.route_roots r join private.durable_jobs q on q.id=r.root_id
    where r.graph_requested and r.graph_digest is not null and r.stopped_at is null
      and r.expires_at>clock_timestamp() and jsonb_array_length(r.graph_authorizations)>0
    order by r.graph_scan_at nulls first,r.root_id limit 100 for update of r skip locked
  loop
    update private.route_roots set graph_scan_at=clock_timestamp() where root_id=root.root_id;
    if not pg_try_advisory_xact_lock(hashtextextended(root.root_id::text,80415)) then continue; end if;
    if exists(
      select 1 from private.tool_workflow_runs w join private.durable_jobs j on j.id=w.id
      where w.workspace_id=root.workspace_id and w.actor_id=root.actor_id
        and j.kind='workflow_run' and j.state in ('queued','running')
        and jsonb_typeof(w.plan)='array' and w.plan->0->>'tool'='graph_advance'
        and (w.plan->0->>'input')::jsonb->>'root'=root.root_id::text
    ) then continue; end if;
    perform set_config('request.jwt.claim.sub',root.actor_id::text,true);
    perform set_config('request.jwt.claim.role','service_role',true);
    if not private.job_actor_allowed(root.workspace_id,root.actor_id) then continue; end if;
    graph:=public.review_route_graph(root.workspace_id,root.root_id,false,null);
    if graph->>'state' is distinct from 'bound' or graph->>'graph_digest' is distinct from root.graph_digest then
      continue; end if;
    ready_count:=0;
    for node in select value from jsonb_array_elements(graph->'nodes') loop
      if private.graph_node_auto_eligible(root.root_id,node,p_tools_enabled) then
        ready_count:=ready_count+1;
      end if;
    end loop;
    if ready_count=0 then continue; end if;
    select count(*) into active_count from private.durable_jobs
      where workspace_id=root.workspace_id and actor_id=root.actor_id
        and kind='workflow_run' and state in ('queued','running');
    if active_count>=3 then continue; end if;
    controller_id:=gen_random_uuid();
    plan:=jsonb_build_array(jsonb_build_object('id','advance','tool','graph_advance',
      'input',jsonb_build_object('root',root.root_id)::text));
    begin
      perform private.submit_tool_workflow_impl(controller_id,root.workspace_id,plan);
      queued:=queued+1;
    exception when sqlstate '22023' then
      if sqlerrm<>'Workflow capacity reached' then raise; end if;
    end;
  end loop;
  perform set_config('request.jwt.claim.sub',coalesce(prior_actor,''),true);
  perform set_config('request.jwt.claim.role',coalesce(prior_role,''),true);
  return queued;
end
$body$;
revoke all on function public.enqueue_pending_graph_advances(boolean) from public,anon,authenticated,service_role;
grant execute on function public.enqueue_pending_graph_advances(boolean) to service_role;



-- Controller wakeups retain occupied-slot limits without consuming or being
-- blocked by the separate hourly quota for user workflow operations.
create or replace function private.submit_tool_workflow_impl(p_id uuid,p_workspace uuid,p_plan jsonb)
returns jsonb language plpgsql security definer set search_path='' as $fn$
declare
  actor uuid:=auth.uid(); j private.durable_jobs%rowtype; r private.tool_workflow_runs%rowtype;
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor) then
    raise exception 'Forbidden' using errcode='42501'; end if;
  perform private.validate_tool_workflow_plan(p_plan);
  perform pg_advisory_xact_lock(hashtextextended(p_id::text,0));
  select * into r from private.tool_workflow_runs where id=p_id;
  if found then
    if (r.workspace_id,r.actor_id,r.plan) is distinct from (p_workspace,actor,p_plan) then
      raise exception 'Workflow conflict' using errcode='23505'; end if;
    select * into strict j from private.durable_jobs where id=p_id;
    return private.job_projection(j);
  end if;
  perform pg_advisory_xact_lock(hashtextextended(p_workspace::text||actor::text,3));
  if (p_plan->0->>'tool' is distinct from 'graph_advance' and (select count(*) from private.tool_workflow_runs w
      where w.workspace_id=p_workspace and w.actor_id=actor
        and w.created_at>clock_timestamp()-interval '1 hour'
        and not exists(select 1 from jsonb_array_elements(w.plan) step where step->>'tool'='graph_advance'))>=20)
    or (select count(*) from private.durable_jobs
        where workspace_id=p_workspace and actor_id=actor and kind='workflow_run'
          and state in ('queued','running'))>=4 then
    raise exception 'Workflow capacity reached' using errcode='22023'; end if;
  perform private.enqueue_durable_job_impl(p_id,p_workspace,actor,'workflow_run',p_id,
    clock_timestamp()+interval '5 minutes',3);
  insert into private.tool_workflow_runs(id,workspace_id,actor_id,plan)
    values(p_id,p_workspace,actor,p_plan);
  select * into strict j from private.durable_jobs where id=p_id;
  return private.job_projection(j);
end
$fn$;

-- Generic usage views expose only budget fields. They do not repeat private
-- graph plans, grants, cancellation history, prompt payloads or scan cursors.
create function private.route_budget_view(p_budget jsonb)
returns jsonb language sql immutable set search_path='' as $body$
  select case when jsonb_typeof(p_budget)='object' then coalesce((
    select jsonb_object_agg(key,value) from jsonb_each(p_budget)
    where key in ('root_id','revision','hosted_limit','hosted_reserved','local_output_reserved',
      'expires_at','stopped_at','graph_requested','graph_digest')),'{}'::jsonb) else null end
$body$;
revoke all on function private.route_budget_view(jsonb) from public,anon,authenticated,service_role;

create or replace function private.primary_route_source(w uuid,a uuid,s uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare current_id uuid:=s; expected text; item jsonb; released jsonb;
  tree private.route_roots%rowtype; parent_id uuid; hops integer:=0;
begin
  if s is null or not private.job_actor_allowed(w,a) then return null; end if;
  select t.* into tree from private.route_legs l join private.route_roots t using(root_id)
    where l.id=s and t.stopped_at is null and t.expires_at>clock_timestamp();
  if not found then
    -- Legacy standalone decisions remain usable only as the start of a fresh tree.
    if exists(select from private.route_decisions d where d.id=s and d.source_id is null and not d.grouped)
      and not exists(select from private.route_legs l where l.id=s) then
      return private.route_release(w,a,s);
    end if;
    return private.workflow_route_evidence(w,a,s);
  end if;
  loop
    hops:=hops+1;
    if hops>17 then return null; end if;
    item:=private.route_release(w,a,current_id);
    if item is null and expected is not null and exists(
        select from private.route_decisions d where d.id=tree.root_id and d.source_id=current_id) then
      item:=private.workflow_route_evidence(w,a,current_id);
      if item is null or item->>'digest' is distinct from expected then return null; end if;
      exit;
    end if;
    if item is null or (expected is not null and item->>'digest' is distinct from expected) then return null; end if;
    if current_id=s then released:=item; end if;
    select d.source_id,d.source_digest into parent_id,expected from private.route_decisions d
      where d.id=current_id;
    if not found then return null; end if;
    if not exists(select from private.route_legs l where l.id=current_id and l.root_id=tree.root_id) then
      if parent_id is not null or not exists(select from private.route_decisions
          where id=tree.root_id and source_id=current_id) then return null; end if;
    end if;
    exit when parent_id is null;
    current_id:=parent_id;
  end loop;
  return released||jsonb_build_object('budget',private.route_budget_view(to_jsonb(tree)));
end $$;
create or replace function public.intelligence_inventory(p_workspace uuid,p_hosted boolean,p_source uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid();
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor) then
    raise exception 'Forbidden' using errcode='42501'; end if;
  return jsonb_build_object('workspace_id',p_workspace,'actor_id',actor,
    'models',case when p_hosted then private.route_models(p_workspace) else '[]'::jsonb end,
    'source',private.route_source(p_workspace,actor,p_source),
    'local_active',(select count(*) from private.durable_jobs where workspace_id=p_workspace and actor_id=actor
      and kind='local_chat' and state in ('queued','running')),
    'hosted_active',(select count(*) from private.durable_jobs where workspace_id=p_workspace and actor_id=actor
      and kind='gemini_chat' and state in ('queued','running','reconciliation_required')),
    'history',(select coalesce(jsonb_agg(to_jsonb(h)),'[]'::jsonb) from (
      select d.id,d.model,d.source_id,d.peers,d.decision,q.created_at,q.available_at,q.deadline,q.kind,q.state,q.error_code,l.root_id,l.revision,l.hosted_tokens,l.local_output,private.route_budget_view(to_jsonb(t)) as budget
      from private.durable_jobs q join private.route_decisions d on d.id=q.id
      left join private.route_legs l on l.id=d.id left join private.route_roots t on t.root_id=l.root_id
      where q.workspace_id=p_workspace and q.actor_id=actor and (
        exists(select from private.local_ai_runs where id=q.id and expires_at>clock_timestamp())
        or exists(select from private.gemini_chat_runs where id=q.id and expires_at>clock_timestamp()))
      order by q.created_at desc,q.id limit 40) h));
end $$;

commit;
