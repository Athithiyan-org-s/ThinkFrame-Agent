-- Bind private model-generated fan-out/fan-in plans to the existing route ledger.
-- Planning and plan review never authorize a provider call.
begin;
alter table private.route_roots add column graph_requested boolean not null default false,
  add column graph_digest text check(graph_digest is null or graph_digest ~ '^[a-f0-9]{64}$'),
  add column graph_plan jsonb check(graph_plan is null or octet_length(graph_plan::text)<=4096),
  add constraint graph_binding_complete check ((graph_digest is null)=(graph_plan is null)
    and (graph_plan is null or graph_requested));
alter table private.route_legs add column graph_node text
  check(graph_node is null or graph_node ~ '^[a-z][a-z0-9_]{0,15}$');
create unique index route_graph_node_once on private.route_legs(root_id,graph_node) where graph_node is not null;

-- The current route service supports independent branches and a local join.
-- Reject other model-proposed graphs rather than silently drop dependencies.
create function private.reviewable_graph(p_text text) returns jsonb
language plpgsql immutable set search_path='' as $$
declare plan jsonb; node jsonb; ids text[]:='{}'; node_id text; n integer; i integer:=0;
  cap integer; branch_local integer:=1280;
begin
  if p_text is null or octet_length(p_text)>2048 then return null; end if;
  plan:=p_text::jsonb;
  if jsonb_typeof(plan) is distinct from 'object' or plan-array['version','tasks']<>'{}'::jsonb
    or plan->'version' is distinct from '1'::jsonb
    or jsonb_typeof(plan->'tasks') is distinct from 'array' then return null; end if;
  n:=jsonb_array_length(plan->'tasks');
  if n not between 2 and 4 then return null; end if;
  for node in select value from jsonb_array_elements(plan->'tasks') loop
    i:=i+1; node_id:=node->>'id';
    if jsonb_typeof(node) is distinct from 'object'
      or not(node ?& array['id','action','objective','max_output','after'])
      or node-array['id','action','objective','max_output','after']<>'{}'::jsonb
      or jsonb_typeof(node->'id') is distinct from 'string'
      or coalesce(node_id,'') !~ '^[a-z][a-z0-9_]{0,15}$' or node_id=any(ids)
      or jsonb_typeof(node->'objective') is distinct from 'string'
      or octet_length(btrim(node->>'objective')) not between 1 and 400
      or jsonb_typeof(node->'max_output') is distinct from 'number'
      or coalesce(node->>'max_output','') !~ '^[0-9]{1,3}$'
      or jsonb_typeof(node->'after') is distinct from 'array' then return null; end if;
    cap:=(node->>'max_output')::integer;
    if cap<1 then return null; end if;
    if i<n then
      if node_id='finish' or coalesce(node->>'action','') not in ('local','gemini')
        or node->'after'<>'[]'::jsonb or cap>160 then return null; end if;
      ids:=array_append(ids,node_id);
      if node->>'action'='local' then branch_local:=branch_local+768+cap; end if;
    else
      if node_id<>'finish' or node->>'action' is distinct from 'local' or cap>256
        or node->'after'<>to_jsonb(ids) or branch_local+768+cap>5120 then return null; end if;
    end if;
  end loop;
  return plan;
exception when invalid_text_representation or numeric_value_out_of_range then return null;
end $$;

-- Read releases through the same authorization and expiry guard used by
-- ordinary handoffs. A bound plan is never replaced or silently replayed.
create function public.review_route_graph(p_workspace uuid,p_root uuid,p_bind boolean default false,p_digest text default null)
returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); t private.route_roots%rowtype; q private.durable_jobs%rowtype;
  src jsonb; plan jsonb; digest text; status text; nodes jsonb:='[]'; node jsonb;
  leg uuid; leg_state text; branches_ready boolean:=true; first_leg uuid;
  node_ready boolean; final_node boolean; node_state text;
