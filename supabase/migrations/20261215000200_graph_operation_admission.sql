-- Requires both preserved 66000 implementations in a reconciled source inventory.
-- Existing route and workflow ledgers remain authoritative. No provider policy changes.
begin;

alter table private.route_decisions
  add column graph_review_digest text check(graph_review_digest is null or graph_review_digest ~ '^[a-f0-9]{64}$'),
  add column graph_operation_review jsonb,
  add constraint graph_operation_review_pair check(
    (graph_review_digest is null and graph_operation_review is null) or
    (graph_review_digest is not null and jsonb_typeof(graph_operation_review)='object'
      and octet_length(graph_operation_review::text)<=16384));

create function private.graph_operation_review_immutable() returns trigger
language plpgsql set search_path='' as $body$
begin
  if old.graph_review_digest is not null and
    (old.graph_review_digest,old.graph_operation_review) is distinct from
    (new.graph_review_digest,new.graph_operation_review) then
    raise exception 'Graph operation review is immutable' using errcode='23505';
  end if;
  return new;
end
$body$;
revoke all on function private.graph_operation_review_immutable() from public,anon,authenticated,service_role;
create trigger graph_operation_review_immutable before update on private.route_decisions
  for each row execute function private.graph_operation_review_immutable();

create function public.read_graph_operation_admission(
  p_workspace uuid,p_id uuid,p_root uuid,p_node text,p_graph_digest text,p_decision text,
  p_route jsonb,p_source text,p_caption_source text,p_seconds integer,p_delay integer
) returns jsonb language plpgsql security definer set search_path='' as $body$
declare
  actor uuid:=auth.uid(); j private.durable_jobs%rowtype;
  d private.route_decisions%rowtype; l private.route_legs%rowtype; reviewed jsonb;
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor) then
    raise exception 'Forbidden' using errcode='42501'; end if;
  select * into d from private.route_decisions where id=p_id and graph_review_digest is not null;
  if not found then return null; end if;
  select * into j from private.durable_jobs where id=p_id and workspace_id=p_workspace and actor_id=actor;
  select * into l from private.route_legs where id=p_id;
  reviewed:=d.graph_operation_review;
  if j.id is null or l.id is null or l.root_id is distinct from p_root or l.graph_node is distinct from p_node
    or d.graph_review_digest is distinct from p_decision
    or reviewed->>'graph_digest' is distinct from p_graph_digest
    or reviewed->'route' is distinct from coalesce(p_route,'null'::jsonb)
    or reviewed->>'source' is distinct from p_source
    or reviewed->>'caption_source' is distinct from p_caption_source
    or reviewed->'seconds' is distinct from to_jsonb(p_seconds)
    or reviewed->'delay' is distinct from to_jsonb(p_delay) then
    raise exception 'Graph operation identity conflict' using errcode='23505'; end if;
  -- Metadata only: no expired source, result, credential or prompt is reconstructed.
  return jsonb_build_object('workspace_id',j.workspace_id,'actor_id',j.actor_id,'id',j.id,
    'graph_root',l.root_id,'graph_node',l.graph_node,'decision',d.graph_review_digest,
    'kind',j.kind,'state',j.state,'available_at',j.available_at,'deadline',j.deadline,
    'strategy',case when j.kind='neural_media' then 'media' else 'tool' end);
end
$body$;

