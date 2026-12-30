-- Per-node pure-tool/knowledge grants and automatic advancement through
-- the existing workflow_run queue, worker leases, route roots and route legs.
begin;

alter table private.route_roots
  add column graph_authorizations jsonb not null default '[]'::jsonb,
  add constraint route_roots_graph_authorizations_check check(
    jsonb_typeof(graph_authorizations)='array' and octet_length(graph_authorizations::text)<=32768);

alter table private.route_decisions
  add column graph_authorization_digest text
    check(graph_authorization_digest is null or graph_authorization_digest ~ '^[a-f0-9]{64}$'),
  add constraint route_decisions_graph_authorization_pair check(
    graph_authorization_digest is null or graph_review_digest is not null);

create function private.enforce_graph_authorizations_append_only() returns trigger
language plpgsql set search_path='' as $body$
declare old_entry jsonb; new_entry jsonb;
begin
  if jsonb_typeof(new.graph_authorizations) is distinct from 'array'
    or octet_length(new.graph_authorizations::text)>32768 then
    raise exception 'Invalid graph authorization history' using errcode='22023'; end if;
  for old_entry in select value from jsonb_array_elements(old.graph_authorizations) as prior(value) loop
    select value into new_entry from jsonb_array_elements(new.graph_authorizations) as current(value)
      where value->>'grant_id'=old_entry->>'grant_id';
    if not found or (old_entry-'revoked_at') is distinct from (new_entry-'revoked_at')
      or (old_entry->>'revoked_at' is not null
          and new_entry->>'revoked_at' is distinct from old_entry->>'revoked_at') then
      raise exception 'Graph authorization history is append-only' using errcode='23505'; end if;
  end loop;
  if exists(select 1 from jsonb_array_elements(new.graph_authorizations) g
      group by g->>'grant_id' having count(*)>1) then
    raise exception 'Duplicate graph authorization identity' using errcode='23505'; end if;
  return new;
end
$body$;
revoke all on function private.enforce_graph_authorizations_append_only() from public,anon,authenticated,service_role;
create trigger route_roots_graph_authorizations_append_only
  before update of graph_authorizations on private.route_roots
  for each row execute function private.enforce_graph_authorizations_append_only();

create or replace function private.graph_operation_review_immutable() returns trigger
language plpgsql set search_path='' as $body$
begin
  if old.graph_review_digest is not null and
    (old.graph_review_digest,old.graph_operation_review) is distinct from
    (new.graph_review_digest,new.graph_operation_review) then
    raise exception 'Graph operation review is immutable' using errcode='23505';
  end if;
  if old.graph_authorization_digest is not null
    and old.graph_authorization_digest is distinct from new.graph_authorization_digest then
    raise exception 'Graph node authorization binding is immutable' using errcode='23505';
  end if;
  if old.graph_review_digest is null and new.graph_authorization_digest is not null then
    raise exception 'Graph authorization must follow exact operation review' using errcode='23505';
  end if;
  return new;
end
$body$;

create function private.graph_authorization_current(
  p_root uuid,p_node text,p_grant_digest text,p_definition_digest text,
  p_workspace uuid,p_actor uuid
) returns boolean language sql stable security definer set search_path='' as $body$
  select exists(
    select 1 from private.route_roots r
    cross join lateral jsonb_array_elements(r.graph_authorizations) g(value)
    where r.root_id=p_root and r.graph_digest=g.value->>'graph_digest'
      and r.graph_digest is not null and r.stopped_at is null and r.expires_at>now()
      and g.value->>'node'=p_node and g.value->>'grant_digest'=p_grant_digest
      and g.value->>'definition_digest'=p_definition_digest
      and g.value->>'workspace_id'=p_workspace::text
      and g.value->>'actor_id'=p_actor::text and g.value->>'revoked_at' is null
  )
$body$;
revoke all on function private.graph_authorization_current(uuid,text,text,text,uuid,uuid)
  from public,anon,authenticated,service_role;

create or replace function private.graph_operation_dispatch_current(p_id uuid,p_worker uuid,p_fence bigint)
returns boolean language plpgsql security definer set search_path='' as $body$
declare
  j private.durable_jobs%rowtype; d private.route_decisions%rowtype;
  l private.route_legs%rowtype; r private.route_roots%rowtype; definition jsonb;