begin
  if actor is null or p_bind is null or not private.job_actor_allowed(p_workspace,actor)
    then raise exception 'Forbidden' using errcode='42501'; end if;
  select j.* into q from private.durable_jobs j join private.route_roots r on r.root_id=j.id
    where j.id=p_root and j.workspace_id=p_workspace and j.actor_id=actor and j.kind='local_chat'
      and r.graph_requested;
  if not found then raise exception 'Graph unavailable' using errcode='42501'; end if;
  if p_bind then
    select * into strict t from private.route_roots where root_id=p_root for update;
  else select * into strict t from private.route_roots where root_id=p_root; end if;
  src:=private.route_source(p_workspace,actor,p_root);
  if t.stopped_at is not null or t.expires_at<=clock_timestamp() then status:='closed';
  elsif src is null then status:=case when q.state in ('queued','running') then 'planning' else 'unavailable' end;
  else
    digest:=src->>'digest';
    if t.graph_plan is not null then
      if t.graph_digest is distinct from digest then status:='unavailable';
      else plan:=t.graph_plan; status:='bound'; end if;
    else
      plan:=private.reviewable_graph(q.result->>'text');
      if plan is not null and exists(select 1 from jsonb_array_elements(plan->'tasks') n where n->>'action'='gemini')
        and not exists(select 1 from private.local_ai_runs r where r.id=p_root
          and left(r.prompt,62)=E'THINKFRAME PRIVATE GRAPH PLAN:\nAllowed actions: local, gemini.') then
        plan:=null;
      end if;
      status:=case when plan is null then 'invalid' else 'review' end;
    end if;
  end if;
  if p_bind then
    if status not in ('review','bound') or p_digest is null or p_digest is distinct from digest
      or (status='review' and t.revision<>1)
      then raise exception 'Plan changed or unavailable' using errcode='23505'; end if;
    if status='review' then
      update private.route_roots set graph_plan=plan,graph_digest=digest where root_id=p_root;
      status:='bound';
    end if;
  end if;
  if status in ('review','bound') then
    for node in select value from jsonb_array_elements(plan->'tasks') loop
      final_node:=node->>'id'='finish';
      leg:=null; leg_state:=null;
      select l.id,j.state into leg,leg_state from private.route_legs l
        left join private.durable_jobs j on j.id=l.id and j.workspace_id=p_workspace and j.actor_id=actor
        where l.root_id=p_root and l.graph_node=node->>'id';
      node_ready:=status='bound' and leg is null and (not final_node or branches_ready);
      node_state:=case when leg is null then case when node_ready then 'ready' else 'waiting' end
        when private.route_source(p_workspace,actor,leg) is not null then 'released'
        when leg_state='succeeded' then 'unavailable'
        else coalesce(leg_state,'unavailable') end;
      if not final_node then
        branches_ready:=branches_ready and node_state='released';
        if first_leg is null then first_leg:=leg; end if;
      end if;
      nodes:=nodes||jsonb_build_array(node||jsonb_build_object('job_id',leg,'state',node_state,
        'ready',node_ready,'source_id',case when final_node then first_leg else p_root end,
        'join_released',final_node and jsonb_array_length(plan->'tasks')>2));
    end loop;
  end if;
  return jsonb_build_object('workspace_id',p_workspace,'actor_id',actor,'id',p_root,
    'state',status,'graph_digest',case when status in ('review','bound') then digest end,'nodes',nodes);
end $$;

-- All existing route checks continue to run in the same transaction. A
-- graph node cannot be admitted by the older unlabelled handoff operation.
alter function public.submit_intelligence_route(uuid,uuid,text,integer,text,jsonb,text,text,uuid,text,text,integer,boolean,integer,integer,integer,integer,integer,jsonb,jsonb)
  rename to submit_before_graph;
alter function public.submit_before_graph(uuid,uuid,text,integer,text,jsonb,text,text,uuid,text,text,integer,boolean,integer,integer,integer,integer,integer,jsonb,jsonb)
  set schema private;
revoke all on function private.submit_before_graph(uuid,uuid,text,integer,text,jsonb,text,text,uuid,text,text,integer,boolean,integer,integer,integer,integer,integer,jsonb,jsonb)
  from public,anon,authenticated,service_role;
create function public.submit_intelligence_route(p_workspace uuid,p_id uuid,p_prompt text,p_maximum integer,
  p_model text,p_route jsonb,p_binding text,p_evidence text,p_source uuid,p_source_digest text,
  p_decision text,p_seconds integer,p_consent boolean,p_tree_limit integer,p_revision integer,p_hosted_tokens integer,p_delay integer,
  p_context integer default null,p_peers jsonb default '[]',p_context_profile jsonb default null,
  p_graph_outline boolean default false,p_graph_root uuid default null,p_graph_node text default null,p_graph_digest text default null)
returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); t private.route_roots%rowtype; old_leg private.route_legs%rowtype;
  bound_root uuid; snapshot jsonb; node jsonb; result jsonb; graph_child boolean;