create function public.submit_reviewed_graph_operation(
  p_workspace uuid,p_id uuid,p_root uuid,p_node text,p_graph_digest text,p_decision text,
  p_consent boolean,p_sources jsonb,p_status jsonb,p_route jsonb,p_source text,
  p_caption_source text,p_seconds integer,p_delay integer
) returns jsonb language plpgsql security definer set search_path='' as $body$
declare
  actor uuid:=auth.uid(); tree private.route_roots%rowtype; j private.durable_jobs%rowtype;
  graph jsonb; node jsonb; definition jsonb; refs jsonb; peers jsonb; capacity jsonb;
  acknowledgement jsonb; reviewed jsonb; original_source uuid; original_digest text;
  family text; result jsonb;
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor) or p_consent is distinct from true
    or p_id is null or p_root is null or p_node is null or p_graph_digest is null
    or coalesce(p_decision,'') !~ '^[a-f0-9]{64}$'
    or p_seconds is null or p_seconds not between 30 and 300
    or p_delay is null or p_delay not between 0 and 180 or p_seconds-p_delay<30
    or jsonb_typeof(p_sources) is distinct from 'array'
    or jsonb_array_length(p_sources) not between 1 and 14 or octet_length(p_sources::text)>32768
    or jsonb_typeof(p_status) is distinct from 'object' then
    raise exception 'Invalid graph operation review' using errcode='22023'; end if;
  perform pg_advisory_xact_lock(hashtextextended(p_id::text,0));
  acknowledgement:=public.read_graph_operation_admission(p_workspace,p_id,p_root,p_node,p_graph_digest,
    p_decision,p_route,p_source,p_caption_source,p_seconds,p_delay);
  if acknowledgement is not null then return acknowledgement; end if;
  if exists(select from private.durable_jobs where id=p_id) then
    raise exception 'Existing attempt cannot be replaced' using errcode='23505'; end if;

  select r.* into tree from private.route_roots r join private.durable_jobs q on q.id=r.root_id
    where r.root_id=p_root and q.workspace_id=p_workspace and q.actor_id=actor
      and r.graph_requested and r.graph_digest=p_graph_digest for update of r;
  if not found or tree.stopped_at is not null or tree.expires_at<=clock_timestamp()+make_interval(secs=>p_seconds)
    or tree.revision>=16 then raise exception 'Graph window or capacity unavailable' using errcode='42501'; end if;
  graph:=public.review_route_graph(p_workspace,p_root,false,null);
  select value into node from jsonb_array_elements(graph->'nodes') where value->>'id'=p_node;
  select value into definition from jsonb_array_elements(tree.graph_plan->'tasks') where value->>'id'=p_node;
  if graph->>'state' is distinct from 'bound' or graph->>'graph_digest' is distinct from p_graph_digest
    or node is null or definition is null or node->>'ready' is distinct from 'true'
    or coalesce(node->>'action','') not in ('tool','knowledge','media')
    or node->'dependency_sources' is distinct from p_sources
    or jsonb_build_object('skipped_dependencies',coalesce(node->'skipped_dependencies','[]'::jsonb),
        'unavailable_dependencies',coalesce(node->'unavailable_dependencies','[]'::jsonb)) is distinct from p_status then
    raise exception 'Graph operation or dependencies changed' using errcode='23505'; end if;
  if exists(select from jsonb_array_elements(p_sources) s
      where private.route_source(p_workspace,actor,(s->>'id')::uuid)->>'digest' is distinct from s->>'digest') then
    raise exception 'Graph source no longer released' using errcode='42501'; end if;
  select coalesce(jsonb_agg(s-'excerpt' order by ordinal),'[]'::jsonb) into refs
    from jsonb_array_elements(p_sources) with ordinality t(s,ordinal);
  select coalesce(jsonb_agg(jsonb_build_object('id',s->>'id','digest',s->>'digest') order by ordinal),'[]'::jsonb)
    into peers from jsonb_array_elements(p_sources) with ordinality t(s,ordinal) where ordinal>1;
  original_source:=(p_sources->0->>'id')::uuid;
  original_digest:=p_sources->0->>'digest';
  capacity:=public.compute_availability(p_workspace);

  if node->>'action' in ('tool','knowledge') then
    if p_route is not null or p_source is not null or p_caption_source is not null
      or coalesce(capacity->'denied','[]'::jsonb) ? 'workflow_run' then
      raise exception 'Workflow operation unavailable' using errcode='42501'; end if;
    -- Reuse the already scoped pure-tool plan and its existing queue admission.
    result:=public.submit_graph_tool_node(p_workspace,p_id,p_root,p_node,p_graph_digest,true);
  else
    family:=node->>'family';
    if jsonb_typeof(p_route) is distinct from 'object' or p_route->>'family' is distinct from family
      or p_route->>'workspace' is distinct from p_workspace::text
      or coalesce(capacity->'denied','[]'::jsonb) ? 'neural_media'
      or not exists(select from jsonb_array_elements(capacity->'listeners') item
        where item->'route'=p_route and item->'available'='true'::jsonb) then
      raise exception 'Registered media route unavailable' using errcode='42501'; end if;
    if family in ('image-filter','audio-filter','video-frame','video-clip') and
      (p_route->>'model' is distinct from 'thinkframe-codec' or p_route->>'device' is distinct from 'cpu'
        or (node->>'seed')::integer<>0) then
      raise exception 'Registered offline processor required' using errcode='42501'; end if;
    if family='image-filter' and node->>'prompt' not in ('resize-png','square-crop','rotate-right','mirror','grayscale','contrast')
      or family='video-frame' and node->>'prompt' not in ('frame-0s','frame-1s','frame-3s')
      or family='video-clip' and node->>'prompt' not in ('clip-0-3s','clip-3-6s','clip-0-6s') then
      raise exception 'Unsupported media processor setting' using errcode='22023'; end if;
    -- Existing media admission validates exact source versions, allowed MIME,
    -- captions, model identity, quotas and immutable request reuse. Text-only
    -- generation correctly has no input source; it is not given a fake token.
    result:=private.neural_jobs_impl(p_workspace,'submit',p_id,p_route,node->>'prompt',
      (node->>'seed')::integer,true,p_source,p_caption_source);
    select * into j from private.durable_jobs where id=p_id and workspace_id=p_workspace
      and actor_id=actor and kind='neural_media' and state='queued' and attempt=0;
    if not found then raise exception 'Media queue admission changed' using errcode='23505'; end if;
    update private.route_roots set revision=revision+1 where root_id=p_root and revision=tree.revision
      and revision<16 and stopped_at is null and expires_at>clock_timestamp()+make_interval(secs=>p_seconds)
      returning * into tree;
    if not found then raise exception 'Graph revision changed' using errcode='40001'; end if;
    insert into private.route_decisions(id,model,decision,source_id,source_digest,grouped,peers)
      values(p_id,'media:'||family,p_decision,original_source,original_digest,true,peers);
    insert into private.route_legs(id,root_id,revision,hosted_tokens,local_output,graph_node)
      values(p_id,p_root,tree.revision,0,0,p_node);
  end if;

  reviewed:=jsonb_build_object('graph_digest',p_graph_digest,'node',p_node,
    'definition_digest',encode(sha256(convert_to(definition::text,'UTF8')),'hex'),
    'sources',refs,'status',p_status,'route',p_route,'source',p_source,
    'caption_source',p_caption_source,'seconds',p_seconds,'delay',p_delay);
  update private.route_decisions set graph_review_digest=p_decision,graph_operation_review=reviewed
    where id=p_id and graph_review_digest is null and graph_operation_review is null;
  if not found then raise exception 'Graph review already consumed' using errcode='23505'; end if;
  update private.durable_jobs set available_at=created_at+make_interval(secs=>p_delay),
      deadline=least(deadline,created_at+make_interval(secs=>p_seconds),tree.expires_at)
    where id=p_id and state='queued' and attempt=0 and effect_started_at is null and cancel_requested_at is null;
  if not found then raise exception 'Graph attempt already started' using errcode='23505'; end if;
  return public.read_graph_operation_admission(p_workspace,p_id,p_root,p_node,p_graph_digest,
    p_decision,p_route,p_source,p_caption_source,p_seconds,p_delay);