begin
  select * into j from private.durable_jobs where id=p_id and worker_id=p_worker and fence=p_fence
    and state='running' and lease_until>clock_timestamp() and deadline>clock_timestamp()
    and cancel_requested_at is null and private.job_actor_allowed(workspace_id,actor_id);
  if not found then return false; end if;
  select * into l from private.route_legs where id=p_id and graph_node is not null;
  if not found then return true; end if;
  select * into d from private.route_decisions where id=p_id;
  select * into r from private.route_roots where root_id=l.root_id;
  if d.graph_operation_review is null or r.root_id is null or r.stopped_at is not null
    or r.expires_at<=clock_timestamp() or d.graph_operation_review->>'graph_digest' is distinct from r.graph_digest
    or private.route_source(j.workspace_id,j.actor_id,d.source_id)->>'digest' is distinct from d.source_digest
    or not private.route_peers_current(j.workspace_id,j.actor_id,p_id) then return false; end if;
  select value into definition from jsonb_array_elements(r.graph_plan->'tasks') where value->>'id'=l.graph_node;
  if definition is null or d.graph_operation_review->>'definition_digest' is distinct from
    encode(sha256(convert_to(definition::text,'UTF8')),'hex') then return false; end if;
  if d.graph_authorization_digest is not null and not private.graph_authorization_current(
      r.root_id,l.graph_node,d.graph_authorization_digest,d.graph_operation_review->>'definition_digest',
      j.workspace_id,j.actor_id) then return false; end if;
  return true;
end
$body$;
revoke all on function private.graph_operation_dispatch_current(uuid,uuid,bigint)
  from public,anon,authenticated,service_role;