begin
  if actor is null or p_id is null or p_consent is distinct from true or p_graph_outline is null
    or not private.job_actor_allowed(p_workspace,actor) then raise exception 'Forbidden' using errcode='42501'; end if;
  perform pg_advisory_xact_lock(hashtextextended(p_id::text,0));
  select l.root_id into bound_root from private.route_legs l where l.id=p_source;
  if bound_root is not null then
    select r.* into t from private.route_roots r join private.durable_jobs j on j.id=r.root_id
      where r.root_id=bound_root and j.workspace_id=p_workspace and j.actor_id=actor for update of r;
    if not found then raise exception 'Forbidden' using errcode='42501'; end if;
  end if;
  graph_child:=p_graph_root is not null or p_graph_node is not null or p_graph_digest is not null;
  if p_graph_outline and (graph_child or p_source is not null or p_route is null
      or p_maximum<>512 or left(p_prompt,30)<>'THINKFRAME PRIVATE GRAPH PLAN:') then
    raise exception 'Private planner required' using errcode='22023'; end if;
  if graph_child is distinct from coalesce(t.graph_requested,false) then
    raise exception 'Review graph node before execution' using errcode='42501'; end if;
  select * into old_leg from private.route_legs where id=p_id;
  if graph_child then
    if p_graph_root is distinct from bound_root or p_graph_digest is null
      or p_graph_digest is distinct from t.graph_digest or t.graph_plan is null
      or p_graph_node is null or p_graph_outline then raise exception 'Graph changed' using errcode='23505'; end if;
    snapshot:=public.review_route_graph(p_workspace,p_graph_root,false,null);
    select value into node from jsonb_array_elements(snapshot->'nodes') where value->>'id'=p_graph_node;
    if snapshot->>'state'<>'bound' or node is null
      or (old_leg.id is null and (node->>'ready') is distinct from 'true')
      or (old_leg.id is not null and (old_leg.graph_node is distinct from p_graph_node or old_leg.root_id is distinct from bound_root))
      or p_source is distinct from (node->>'source_id')::uuid
      or (p_route is null) is distinct from (node->>'action'='gemini')
      or p_maximum>(node->>'max_output')::integer then
      raise exception 'Node unavailable or changed' using errcode='23505'; end if;
    if p_graph_node<>'finish' then
      if p_peers<>'[]'::jsonb or (p_route is not null and p_prompt is distinct from node->>'objective')
        or (p_route is null and private.hosted_objective_payload(p_prompt)->>'task' is distinct from node->>'objective')
        then raise exception 'Node payload changed' using errcode='23505'; end if;
    elsif p_prompt::jsonb->>'objective' is distinct from node->>'objective'
       or (jsonb_array_length(p_peers)>0) is distinct from (node->>'join_released'='true') then
      raise exception 'Join payload changed' using errcode='23505';
    end if;
  elsif old_leg.graph_node is not null or (old_leg.id is not null and exists(
      select 1 from private.route_roots where root_id=p_id and graph_requested is distinct from p_graph_outline)) then
    raise exception 'Changed graph identity' using errcode='23505';
  end if;
  result:=private.submit_before_graph(p_workspace,p_id,p_prompt,p_maximum,p_model,p_route,p_binding,p_evidence,
    p_source,p_source_digest,p_decision,p_seconds,p_consent,p_tree_limit,p_revision,p_hosted_tokens,p_delay,p_context,p_peers,p_context_profile);
  if p_graph_outline then update private.route_roots set graph_requested=true where route_roots.root_id=p_id; end if;
  if graph_child and old_leg.id is null then
    update private.route_legs set graph_node=p_graph_node where id=p_id and route_legs.root_id=p_graph_root;
    if not found then raise exception 'Missing graph reservation' using errcode='23505'; end if;
  end if;
  return result;
end $$;
revoke all on function private.reviewable_graph(text) from public,anon,authenticated,service_role;
revoke all on function public.review_route_graph(uuid,uuid,boolean,text) from public,anon,authenticated,service_role;
grant execute on function public.review_route_graph(uuid,uuid,boolean,text) to authenticated;
revoke all on function public.submit_intelligence_route(uuid,uuid,text,integer,text,jsonb,text,text,uuid,text,text,integer,boolean,integer,integer,integer,integer,integer,jsonb,jsonb,boolean,uuid,text,text)
  from public,anon,authenticated,service_role;
grant execute on function public.submit_intelligence_route(uuid,uuid,text,integer,text,jsonb,text,text,uuid,text,text,integer,boolean,integer,integer,integer,integer,integer,jsonb,jsonb,boolean,uuid,text,text)
  to authenticated;
commit;