end
$body$;

-- Unreviewed legacy graph-operation entry points are internal compatibility
-- implementations, not alternate caller paths around exact review binding.
revoke all on function public.submit_graph_tool_node(uuid,uuid,uuid,text,text,boolean),
  public.submit_graph_media_node(uuid,uuid,uuid,text,text,boolean,jsonb,text,text)
  from public,anon,authenticated,service_role;
revoke all on function public.read_graph_operation_admission(uuid,uuid,uuid,text,text,text,jsonb,text,text,integer,integer),
  public.submit_reviewed_graph_operation(uuid,uuid,uuid,text,text,text,boolean,jsonb,jsonb,jsonb,text,text,integer,integer)
  from public,anon,authenticated,service_role;
grant execute on function public.read_graph_operation_admission(uuid,uuid,uuid,text,text,text,jsonb,text,text,integer,integer),
  public.submit_reviewed_graph_operation(uuid,uuid,uuid,text,text,text,boolean,jsonb,jsonb,jsonb,text,text,integer,integer)
  to authenticated;

create function private.graph_operation_dispatch_current(p_id uuid,p_worker uuid,p_fence bigint)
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
  return definition is not null and d.graph_operation_review->>'definition_digest' =
    encode(sha256(convert_to(definition::text,'UTF8')),'hex');
end
$body$;
revoke all on function private.graph_operation_dispatch_current(uuid,uuid,bigint)
  from public,anon,authenticated,service_role;

alter function private.read_tool_workflow_context_impl(uuid,uuid,bigint)
  rename to read_tool_workflow_context_before_graph_review;
revoke all on function private.read_tool_workflow_context_before_graph_review(uuid,uuid,bigint)
  from public,anon,authenticated,service_role;
create function private.read_tool_workflow_context_impl(p_id uuid,p_worker uuid,p_fence bigint)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare context jsonb;
begin
  context:=private.read_tool_workflow_context_before_graph_review(p_id,p_worker,p_fence);
  if not private.graph_operation_dispatch_current(p_id,p_worker,p_fence) then
    raise exception 'Graph operation authorization changed' using errcode='42501'; end if;
  return context;
end
$body$;
revoke all on function private.read_tool_workflow_context_impl(uuid,uuid,bigint)
  from public,anon,authenticated,service_role;
grant execute on function private.read_tool_workflow_context_impl(uuid,uuid,bigint) to service_role;

alter function public.neural_context(uuid,uuid,bigint) rename to neural_context_before_graph_review;
alter function public.neural_context_before_graph_review(uuid,uuid,bigint) set schema private;
revoke all on function private.neural_context_before_graph_review(uuid,uuid,bigint)
  from public,anon,authenticated,service_role;
create function public.neural_context(p_id uuid,p_worker uuid,p_fence bigint)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare context jsonb;
begin
  context:=private.neural_context_before_graph_review(p_id,p_worker,p_fence);
  if context is null or not private.graph_operation_dispatch_current(p_id,p_worker,p_fence) then return null; end if;
  return context;
end
$body$;
revoke all on function public.neural_context(uuid,uuid,bigint) from public,anon,authenticated,service_role;
grant execute on function public.neural_context(uuid,uuid,bigint) to service_role;

commit;