-- A user may pre-authorize only an exact, fixed-input pure tool or knowledge
-- query. Dependencies are bound by node identity; their released receipts are
-- re-read and fenced at admission. No model, media or external action is covered.
create function public.authorize_graph_nodes(
  p_workspace uuid,p_root uuid,p_graph_digest text,p_nodes text[],p_consent boolean
) returns jsonb language plpgsql security definer set search_path='' as $body$
declare
  actor uuid:=auth.uid(); tree private.route_roots%rowtype; graph jsonb;
  node_id text; node jsonb; definition jsonb; existing_grant jsonb;
  authorizations jsonb; grant_id uuid; grant_digest text;
  definition_digest text; payload_digest text; authorized jsonb:='[]'::jsonb;
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor)
    or p_consent is distinct from true or p_root is null
    or coalesce(p_graph_digest,'') !~ '^[a-f0-9]{64}$'
    or coalesce(cardinality(p_nodes),0) not between 1 and 14
    or (select count(distinct value) from unnest(p_nodes) as node_ids(value))<>cardinality(p_nodes) then
    raise exception 'Invalid graph node authorization' using errcode='22023'; end if;
  select r.* into tree from private.route_roots r
    join private.durable_jobs q on q.id=r.root_id
    where r.root_id=p_root and q.workspace_id=p_workspace and q.actor_id=actor
      and q.kind='local_chat' and r.graph_requested for update of r;
  if not found or tree.graph_digest is distinct from p_graph_digest
    or tree.stopped_at is not null or tree.expires_at<=clock_timestamp() then
    raise exception 'Graph revision unavailable' using errcode='42501'; end if;
  graph:=public.review_route_graph(p_workspace,p_root,false,null);
  if graph->>'state' is distinct from 'bound' or graph->>'graph_digest' is distinct from p_graph_digest then
    raise exception 'Graph is not bound to this revision' using errcode='40900'; end if;
  authorizations:=tree.graph_authorizations;
  foreach node_id in array p_nodes loop
    if node_id is null or node_id !~ '^[a-z][a-z0-9_-]{0,15}$' then
      raise exception 'Invalid graph node identity' using errcode='22023'; end if;
    select value into node from jsonb_array_elements(graph->'nodes') where value->>'id'=node_id;
    select value into definition from jsonb_array_elements(tree.graph_plan->'tasks') where value->>'id'=node_id;
    if node is null or definition is null or node->>'action' not in ('tool','knowledge') then
      raise exception 'Only pure tool and knowledge nodes may be pre-authorized' using errcode='42501'; end if;
    if node->>'action'='tool' and definition->>'tool' not in
      ('text_stats','sha256','json_keys','line_diff','media_info') then
      raise exception 'Tool is outside the pure graph capability set' using errcode='42501'; end if;
    if node->>'action'='knowledge' and definition->>'tool' is distinct from 'knowledge_search' then
      raise exception 'Knowledge node contract changed' using errcode='42501'; end if;
    if exists(select from private.route_legs l where l.root_id=p_root and l.graph_node=node_id) then
      raise exception 'Graph node has already been admitted' using errcode='23505'; end if;
    definition_digest:=encode(sha256(convert_to(definition::text,'UTF8')),'hex');
    payload_digest:=encode(sha256(convert_to(coalesce(definition->>'input',''),'UTF8')),'hex');
    select value into existing_grant from jsonb_array_elements(authorizations) as grants(value)
      where value->>'node'=node_id and value->>'revoked_at' is null
      order by (value->>'approved_at')::timestamptz desc limit 1;
    if found then
      if existing_grant->>'graph_digest' is distinct from p_graph_digest
        or existing_grant->>'definition_digest' is distinct from definition_digest
        or existing_grant->>'payload_digest' is distinct from payload_digest
        or existing_grant->>'actor_id' is distinct from actor::text
        or existing_grant->>'workspace_id' is distinct from p_workspace::text then
        raise exception 'Existing graph authorization conflicts with this node' using errcode='23505'; end if;
      authorized:=authorized||jsonb_build_array(node_id);
      continue;
    end if;
    grant_id:=gen_random_uuid();
    grant_digest:=encode(sha256(convert_to(jsonb_build_object(
      'schema','thinkframe.graph-node-authorization.v1','grant_id',grant_id,
      'workspace_id',p_workspace,'actor_id',actor,'root_id',p_root,
      'graph_digest',p_graph_digest,'node',node_id,'definition_digest',definition_digest,
      'payload_digest',payload_digest,'after',coalesce(definition->'after','[]'::jsonb),
      'action',definition->>'action','tool',definition->>'tool'
    )::text,'UTF8')),'hex');
    authorizations:=authorizations||jsonb_build_array(jsonb_build_object(
      'grant_id',grant_id,'grant_digest',grant_digest,'workspace_id',p_workspace,
      'actor_id',actor,'graph_digest',p_graph_digest,'node',node_id,
      'definition_digest',definition_digest,'payload_digest',payload_digest,
      'action',definition->>'action','tool',definition->>'tool',
      'after',coalesce(definition->'after','[]'::jsonb),
      'approved_at',clock_timestamp(),'revoked_at',null
    ));
    authorized:=authorized||jsonb_build_array(node_id);
  end loop;
  update private.route_roots set graph_authorizations=authorizations where root_id=p_root;
  return jsonb_build_object('workspace_id',p_workspace,'actor_id',actor,'root_id',p_root,
    'graph_digest',p_graph_digest,'authorized_nodes',authorized);
end
$body$;
revoke all on function public.authorize_graph_nodes(uuid,uuid,text,text[],boolean)
  from public,anon,authenticated,service_role;
grant execute on function public.authorize_graph_nodes(uuid,uuid,text,text[],boolean) to authenticated;

create function public.revoke_graph_node_authorization(
  p_workspace uuid,p_root uuid,p_graph_digest text,p_node text,p_consent boolean
) returns jsonb language plpgsql security definer set search_path='' as $body$
declare
  actor uuid:=auth.uid(); tree private.route_roots%rowtype; grant_row jsonb;
  grant_digest text; authorizations jsonb; job_id uuid; job_state text;
  job_grant text; cancellation text;
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor)
    or p_consent is distinct from true or p_node is null
    or p_node !~ '^[a-z][a-z0-9_-]{0,15}$'
    or coalesce(p_graph_digest,'') !~ '^[a-f0-9]{64}$' then
    raise exception 'Invalid graph authorization revocation' using errcode='22023'; end if;
  select r.* into tree from private.route_roots r
    join private.durable_jobs q on q.id=r.root_id
    where r.root_id=p_root and q.workspace_id=p_workspace and q.actor_id=actor
      and q.kind='local_chat' and r.graph_requested for update of r;
  if not found or tree.graph_digest is distinct from p_graph_digest then
    raise exception 'Graph revision unavailable' using errcode='42501'; end if;
  select value into grant_row from jsonb_array_elements(tree.graph_authorizations) as grants(value)
    where value->>'node'=p_node and value->>'revoked_at' is null
    order by (value->>'approved_at')::timestamptz desc limit 1;
  if not found then
    return jsonb_build_object('workspace_id',p_workspace,'actor_id',actor,'root_id',p_root,
      'graph_digest',p_graph_digest,'node',p_node,'state','not_authorized');
  end if;
  grant_digest:=grant_row->>'grant_digest';
  select coalesce(jsonb_agg(case when value->>'grant_digest'=grant_digest
      then value||jsonb_build_object('revoked_at',clock_timestamp()) else value end order by ordinal),'[]'::jsonb)
    into authorizations
    from jsonb_array_elements(tree.graph_authorizations) with ordinality as items(value,ordinal);
  update private.route_roots set graph_authorizations=authorizations where root_id=p_root;
  select l.id,j.state,d.graph_authorization_digest into job_id,job_state,job_grant
    from private.route_legs l join private.durable_jobs j on j.id=l.id
    join private.route_decisions d on d.id=l.id
    where l.root_id=p_root and l.graph_node=p_node and d.graph_authorization_digest=grant_digest;
  if job_id is not null and job_grant=grant_digest and job_state in ('queued','running') then
    begin cancellation:=public.cancel_durable_job(job_id,p_workspace);
    exception when others then cancellation:='CANCEL_REQUEST_UNCONFIRMED'; end;
  end if;
  return jsonb_build_object('workspace_id',p_workspace,'actor_id',actor,'root_id',p_root,
    'graph_digest',p_graph_digest,'node',p_node,'state','revoked',
    'job_id',job_id,'job_state',coalesce(cancellation,job_state));
end
$body$;
revoke all on function public.revoke_graph_node_authorization(uuid,uuid,text,text,boolean)
  from public,anon,authenticated,service_role;
grant execute on function public.revoke_graph_node_authorization(uuid,uuid,text,text,boolean) to authenticated;

-- A graph controller is an internal one-step workflow. It is not exposed as
-- a callable tool and does not consume the user's 20-per-hour workflow quota.
create or replace function private.validate_tool_workflow_plan(p_plan jsonb)
returns void language plpgsql security invoker set search_path='' as $fn$
declare
  node jsonb; identifiers text[]:=array[]::text[]; node_id text; dependency text;
  condition jsonb; payload jsonb;
begin
  if p_plan is null or jsonb_typeof(p_plan)<>'array' or octet_length(p_plan::text)>32768
    or jsonb_array_length(p_plan) not between 1 and 8 then
    raise exception 'Invalid workflow' using errcode='22023'; end if;
  for node in select value from jsonb_array_elements(p_plan) loop
    if jsonb_typeof(node)<>'object' then raise exception 'Invalid workflow node' using errcode='22023'; end if;
    node_id:=node->>'id'; dependency:=node->>'from_node';
    if jsonb_typeof(node->'id') is distinct from 'string'
      or node_id !~ '^[a-z][a-z0-9_-]{0,39}$' or node_id=any(identifiers)
      or jsonb_typeof(node->'tool') is distinct from 'string'
      or node->>'tool' not in ('text_stats','sha256','json_keys','media_info','line_diff','knowledge_search','graph_advance')
      or (node-'id'-'tool'-'input'-'from_node'-'when')<>'{}'::jsonb then
      raise exception 'Invalid workflow node' using errcode='22023'; end if;
    if node->>'tool'='graph_advance' then
      if auth.role() is distinct from 'service_role' or jsonb_array_length(p_plan)<>1
        or node_id<>'advance' or not(node ? 'input') or node ? 'from_node' or node ? 'when' then
        raise exception 'Internal graph controller only' using errcode='42501'; end if;
      begin payload:=(node->>'input')::jsonb;
      exception when invalid_text_representation then
        raise exception 'Invalid graph controller input' using errcode='22023'; end;
      if jsonb_typeof(payload) is distinct from 'object' or payload-'root'<>'{}'::jsonb
        or coalesce(payload->>'root','') !~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
        raise exception 'Invalid graph controller root' using errcode='22023'; end if;
    end if;
    if node ? 'input' then
      if node ? 'from_node' or jsonb_typeof(node->'input') is distinct from 'string'
        or octet_length(node->>'input')>8192 then
        raise exception 'Invalid workflow input' using errcode='22023'; end if;
    elsif jsonb_typeof(node->'from_node') is distinct from 'string'
      or not dependency=any(identifiers) then
      raise exception 'Invalid workflow dependency' using errcode='22023'; end if;
    if node->>'tool'='media_info' and (
      not(node ? 'input') or node->>'input' !~ '^[0-9a-f]+$'
      or length(node->>'input') not between 16 and 8192 or length(node->>'input')%2<>0) then
      raise exception 'Invalid media sample' using errcode='22023'; end if;
    if node->>'tool'='knowledge_search' then
      if not(node ? 'input') or node ? 'from_node' or octet_length(node->>'input')>512 then
        raise exception 'Invalid knowledge query' using errcode='22023'; end if;
      begin payload:=(node->>'input')::jsonb;
      exception when invalid_text_representation then
        raise exception 'Invalid knowledge query' using errcode='22023'; end;
      if jsonb_typeof(payload) is distinct from 'object'
        or not(payload ? 'query') or payload-'query'<>'{}'::jsonb
        or jsonb_typeof(payload->'query') is distinct from 'string'
        or length(btrim(payload->>'query')) not between 1 and 256 then
        raise exception 'Invalid knowledge query' using errcode='22023'; end if;
    end if;
    if node ? 'when' then
      condition:=node->'when';
      if jsonb_typeof(condition) is distinct from 'object'
        or jsonb_typeof(condition->'node') is distinct from 'string'
        or not(condition->>'node'=any(identifiers))
        or jsonb_typeof(condition->'field') is distinct from 'string'
        or condition->>'field' !~ '^[a-z][a-z0-9_]{0,39}$'
        or (condition ? 'matches' and not (
          (jsonb_typeof(condition->'matches')='string' and octet_length(condition->>'matches')<=256)
          or (jsonb_typeof(condition->'matches')='number' and condition->>'matches' ~ '^[0-9]{1,16}$'
              and (condition->>'matches')::numeric<=9007199254740991)))
        or (condition-'node'-'field'-'matches')<>'{}'::jsonb then
        raise exception 'Invalid workflow condition' using errcode='22023'; end if;
    end if;
    identifiers:=array_append(identifiers,node_id);
  end loop;
end
$fn$;
revoke all on function private.validate_tool_workflow_plan(jsonb) from public,anon,authenticated,service_role;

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
  if (select count(*) from private.tool_workflow_runs w
      where w.workspace_id=p_workspace and w.actor_id=actor
        and w.created_at>clock_timestamp()-interval '1 hour'
        and not exists(select 1 from jsonb_array_elements(w.plan) step where step->>'tool'='graph_advance'))>=20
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

create or replace function private.workflow_checkpoint_impl(
  p_id uuid,p_worker uuid,p_fence bigint,p_node text,p_output jsonb
) returns jsonb language plpgsql security definer set search_path='' as $fn$
declare context jsonb; fingerprint bytea; progress private.workflow_progress%rowtype; node jsonb;
begin
  context:=private.read_tool_workflow_context_impl(p_id,p_worker,p_fence);
  if context is null or context->>'id' is distinct from p_id::text then
    raise exception 'Workflow unavailable' using errcode='42501'; end if;
  fingerprint:=sha256(convert_to(context::text,'UTF8'));
  select * into progress from private.workflow_progress where job_id=p_id for update;
  if not found then
    insert into private.workflow_progress(job_id,context_digest) values(p_id,fingerprint)
      returning * into progress;
  elsif progress.context_digest is distinct from fingerprint then
    raise exception 'Workflow source changed' using errcode='42501'; end if;
  if p_node is null and p_output is null then return progress.results; end if;
  select value into node from jsonb_array_elements(context->'plan') where value->>'id'=p_node;
  if node is null or jsonb_typeof(p_output) is distinct from 'object' or octet_length(p_output::text)>48000
    or node->>'tool' not in ('sha256','text_stats','json_keys','media_info','line_diff','knowledge_search','graph_advance')
    or (node->>'from_node' is not null and not(progress.results ? (node->>'from_node')))
    or (node#>>'{when,node}' is not null and not(progress.results ? (node#>>'{when,node}'))) then
    raise exception 'Invalid workflow step' using errcode='22023'; end if;
  if progress.results ? p_node then
    if progress.results->p_node is distinct from p_output then
      raise exception 'Committed workflow step changed' using errcode='23505'; end if;
  else
    update private.workflow_progress set results=results||jsonb_build_object(p_node,p_output)
      where job_id=p_id returning * into progress;
  end if;
  return progress.results;
end
$fn$;

-- Scan roots in PostgreSQL. The worker only wakes the existing durable queue.
create function public.enqueue_pending_graph_advances(p_tools_enabled boolean)
returns integer language plpgsql security definer set search_path='' as $body$
declare
  root record; graph jsonb; node jsonb; definition jsonb; grant_row jsonb;
  definition_digest text; ready_count integer; active_count integer; recent_count integer;
  controller_id uuid; plan jsonb; queued integer:=0;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode='42501'; end if;
  for root in
    select r.root_id,r.graph_digest,r.graph_plan,r.graph_authorizations,r.stopped_at,r.expires_at,
      q.workspace_id,q.actor_id
    from private.route_roots r join private.durable_jobs q on q.id=r.root_id
    where r.graph_requested and r.graph_digest is not null and r.stopped_at is null
      and r.expires_at>clock_timestamp() and jsonb_array_length(r.graph_authorizations)>0
    order by r.expires_at limit 100
  loop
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
      if node->>'ready' is distinct from 'true' or node->>'job_id' is not null
        or node->>'action' not in ('tool','knowledge')
        or (node->>'action'='tool' and not coalesce(p_tools_enabled,false)) then
        continue; end if;
      select value into definition from jsonb_array_elements(root.graph_plan->'tasks')
        where value->>'id'=node->>'id';
      if definition is null then continue; end if;
      definition_digest:=encode(sha256(convert_to(definition::text,'UTF8')),'hex');
      select value into grant_row from jsonb_array_elements(root.graph_authorizations) value
        where value->>'node'=node->>'id' and value->>'graph_digest'=root.graph_digest
          and value->>'definition_digest'=definition_digest and value->>'revoked_at' is null
        order by (value->>'approved_at')::timestamptz desc limit 1;
      if grant_row is not null then ready_count:=ready_count+1; end if;
    end loop;
    if ready_count=0 then continue; end if;
    select count(*) into active_count from private.durable_jobs
      where workspace_id=root.workspace_id and actor_id=root.actor_id
        and kind='workflow_run' and state in ('queued','running');
    if active_count>=3 then continue; end if;
    select count(*) into recent_count from private.tool_workflow_runs w
      where w.workspace_id=root.workspace_id and w.actor_id=root.actor_id
        and w.created_at>clock_timestamp()-interval '1 hour'
        and not exists(select 1 from jsonb_array_elements(w.plan) step where step->>'tool'='graph_advance');
    if recent_count>=20 then continue; end if;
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
  return queued;
end
$body$;
revoke all on function public.enqueue_pending_graph_advances(boolean) from public,anon,authenticated,service_role;
grant execute on function public.enqueue_pending_graph_advances(boolean) to service_role;

create function public.advance_reviewed_graph(
  p_id uuid,p_worker uuid,p_fence bigint,p_root uuid,p_tools_enabled boolean
) returns jsonb language plpgsql security definer set search_path='' as $body$
declare
  context jsonb; payload jsonb; actor uuid; workspace uuid; tree private.route_roots%rowtype;
  graph jsonb; node jsonb; definition jsonb; grant_row jsonb; grant_digest text;
  definition_digest text; sources jsonb; status jsonb; seconds integer; remaining integer;
  active_count integer; request_id uuid; decision text; admitted jsonb:='[]'::jsonb;
  waiting jsonb:='[]'::jsonb; blocked jsonb:='[]'::jsonb; result jsonb;
begin
  context:=private.read_tool_workflow_context_impl(p_id,p_worker,p_fence);
  if context is null or context->>'id' is distinct from p_id::text
    or jsonb_typeof(context->'plan') is distinct from 'array'
    or jsonb_array_length(context->'plan')<>1
    or context->'plan'->0->>'tool' is distinct from 'graph_advance' then
    raise exception 'Invalid graph controller lease' using errcode='42501'; end if;
  begin payload:=(context->'plan'->0->>'input')::jsonb;
  exception when invalid_text_representation then
    raise exception 'Invalid graph controller root' using errcode='22023'; end;
  if jsonb_typeof(payload) is distinct from 'object' or payload-'root'<>'{}'::jsonb
    or payload->>'root' is distinct from p_root::text then
    raise exception 'Graph controller root mismatch' using errcode='42501'; end if;
  actor:=(context->>'actor_id')::uuid; workspace:=(context->>'workspace_id')::uuid;
  perform set_config('request.jwt.claim.sub',actor::text,true);
  perform set_config('request.jwt.claim.role','service_role',true);
  select r.* into tree from private.route_roots r
    join private.durable_jobs q on q.id=r.root_id
    where r.root_id=p_root and q.workspace_id=workspace and q.actor_id=actor
      and q.kind='local_chat' and r.graph_requested for update of r;
  if not found or tree.stopped_at is not null or tree.expires_at<=clock_timestamp() then
    return jsonb_build_object('admitted',admitted,'waiting',waiting,'blocked',blocked); end if;
  graph:=public.review_route_graph(workspace,p_root,false,null);
  if graph->>'state' is distinct from 'bound' or graph->>'graph_digest' is distinct from tree.graph_digest then
    return jsonb_build_object('admitted',admitted,'waiting',waiting,'blocked',blocked); end if;
  for node in select value from jsonb_array_elements(graph->'nodes') loop
    if node->>'action' not in ('tool','knowledge') then continue; end if;
    if node->>'ready' is distinct from 'true' then
      if node->>'state' in ('waiting','queued','running') then
        waiting:=waiting||jsonb_build_array(node->>'id');
      elsif node->>'state' not in ('skipped','released') then
        blocked:=blocked||jsonb_build_array(node->>'id');
      end if;
      continue;
    end if;
    if node->>'job_id' is not null then continue; end if;
    select value into definition from jsonb_array_elements(tree.graph_plan->'tasks')
      where value->>'id'=node->>'id';
    if definition is null then blocked:=blocked||jsonb_build_array(node->>'id'); continue; end if;
    definition_digest:=encode(sha256(convert_to(definition::text,'UTF8')),'hex');
    select value into grant_row from jsonb_array_elements(tree.graph_authorizations) value
      where value->>'node'=node->>'id' and value->>'graph_digest'=tree.graph_digest
        and value->>'definition_digest'=definition_digest and value->>'revoked_at' is null
        and value->>'workspace_id'=workspace::text and value->>'actor_id'=actor::text
      order by (value->>'approved_at')::timestamptz desc limit 1;
    if grant_row is null then blocked:=blocked||jsonb_build_array(node->>'id'); continue; end if;
    if node->>'action'='tool' and not coalesce(p_tools_enabled,false) then
      blocked:=blocked||jsonb_build_array(node->>'id'); continue; end if;
    remaining:=floor(extract(epoch from tree.expires_at-clock_timestamp()))::integer-1;
    seconds:=least(300,remaining);
    if seconds<30 then blocked:=blocked||jsonb_build_array(node->>'id'); continue; end if;
    select count(*) into active_count from private.durable_jobs
      where workspace_id=workspace and actor_id=actor and kind='workflow_run'
        and state in ('queued','running') and id<>p_id;
    if active_count>=3 then waiting:=waiting||jsonb_build_array(node->>'id'); continue; end if;
    sources:=node->'dependency_sources';
    status:=jsonb_build_object(
      'skipped_dependencies',coalesce(node->'skipped_dependencies','[]'::jsonb),
      'unavailable_dependencies',coalesce(node->'unavailable_dependencies','[]'::jsonb));
    request_id:=gen_random_uuid(); grant_digest:=grant_row->>'grant_digest';
    decision:=encode(sha256(convert_to(jsonb_build_object(
      'schema','thinkframe.graph-auto-operation.v1','workspace_id',workspace,'actor_id',actor,
      'root_id',p_root,'graph_digest',tree.graph_digest,'node',node->>'id',
      'grant_digest',grant_digest,'request_id',request_id,'sources',sources,'status',status,
      'seconds',seconds,'delay',0
    )::text,'UTF8')),'hex');
    begin
      result:=public.submit_reviewed_graph_operation(
        workspace,request_id,p_root,node->>'id',tree.graph_digest,decision,true,
        sources,status,null,null,null,seconds,0);
    exception when sqlstate '22023' then
      if sqlerrm='Workflow capacity reached' then
        waiting:=waiting||jsonb_build_array(node->>'id'); continue;
      end if;
      raise;
    end;
    update private.route_decisions set graph_authorization_digest=grant_digest
      where id=request_id and graph_review_digest=decision and graph_authorization_digest is null;
    if not found then raise exception 'Graph authorization binding was not retained' using errcode='23505'; end if;
    admitted:=admitted||jsonb_build_array(jsonb_build_object('node',node->>'id','job_id',request_id));
  end loop;
  return jsonb_build_object('admitted',admitted,'waiting',waiting,'blocked',blocked);
end
$body$;
revoke all on function public.advance_reviewed_graph(uuid,uuid,bigint,uuid,boolean)
  from public,anon,authenticated,service_role;
grant execute on function public.advance_reviewed_graph(uuid,uuid,bigint,uuid,boolean) to service_role;

-- Add authorization state to the existing read-only graph projection.
alter function public.review_route_graph(uuid,uuid,boolean,text)
  rename to review_route_graph_before_auto_advance;
alter function public.review_route_graph_before_auto_advance(uuid,uuid,boolean,text) set schema private;
revoke all on function private.review_route_graph_before_auto_advance(uuid,uuid,boolean,text)
  from public,anon,authenticated,service_role;

create function public.review_route_graph(
  p_workspace uuid,p_root uuid,p_bind boolean default false,p_digest text default null
) returns jsonb language plpgsql security definer set search_path='' as $body$
declare
  report jsonb; tree private.route_roots%rowtype; node jsonb; definition jsonb;
  grant_row jsonb; nodes jsonb:='[]'; definition_digest text; authorization_state text;
  root_workspace uuid; root_actor uuid;
begin
  report:=private.review_route_graph_before_auto_advance(p_workspace,p_root,p_bind,p_digest);
  if report->>'state' is distinct from 'bound' then return report; end if;
  select q.workspace_id,q.actor_id into root_workspace,root_actor
    from private.route_roots r join private.durable_jobs q on q.id=r.root_id
    where r.root_id=p_root and q.workspace_id=p_workspace and q.actor_id=auth.uid();
  if not found then return report; end if;
  select * into tree from private.route_roots where root_id=p_root;
  if not found then return report; end if;
  for node in select value from jsonb_array_elements(report->'nodes') loop
    select value into definition from jsonb_array_elements(tree.graph_plan->'tasks')
      where value->>'id'=node->>'id';
    grant_row:=null; authorization_state:='none';
    if definition is not null then
      definition_digest:=encode(sha256(convert_to(definition::text,'UTF8')),'hex');
      select value into grant_row from jsonb_array_elements(tree.graph_authorizations) as grants(value)
        where value->>'node'=node->>'id' and value->>'graph_digest'=tree.graph_digest
          and value->>'definition_digest'=definition_digest
          and value->>'workspace_id'=root_workspace::text
          and value->>'actor_id'=root_actor::text
        order by (value->>'approved_at')::timestamptz desc limit 1;
      if grant_row is not null then
        authorization_state:=case when grant_row->>'revoked_at' is null then 'authorized' else 'revoked' end;
      end if;
    end if;
    node:=node||jsonb_build_object('auto_authorized',authorization_state='authorized',
      'auto_authorization_state',authorization_state);
    nodes:=nodes||jsonb_build_array(node);
  end loop;
  return report||jsonb_build_object('nodes',nodes);
end
$body$;
revoke all on function public.review_route_graph(uuid,uuid,boolean,text) from public,anon,authenticated,service_role;
grant execute on function public.review_route_graph(uuid,uuid,boolean,text) to authenticated;

commit;
