-- Exact source-PTS interval evidence in the existing neural job and chunk ledger.
-- This profile covers [0,120s), with sparse visual samples and measured PCM/CTC
-- clocks. It makes no assertion about total source duration or continuous video.
begin;

alter table private.neural_media_chunk_attempts
  drop constraint neural_media_chunk_attempts_cpu_seconds_reserved_check;
alter table private.neural_media_chunk_attempts add constraint neural_media_chunk_attempts_cpu_seconds_reserved_check
  check(cpu_seconds_reserved in (440,660));
alter table private.neural_media_chunk_attempts
  drop constraint neural_media_chunk_attempts_wall_seconds_reserved_check;
alter table private.neural_media_chunk_attempts add constraint neural_media_chunk_attempts_wall_seconds_reserved_check
  check(wall_seconds_reserved in (230,330));

-- Operation readiness is an authenticated worker observation, not a queue or
-- an execution grant. Legacy workers cannot claim this new timed operation.
create table private.neural_operation_readiness (
  worker_id uuid not null,
  identity text not null check(identity ~ '^[a-f0-9]{64}$'),
  workspace_id uuid not null references public.workspaces(id) on delete cascade,
  route jsonb not null check(jsonb_typeof(route)='object' and octet_length(route::text)<=1024),
  operation text not null check(operation='video_intervals_ctc_v1'),
  ready boolean not null,
  observed_at timestamptz not null,
  claimed_job uuid references private.durable_jobs(id) on delete set null,
  claimed_fence bigint,
  primary key(worker_id,identity)
);
create index neural_operation_workspace on private.neural_operation_readiness(workspace_id,observed_at desc);
alter table private.neural_operation_readiness enable row level security;
alter table private.neural_operation_readiness force row level security;
revoke all on private.neural_operation_readiness from public,anon,authenticated,service_role;

create function private.video_operation_ready(p_workspace uuid,p_route jsonb,p_worker uuid default null,
  p_job uuid default null,p_fence bigint default null)
returns boolean language sql security definer set search_path='' as $$
  select exists(select 1 from private.neural_operation_readiness r
    where r.workspace_id=p_workspace and r.route=p_route and r.ready
      and r.identity=encode(sha256(convert_to(p_route::text,'UTF8')),'hex')
      and (p_worker is null or r.worker_id=p_worker)
      and (p_job is null or (r.claimed_job=p_job and r.claimed_fence=p_fence))
      and (r.observed_at>clock_timestamp()-interval '45 seconds' or exists(
        select 1 from private.durable_jobs q where q.id=r.claimed_job and q.worker_id=r.worker_id
          and q.fence=r.claimed_fence and q.state='running' and q.lease_until>clock_timestamp()
          and q.deadline>clock_timestamp() and q.cancel_requested_at is null)))
$$;
revoke all on function private.video_operation_ready(uuid,jsonb,uuid,uuid,bigint) from public,anon,authenticated,service_role;

create function public.read_neural_operation_capabilities(p_workspace uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); capacity jsonb; routes jsonb;
begin
  capacity:=public.compute_availability(p_workspace);
  if actor is null or capacity->>'actor_id' is distinct from actor::text
    or capacity->>'workspace_id' is distinct from p_workspace::text then
    raise exception 'Caller compute scope required' using errcode='42501'; end if;
  select coalesce(jsonb_agg(jsonb_build_object('route',l->'route','operation','video_intervals_ctc_v1',
      'ready',not(coalesce(capacity->'denied','[]'::jsonb) ? 'neural_media')
        and private.video_operation_ready(p_workspace,l->'route'),
      'observed',l->'observed')),'[]'::jsonb) into routes
    from jsonb_array_elements(capacity->'listeners') l where l#>>'{route,family}'='video-understanding';
  return jsonb_build_object('workspace_id',p_workspace,'actor_id',actor,'routes',routes);
end $$;
revoke all on function public.read_neural_operation_capabilities(uuid) from public,anon,authenticated,service_role;
grant execute on function public.read_neural_operation_capabilities(uuid) to authenticated;

create function public.claim_neural_job(p_worker uuid,p_lease_seconds integer,p_routes jsonb,p_operations jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare item jsonb; advertised jsonb; job jsonb; route_key text;
begin
  if auth.role() is distinct from 'service_role' or p_worker is null
    or p_lease_seconds is null or p_lease_seconds not between 3 and 60
    or jsonb_typeof(p_routes) is distinct from 'array' or jsonb_array_length(p_routes) not between 1 and 16
    or jsonb_typeof(p_operations) is distinct from 'array' or jsonb_array_length(p_operations)>16
    or octet_length(p_routes::text)>16384 or octet_length(p_operations::text)>17408 then
    raise exception 'Bounded authenticated worker capability inventory required' using errcode='42501'; end if;
  if exists(select 1 from jsonb_array_elements(p_operations) v where jsonb_typeof(v) is distinct from 'object'
      or not(v ?& array['route','ready']) or v-array['route','ready']<>'{}'::jsonb
      or jsonb_typeof(v->'ready') is distinct from 'boolean' or v#>>'{route,family}' is distinct from 'video-understanding'
      or not exists(select 1 from jsonb_array_elements(p_routes) r where r=v->'route'))
    or (select count(*) from jsonb_array_elements(p_operations))<>
       (select count(distinct v->'route') from jsonb_array_elements(p_operations) v)
    or exists(select 1 from jsonb_array_elements(p_routes) r where r->>'family'='video-understanding'
      and not exists(select 1 from jsonb_array_elements(p_operations) v where v->'route'=r)) then
    raise exception 'Exact operation readiness observations required' using errcode='22023'; end if;
  delete from private.neural_operation_readiness r where (r.worker_id,r.identity) in (
    select stale.worker_id,stale.identity from private.neural_operation_readiness stale
      where stale.observed_at<clock_timestamp()-interval '1 day' and not exists(
        select 1 from private.durable_jobs q where q.id=stale.claimed_job and q.fence=stale.claimed_fence
          and q.state='running' and q.lease_until>clock_timestamp())
      order by stale.observed_at limit 64 for update skip locked);
  for item in select value from jsonb_array_elements(p_operations) loop
    advertised:=item->'route'; route_key:=encode(sha256(convert_to(advertised::text,'UTF8')),'hex');
    insert into private.neural_operation_readiness(worker_id,identity,workspace_id,route,operation,ready,observed_at)
      values(p_worker,route_key,(advertised->>'workspace')::uuid,advertised,'video_intervals_ctc_v1',(item->>'ready')::boolean,clock_timestamp())
      on conflict(worker_id,identity) do update set ready=excluded.ready,observed_at=excluded.observed_at;
  end loop;
  job:=public.claim_neural_job(p_worker,p_lease_seconds,p_routes);
  if job is not null then
    select n.route into advertised from private.neural_media n where n.id=(job->>'id')::uuid;
    update private.neural_operation_readiness set claimed_job=(job->>'id')::uuid,claimed_fence=(job->>'fence')::bigint
      where worker_id=p_worker and neural_operation_readiness.route=advertised;
  end if;
  return job;
end $$;
revoke all on function public.claim_neural_job(uuid,integer,jsonb,jsonb) from public,anon,authenticated,service_role;
grant execute on function public.claim_neural_job(uuid,integer,jsonb,jsonb) to service_role;

create function private.video_execution_contract(p_route jsonb,p_source jsonb,p_sha text,p_manifest jsonb,
  p_seconds integer,p_delay integer)
returns jsonb language plpgsql immutable set search_path='' as $$
declare bounded jsonb; expected jsonb; chunks jsonb;
begin
  bounded:=private.graph_media_execution_contract(p_route,'Describe the visible content in this sampled frame.');
  if p_route->>'family' is distinct from 'video-understanding' or p_route->>'speech_device' is distinct from 'cpu'
    or p_source->>'mime' not in ('video/mp4','video/quicktime','video/webm','video/x-matroska')
    or coalesce(p_sha,'') !~ '^[a-f0-9]{64}$' or jsonb_typeof(p_source->'size') is distinct from 'number'
    or coalesce(p_source->>'size','') !~ '^[0-9]{2,7}$' or (p_source->>'size')::integer not between 44 and 4194304
    or p_seconds is null or p_seconds not between 30 and 300 or p_delay is null or p_delay not between 0 and 180
    or p_seconds-p_delay<30 or jsonb_typeof(p_manifest) is distinct from 'object' then
    raise exception 'Exact bounded video source contract required' using errcode='22023'; end if;
  select jsonb_agg(jsonb_build_object('ordinal',i,'start_ms',(i-1)*20000,'end_ms',i*20000,
      'input_sha256',p_sha,'input_bytes',p_source->'size') order by i) into chunks from generate_series(1,6) i;
  expected:=jsonb_build_object('schema','thinkframe.video-interval-manifest.v1','source_sha256',p_sha,
    'source_bytes',p_source->'size','source_mime',p_source->'mime','window_start_ms',0,'window_end_ms',120000,
    'interval_ms',20000,'interval_count',6,'coverage','bounded_source_pts_window','full_source_duration_known',false,'chunks',chunks);
  if p_manifest is distinct from expected then raise exception 'Immutable video source ranges changed' using errcode='22023'; end if;
  return jsonb_build_object('schema','thinkframe.neural-video-intervals.v1','family','video-understanding','operation','video-intervals',
    'memory_mib',p_route->'memory_mib','source_bytes',p_source->'size','caption_bytes',0,
    'output_bytes',8192,'output_mime','text/plain','checkpoint_bytes',49152,
    'wall_seconds',1980,'cpu_seconds',3960,'request_seconds',p_seconds,'delay_seconds',p_delay,
    'job_attempt_limit',2,'interval_attempt_limit',1,'manifest',expected,
    'required_operation_capability','video_intervals_ctc_v1',
    'parameters',jsonb_build_object('question','Describe the visible content in this sampled frame.',
      'input_tokens',128,'new_tokens',40,'sample',false,'frames',6,'frame_width',384,'frame_height',384,
      'sample_interval_ms',4000,'source_pixels',4194304,'audio_sample_rate',16000,'audio_channels',1,
      'audio_pcm_bits',16,'audio_words',512,'audio_cues',128,'timing','source_pts_and_ctc_pcm_offsets','continuous_comprehension',false));
end $$;
revoke all on function private.video_execution_contract(jsonb,jsonb,text,jsonb,integer,integer)
  from public,anon,authenticated,service_role;

create or replace function private.claim_neural_job(p_worker uuid,p_lease_seconds integer,p_routes jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare j private.durable_jobs%rowtype;
begin
  if p_worker is null or p_lease_seconds is null or p_lease_seconds not between 3 and 60
    or jsonb_typeof(p_routes) is distinct from 'array' or jsonb_array_length(p_routes) not between 1 and 16 then
    raise exception 'Invalid worker' using errcode='22023'; end if;
  perform private.reap_durable_jobs_impl(20);
  delete from private.neural_media where id in (select n.id from private.neural_media n
    join private.durable_jobs q on n.id=q.id where n.expires_at<=clock_timestamp() and q.state not in ('queued','running')
    order by n.expires_at limit 20 for update of q skip locked);
  select q.* into j from private.durable_jobs q join private.neural_media n on n.id=q.id
    where q.kind='neural_media' and q.state='queued' and q.available_at<=clock_timestamp()
      and q.deadline>clock_timestamp() and q.cancel_requested_at is null and q.attempt<q.max_attempts
      and n.expires_at>clock_timestamp() and n.route in (select value from jsonb_array_elements(p_routes))
      and private.job_actor_allowed(q.workspace_id,q.actor_id)
      and private.entitlement_job_allowed(q.workspace_id,q.kind,q.id,true)
      and private.entitlement_compute_allowed(q.workspace_id,n.route->>'device',q.deadline)
      and (n.prompt<>'video-intervals' or n.route->>'family'<>'video-understanding'
        or private.video_operation_ready(q.workspace_id,n.route,p_worker))
    order by q.available_at,q.created_at,q.id limit 1 for update of q skip locked;
  if not found then return null; end if;
  perform private.refresh_workspace_entitlements(j.workspace_id);
  if not private.entitlement_job_allowed(j.workspace_id,j.kind,j.id,true) then return null; end if;
  update private.durable_jobs set state='running',worker_id=p_worker,attempt=attempt+1,fence=fence+1,
    lease_until=least(deadline,clock_timestamp()+make_interval(secs=>p_lease_seconds)),
    heartbeat_at=clock_timestamp(),updated_at=clock_timestamp() where id=j.id returning * into j;
  perform private.record_job_event(j,'CLAIMED');
  return private.job_projection(j);
end $$;
revoke all on function private.claim_neural_job(uuid,integer,jsonb) from public,anon,authenticated,service_role;

alter function public.authorize_graph_media_operation(uuid,uuid,text,text,uuid,text,jsonb,boolean)
  rename to authorize_graph_media_before_video;
alter function public.authorize_graph_media_before_video(uuid,uuid,text,text,uuid,text,jsonb,boolean) set schema private;
revoke all on function private.authorize_graph_media_before_video(uuid,uuid,text,text,uuid,text,jsonb,boolean)
  from public,anon,authenticated,service_role;
create function public.authorize_graph_media_operation(p_workspace uuid,p_root uuid,p_graph_digest text,
  p_node text,p_request_id uuid,p_review_digest text,p_contract jsonb,p_consent boolean)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare actor uuid:=auth.uid(); tree private.route_roots%rowtype; graph jsonb; node jsonb; definition jsonb;
  selection jsonb:=p_contract->'selection'; execution jsonb; current_sources jsonb; sources jsonb; receipts jsonb;
  previous jsonb; fresh jsonb; grant_row jsonb; capacity jsonb; seconds integer; delay integer;
begin
  if selection->>'prompt' is distinct from 'video-intervals' or selection#>>'{route,family}' is distinct from 'video-understanding' then
    return private.authorize_graph_media_before_video(p_workspace,p_root,p_graph_digest,p_node,p_request_id,
      p_review_digest,p_contract,p_consent); end if;
  if actor is null or not private.job_actor_allowed(p_workspace,actor) or p_consent is distinct from true
    or p_request_id is null or p_request_id=p_root or coalesce(p_node,'') !~ '^[a-z][a-z0-9_-]{0,15}$'
    or coalesce(p_graph_digest,'') !~ '^[a-f0-9]{64}$' or coalesce(p_review_digest,'') !~ '^[a-f0-9]{64}$'
    or jsonb_typeof(p_contract) is distinct from 'object' or octet_length(p_contract::text)>32768
    or jsonb_typeof(p_contract->'seconds') is distinct from 'number' or coalesce(p_contract->>'seconds','') !~ '^[0-9]{2,3}$'
    or jsonb_typeof(p_contract->'delay') is distinct from 'number' or coalesce(p_contract->>'delay','') !~ '^(0|[1-9][0-9]{0,2})$'
    or private.graph_media_payload_digest(p_contract) is distinct from p_review_digest
    or jsonb_typeof(selection) is distinct from 'object'
    or not(selection ?& array['route','source','caption','prompt','seed','source_sha256','caption_sha256','execution_contract'])
    or (selection-array['route','source','caption','prompt','seed','source_sha256','caption_sha256','execution_contract'])<>'{}'::jsonb
    or selection->'caption' is distinct from 'null'::jsonb or selection->'caption_sha256' is distinct from 'null'::jsonb
    or selection->'seed' is distinct from '0'::jsonb then
    raise exception 'Independent aggregate media consent required' using errcode='42501'; end if;
  seconds:=(p_contract->>'seconds')::integer; delay:=(p_contract->>'delay')::integer;
  select r.* into tree from private.route_roots r join private.durable_jobs j on j.id=r.root_id
    where r.root_id=p_root and j.workspace_id=p_workspace and j.actor_id=actor
      and r.graph_requested and r.graph_digest=p_graph_digest for update of r;
  if not found then raise exception 'Graph revision unavailable' using errcode='42501'; end if;
  perform pg_advisory_xact_lock(hashtextextended(p_request_id::text,0));
  previous:=private.graph_media_grant(p_root,p_node,p_request_id);
  if previous is not null then
    if previous->>'review_digest' is distinct from p_review_digest then
      raise exception 'Video interval request identity was already reviewed' using errcode='23505'; end if;
    return public.read_graph_media_authorization(p_workspace,p_root,p_graph_digest,p_node,p_request_id,p_review_digest,
      selection->'route',selection->'source'->>'token',null,seconds,delay);
  end if;
  if tree.stopped_at is not null or tree.expires_at<=clock_timestamp()+make_interval(secs=>seconds)
    or private.graph_node_cancelled(p_root,p_node) then
    raise exception 'Graph authorization window unavailable' using errcode='42501'; end if;
  if exists(select 1 from jsonb_array_elements(tree.graph_authorizations) g where g->>'node'=p_node
      and g->>'revoked_at' is null and coalesce((g->>'expires_at')::timestamptz,tree.expires_at)>clock_timestamp())
    or exists(select 1 from private.route_roots r where r.graph_authorizations @>
      jsonb_build_array(jsonb_build_object('request_id',p_request_id)))
    or exists(select 1 from private.durable_jobs where id=p_request_id)
    or exists(select 1 from private.route_legs where root_id=p_root and graph_node=p_node) then
    raise exception 'Existing video interval operation requires review or revocation' using errcode='23505'; end if;
  graph:=public.review_route_graph(p_workspace,p_root,false,null);
  select value into node from jsonb_array_elements(graph->'nodes') where value->>'id'=p_node;
  select value into definition from jsonb_array_elements(tree.graph_plan->'tasks') where value->>'id'=p_node;
  if graph->>'state' is distinct from 'bound' or node is null or definition is null
    or node->>'action' is distinct from 'media' or node->>'ready' is distinct from 'true' or node->>'job_id' is not null
    or definition->>'prompt' is distinct from 'video-intervals' or definition->'seed' is distinct from '0'::jsonb
    or selection->'route'->>'workspace' is distinct from p_workspace::text
    or selection->'route'->>'family' is distinct from definition->>'family' then
    raise exception 'Exact released video interval graph node required' using errcode='42501'; end if;
  current_sources:=private.graph_media_sources(p_workspace,actor,definition,selection->'source'->>'token',null);
  execution:=private.video_execution_contract(selection->'route',current_sources->'source',
    selection->>'source_sha256',selection#>'{execution_contract,manifest}',seconds,delay);
  if selection->'source' is distinct from current_sources->'source'
    or selection->'execution_contract' is distinct from execution then
    raise exception 'Video interval source or aggregate execution contract changed' using errcode='23505'; end if;
  sources:=node->'dependency_sources';
  if jsonb_typeof(sources) is distinct from 'array' or jsonb_array_length(sources) not between 1 and 14
    or exists(select 1 from jsonb_array_elements(sources) s where
      private.route_source(p_workspace,actor,(s->>'id')::uuid)->>'digest' is distinct from s->>'digest') then
    raise exception 'Released dependency receipts changed' using errcode='42501'; end if;
  capacity:=public.compute_availability(p_workspace);
  if coalesce(capacity->'denied','[]'::jsonb) ? 'neural_media' or not exists(
    select 1 from jsonb_array_elements(capacity->'listeners') listener where listener->'route'=selection->'route') then
    raise exception 'Registered timed video deployment unavailable' using errcode='42501'; end if;
  if not private.video_operation_ready(p_workspace,selection->'route') then
    raise exception 'Registered timed video operation unavailable' using errcode='42501'; end if;
  fresh:=private.graph_media_review_contract(p_workspace,actor,p_root,p_graph_digest,p_request_id,node,selection,seconds,delay);
  if fresh is distinct from p_contract or private.graph_media_payload_digest(fresh) is distinct from p_review_digest then
    raise exception 'Exact video interval review changed; renewed approval required' using errcode='23505'; end if;
  select jsonb_agg(s-'excerpt' order by ordinal) into receipts
    from jsonb_array_elements(sources) with ordinality ordered(s,ordinal);
  grant_row:=jsonb_build_object('schema','thinkframe.graph-media-video-authorization.v1','grant_id',gen_random_uuid(),
    'root_id',p_root,'request_id',p_request_id,'workspace_id',p_workspace,'actor_id',actor,
    'graph_digest',p_graph_digest,'node',p_node,'action','media',
    'definition_digest',encode(sha256(convert_to(definition::text,'UTF8')),'hex'),
    'review_digest',p_review_digest,'sources',receipts,'status',fresh->'status','selection',selection,
    'route_digest',private.graph_media_payload_digest(selection->'route'),
    'source_token',selection->'source'->>'token','caption_source_token',null,'seconds',seconds,'delay',delay,
    'resource_reservation',private.longform_resource_reservation(execution),
    'approved_at',clock_timestamp(),'expires_at',tree.expires_at);
  grant_row:=grant_row||jsonb_build_object('grant_digest',private.graph_media_payload_digest(grant_row),'revoked_at',null);
  if jsonb_array_length(tree.graph_authorizations)>=256
    or octet_length((tree.graph_authorizations||jsonb_build_array(grant_row))::text)>524288 then
    raise exception 'Graph authorization history capacity' using errcode='22023'; end if;
  update private.route_roots set graph_authorizations=graph_authorizations||jsonb_build_array(grant_row)
    where root_id=p_root and graph_digest=p_graph_digest;
  return public.read_graph_media_authorization(p_workspace,p_root,p_graph_digest,p_node,p_request_id,p_review_digest,
    selection->'route',selection->'source'->>'token',null,seconds,delay);
end
$body$;
revoke all on function public.authorize_graph_media_operation(uuid,uuid,text,text,uuid,text,jsonb,boolean)
  from public,anon,authenticated,service_role;
grant execute on function public.authorize_graph_media_operation(uuid,uuid,text,text,uuid,text,jsonb,boolean) to authenticated;

alter function private.graph_media_admission_blocker(uuid,jsonb,jsonb) rename to graph_media_blocker_before_video;
revoke all on function private.graph_media_blocker_before_video(uuid,jsonb,jsonb) from public,anon,authenticated,service_role;
create function private.graph_media_admission_blocker(p_root uuid,p_node jsonb,p_grant jsonb)
returns text language plpgsql security definer set search_path='' as $body$
declare tree private.route_roots%rowtype; workspace uuid; actor uuid; selection jsonb; definition jsonb;
  current_sources jsonb; execution jsonb; reservation jsonb; receipts jsonb; capacity jsonb; fresh jsonb;
  seconds integer; delay integer;
begin
  if p_grant->>'schema' is distinct from 'thinkframe.graph-media-video-authorization.v1' then
    return private.graph_media_blocker_before_video(p_root,p_node,p_grant); end if;
  select * into tree from private.route_roots where root_id=p_root;
  select workspace_id,actor_id into workspace,actor from private.durable_jobs where id=p_root;
  if tree.graph_media_history_uncertain then return 'MEDIA_ROOT_RECONCILIATION_REQUIRED'; end if;
  if tree.root_id is null or p_grant->>'payload_erased_at' is not null then return 'MEDIA_AUTHORIZATION_REQUIRED'; end if;
  if p_grant->>'revoked_at' is not null then return 'MEDIA_AUTHORIZATION_REVOKED'; end if;
  if (p_grant->>'expires_at')::timestamptz<=clock_timestamp() then return 'MEDIA_AUTHORIZATION_EXPIRED'; end if;
  if not private.graph_authorization_current(p_root,p_node->>'id',p_grant->>'grant_digest',
      p_grant->>'definition_digest',workspace,actor) then return 'MEDIA_AUTHORIZATION_CHANGED'; end if;
  if p_node->>'ready' is distinct from 'true' or p_node->>'job_id' is not null then return 'MEDIA_DEPENDENCIES_PENDING'; end if;
  selection:=p_grant->'selection'; seconds:=(p_grant->>'seconds')::integer; delay:=(p_grant->>'delay')::integer;
  select value into definition from jsonb_array_elements(tree.graph_plan->'tasks') where value->>'id'=p_node->>'id';
  if definition is null or definition->>'action' is distinct from 'media'
    or definition->>'prompt' is distinct from 'video-intervals' or selection->'prompt' is distinct from definition->'prompt'
    or selection->'seed' is distinct from definition->'seed' or definition->'seed' is distinct from '0'::jsonb
    or selection->'route'->>'family' is distinct from definition->>'family'
    or selection->'route'->>'workspace' is distinct from workspace::text then return 'MEDIA_OPERATION_CHANGED'; end if;
  select coalesce(jsonb_agg(s-'excerpt' order by ordinal),'[]'::jsonb) into receipts
    from jsonb_array_elements(p_node->'dependency_sources') with ordinality ordered(s,ordinal);
  if p_grant->'sources' is distinct from receipts or exists(select 1 from jsonb_array_elements(receipts) s
    where private.route_source(workspace,actor,(s->>'id')::uuid)->>'digest' is distinct from s->>'digest') then
    return 'MEDIA_DEPENDENCY_RECEIPTS_CHANGED'; end if;
  fresh:=private.graph_media_review_contract(workspace,actor,p_root,tree.graph_digest,
    (p_grant->>'request_id')::uuid,p_node,selection,seconds,delay);
  if private.graph_media_payload_digest(fresh) is distinct from p_grant->>'review_digest' then return 'MEDIA_REVIEW_CHANGED'; end if;
  begin
    current_sources:=private.graph_media_sources(workspace,actor,definition,p_grant->>'source_token',null);
    execution:=private.video_execution_contract(selection->'route',current_sources->'source',
      selection->>'source_sha256',selection#>'{execution_contract,manifest}',seconds,delay);
  exception when sqlstate '42501' or sqlstate '22023' then return 'MEDIA_PRIVATE_SOURCE_OR_CONTRACT_CHANGED';
  end;
  if selection->'source' is distinct from current_sources->'source' or selection->'execution_contract' is distinct from execution
    or selection->'caption' is distinct from 'null'::jsonb or selection->'caption_sha256' is distinct from 'null'::jsonb then
    return 'MEDIA_PRIVATE_SOURCE_OR_CONTRACT_CHANGED'; end if;
  reservation:=private.longform_resource_reservation(execution);
  if p_grant->'resource_reservation' is distinct from reservation then return 'MEDIA_RESOURCE_CONTRACT_CHANGED'; end if;
  if tree.expires_at<=clock_timestamp()+make_interval(secs=>seconds)
    or (p_grant->>'expires_at')::timestamptz<=clock_timestamp()+make_interval(secs=>seconds) then
    return 'MEDIA_AUTHORIZATION_WINDOW_EXPIRED'; end if;
  if tree.revision>=16 then return 'OBJECTIVE_REVISION_CAPACITY'; end if;
  if tree.graph_media_requests_reserved+1>tree.graph_media_request_limit then return 'MEDIA_ROOT_ATTEMPT_CAPACITY'; end if;
  if tree.graph_media_wall_seconds_reserved+(reservation->>'wall_seconds')::integer>tree.graph_media_wall_seconds_limit then
    return 'MEDIA_ROOT_PROCESSING_CAPACITY'; end if;
  if tree.graph_media_cpu_seconds_reserved+(reservation->>'cpu_seconds')::integer>tree.graph_media_cpu_seconds_limit then
    return 'MEDIA_ROOT_CPU_CAPACITY'; end if;
  if tree.graph_media_storage_bytes_reserved+(reservation->>'storage_bytes')::integer>tree.graph_media_storage_bytes_limit then
    return 'MEDIA_ROOT_STORAGE_CAPACITY'; end if;
  if not private.job_actor_allowed(workspace,actor) then return 'WORKSPACE_POLICY_BLOCKED'; end if;
  capacity:=public.compute_availability(workspace);
  if coalesce(capacity->'denied','[]'::jsonb) ? 'neural_media' then return 'WORKSPACE_MEDIA_POLICY_BLOCKED'; end if;
  if not exists(select 1 from jsonb_array_elements(capacity->'listeners') listener
      where listener->'route'=selection->'route') then return 'MEDIA_WORKER_UNAVAILABLE'; end if;
  if not private.video_operation_ready(workspace,selection->'route') then return 'MEDIA_OPERATION_CAPABILITY_UNAVAILABLE'; end if;
  if not exists(select 1 from jsonb_array_elements(capacity->'listeners') listener
      where listener->'route'=selection->'route' and listener->'available'='true'::jsonb) then return 'MEDIA_DEVICE_CAPACITY'; end if;
  if exists(select 1 from private.durable_jobs where workspace_id=workspace and actor_id=actor
      and kind='neural_media' and state in ('queued','running')) then return 'MEDIA_ACTOR_QUEUE_CAPACITY'; end if;
  if (select count(*) from private.durable_jobs where workspace_id=workspace and kind='neural_media'
      and state in ('queued','running'))>=4 then return 'MEDIA_WORKSPACE_QUEUE_CAPACITY'; end if;
  if (select count(*) from private.durable_jobs where workspace_id=workspace and actor_id=actor
      and kind='neural_media' and created_at>clock_timestamp()-interval '24 hours')>=20 then return 'MEDIA_DAILY_CAPACITY'; end if;
  return null;
end
$body$;
revoke all on function private.graph_media_admission_blocker(uuid,jsonb,jsonb) from public,anon,authenticated,service_role;

alter function public.submit_reviewed_graph_operation(uuid,uuid,uuid,text,text,text,boolean,jsonb,jsonb,jsonb,text,text,integer,integer)
  rename to submit_reviewed_graph_before_video;
alter function public.submit_reviewed_graph_before_video(uuid,uuid,uuid,text,text,text,boolean,jsonb,jsonb,jsonb,text,text,integer,integer)
  set schema private;
revoke all on function private.submit_reviewed_graph_before_video(uuid,uuid,uuid,text,text,text,boolean,jsonb,jsonb,jsonb,text,text,integer,integer)
  from public,anon,authenticated,service_role;
create function public.submit_reviewed_graph_operation(p_workspace uuid,p_id uuid,p_root uuid,p_node text,
  p_graph_digest text,p_decision text,p_consent boolean,p_sources jsonb,p_status jsonb,p_route jsonb,
  p_source text,p_caption_source text,p_seconds integer,p_delay integer)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare actor uuid:=auth.uid(); grant_row jsonb; tree private.route_roots%rowtype; graph jsonb; node jsonb;
  reservation jsonb; execution jsonb; reason text; reviewed jsonb; peers jsonb; leg private.route_legs%rowtype;
begin
  grant_row:=private.graph_media_grant(p_root,p_node,p_id);
  if grant_row->>'schema' is distinct from 'thinkframe.graph-media-video-authorization.v1' then
    return private.submit_reviewed_graph_before_video(p_workspace,p_id,p_root,p_node,p_graph_digest,p_decision,
      p_consent,p_sources,p_status,p_route,p_source,p_caption_source,p_seconds,p_delay); end if;
  if auth.role() is distinct from 'service_role' or actor is null or not private.job_actor_allowed(p_workspace,actor)
    or p_consent is distinct from true then
    raise exception 'Video interval admission requires the existing internal controller' using errcode='42501'; end if;
  select r.* into tree from private.route_roots r join private.durable_jobs j on j.id=r.root_id
    where r.root_id=p_root and j.workspace_id=p_workspace and j.actor_id=actor and r.graph_requested
      and r.graph_digest=p_graph_digest and r.stopped_at is null and r.expires_at>clock_timestamp() for update of r;
  if not found then raise exception 'Graph revision unavailable' using errcode='42501'; end if;
  perform pg_advisory_xact_lock(hashtextextended(p_id::text,0));
  grant_row:=private.graph_media_grant(p_root,p_node,p_id);
  if grant_row->>'review_digest' is distinct from p_decision or grant_row->>'graph_digest' is distinct from p_graph_digest
    or grant_row->'selection'->'route' is distinct from p_route or grant_row->>'source_token' is distinct from p_source
    or p_caption_source is not null or grant_row->'status' is distinct from p_status
    or grant_row->'seconds' is distinct from to_jsonb(p_seconds) or grant_row->'delay' is distinct from to_jsonb(p_delay) then
    raise exception 'Video interval admission binding changed' using errcode='42501'; end if;
  select * into leg from private.route_legs where id=p_id;
  if found then
    if leg.root_id is distinct from p_root or leg.graph_node is distinct from p_node
      or not exists(select 1 from private.neural_media_longform where id=p_id and grant_digest=grant_row->>'grant_digest') then
      raise exception 'Video interval admission identity conflict' using errcode='23505'; end if;
    return public.read_graph_media_authorization(p_workspace,p_root,p_graph_digest,p_node,p_id,p_decision,
      p_route,p_source,null,p_seconds,p_delay);
  end if;
  if exists(select 1 from private.durable_jobs where id=p_id) then
    raise exception 'Existing attempt cannot be replaced' using errcode='23505'; end if;
  graph:=public.review_route_graph(p_workspace,p_root,false,null);
  select value into node from jsonb_array_elements(graph->'nodes') where value->>'id'=p_node;
  if node is null or node->'dependency_sources' is distinct from p_sources then
    raise exception 'Video interval dependencies changed' using errcode='23505'; end if;
  reason:=private.graph_media_admission_blocker(p_root,node,grant_row);
  if reason is not null then
    if reason like '%CAPACITY' or reason='MEDIA_WORKER_UNAVAILABLE' then raise exception '%',reason using errcode='55000'; end if;
    raise exception '%',reason using errcode='42501';
  end if;
  if not pg_try_advisory_xact_lock(hashtextextended(p_route->>'device',3901)) then
    raise exception 'MEDIA_DEVICE_CAPACITY' using errcode='55000'; end if;
  perform pg_advisory_xact_lock(hashtextextended(p_workspace::text,36));
  -- Recheck shared queue capacity after the same workspace admission lock used
  -- by existing direct neural requests. No alternate queue or worker is made.
  reason:=private.graph_media_admission_blocker(p_root,node,grant_row);
  if reason is not null then raise exception '%',reason using errcode='55000'; end if;
  reservation:=grant_row->'resource_reservation'; execution:=grant_row#>'{selection,execution_contract}';
  perform private.enqueue_durable_job_impl(p_id,p_workspace,actor,'neural_media',p_id,
    least(clock_timestamp()+make_interval(secs=>p_seconds),tree.expires_at),2);
  insert into private.neural_media(id,route,prompt,seed,source,caption_source)
    values(p_id,p_route,'video-intervals',0,grant_row#>'{selection,source}',null);
  update private.route_roots set revision=revision+1,graph_media_requests_reserved=graph_media_requests_reserved+1,
    graph_media_wall_seconds_reserved=graph_media_wall_seconds_reserved+(reservation->>'wall_seconds')::integer,
    graph_media_cpu_seconds_reserved=graph_media_cpu_seconds_reserved+(reservation->>'cpu_seconds')::integer,
    graph_media_storage_bytes_reserved=graph_media_storage_bytes_reserved+(reservation->>'storage_bytes')::integer
    where root_id=p_root and revision=tree.revision and revision<16 and graph_digest=p_graph_digest
      and stopped_at is null and expires_at>clock_timestamp()+make_interval(secs=>p_seconds)
      and graph_media_requests_reserved+1<=graph_media_request_limit
      and graph_media_wall_seconds_reserved+(reservation->>'wall_seconds')::integer<=graph_media_wall_seconds_limit
      and graph_media_cpu_seconds_reserved+(reservation->>'cpu_seconds')::integer<=graph_media_cpu_seconds_limit
      and graph_media_storage_bytes_reserved+(reservation->>'storage_bytes')::integer<=graph_media_storage_bytes_limit
      returning * into tree;
  if not found then raise exception 'MEDIA_ROOT_RESOURCE_CAPACITY' using errcode='55000'; end if;
  select coalesce(jsonb_agg(jsonb_build_object('id',s->>'id','digest',s->>'digest') order by ordinal),'[]'::jsonb)
    into peers from jsonb_array_elements(p_sources) with ordinality ordered(s,ordinal) where ordinal>1;
  reviewed:=jsonb_build_object('graph_digest',p_graph_digest,'node',p_node,
    'definition_digest',grant_row->>'definition_digest','sources',grant_row->'sources','status',p_status,
    'route',p_route,'source',p_source,'caption_source',null,'seconds',p_seconds,'delay',p_delay);
  insert into private.route_decisions(id,model,decision,source_id,source_digest,grouped,peers,graph_review_digest,graph_operation_review)
    values(p_id,'media:'||(p_route->>'family'),p_decision,(p_sources->0->>'id')::uuid,p_sources->0->>'digest',true,
      peers,p_decision,reviewed);
  update private.route_decisions set graph_authorization_digest=grant_row->>'grant_digest' where id=p_id;
  insert into private.route_legs(id,root_id,revision,hosted_tokens,local_output,graph_node,
      media_wall_seconds_reserved,media_cpu_seconds_reserved,media_storage_bytes_reserved,media_reservation_state)
    values(p_id,p_root,tree.revision,0,0,p_node,(reservation->>'wall_seconds')::integer,
      (reservation->>'cpu_seconds')::integer,(reservation->>'storage_bytes')::integer,'reserved');
  insert into private.neural_media_longform(id,root_id,grant_digest,contract,contract_digest)
    values(p_id,p_root,grant_row->>'grant_digest',execution,private.graph_media_payload_digest(execution));
  update private.durable_jobs set available_at=created_at+make_interval(secs=>p_delay),
    deadline=least(deadline,created_at+make_interval(secs=>p_seconds),tree.expires_at)
    where id=p_id and state='queued' and attempt=0 and effect_started_at is null and cancel_requested_at is null;
  if not found then raise exception 'Video interval attempt already started' using errcode='23505'; end if;
  return public.read_graph_media_authorization(p_workspace,p_root,p_graph_digest,p_node,p_id,p_decision,
    p_route,p_source,null,p_seconds,p_delay);
end
$body$;
revoke all on function public.submit_reviewed_graph_operation(uuid,uuid,uuid,text,text,text,boolean,jsonb,jsonb,jsonb,text,text,integer,integer)
  from public,anon,authenticated,service_role;
grant execute on function public.submit_reviewed_graph_operation(uuid,uuid,uuid,text,text,text,boolean,jsonb,jsonb,jsonb,text,text,integer,integer)
  to authenticated,service_role;

alter function private.graph_media_dispatch_current(uuid,uuid,bigint) rename to graph_media_dispatch_before_video;
revoke all on function private.graph_media_dispatch_before_video(uuid,uuid,bigint) from public,anon,authenticated,service_role;
create function private.graph_media_dispatch_current(p_id uuid,p_worker uuid,p_fence bigint)
returns boolean language plpgsql security definer set search_path='' as $body$
declare job private.durable_jobs%rowtype; leg private.route_legs%rowtype; tree private.route_roots%rowtype;
  decision private.route_decisions%rowtype; media private.neural_media%rowtype; saved private.neural_media_longform%rowtype;
  grant_row jsonb; definition jsonb; selection jsonb; current_sources jsonb; execution jsonb; expected_review jsonb;
  membership text; rules jsonb;
begin
  select * into saved from private.neural_media_longform where id=p_id;
  if not found or saved.contract->>'schema' is distinct from 'thinkframe.neural-video-intervals.v1' then
    return private.graph_media_dispatch_before_video(p_id,p_worker,p_fence); end if;
  select * into job from private.durable_jobs where id=p_id and kind='neural_media' and state='running'
    and worker_id=p_worker and fence=p_fence and lease_until>clock_timestamp() and deadline>clock_timestamp()
    and cancel_requested_at is null and private.job_actor_allowed(workspace_id,actor_id);
  if not found or job.max_attempts<>2 or job.attempt not between 1 and 2 then return false; end if;
  select * into leg from private.route_legs where id=p_id and graph_node is not null;
  select * into tree from private.route_roots where root_id=leg.root_id;
  select * into decision from private.route_decisions where id=p_id;
  grant_row:=private.graph_media_grant(leg.root_id,leg.graph_node,p_id);
  if tree.root_id is null or tree.graph_media_history_uncertain or leg.root_id is distinct from saved.root_id
    or grant_row->>'schema' is distinct from 'thinkframe.graph-media-video-authorization.v1'
    or grant_row->>'grant_digest' is distinct from saved.grant_digest
    or decision.graph_authorization_digest is distinct from saved.grant_digest
    or decision.graph_review_digest is distinct from grant_row->>'review_digest'
    or not private.graph_authorization_current(leg.root_id,leg.graph_node,saved.grant_digest,
      grant_row->>'definition_digest',job.workspace_id,job.actor_id)
    or leg.media_reservation_state<>'reserved' or leg.media_storage_erased_at is not null
    or saved.storage_settled_bytes is not null then return false; end if;
  select value into definition from jsonb_array_elements(tree.graph_plan->'tasks') where value->>'id'=leg.graph_node;
  select * into media from private.neural_media where id=p_id and expires_at>clock_timestamp();
  selection:=grant_row->'selection';
  if not found or definition->>'action' is distinct from 'media' or definition->>'prompt' is distinct from 'video-intervals'
    or media.prompt is distinct from 'video-intervals' or media.seed<>0 or definition->'seed' is distinct from '0'::jsonb
    or media.route is distinct from selection->'route' or media.source is distinct from selection->'source'
    or media.caption_source is not null or selection->'caption' is distinct from 'null'::jsonb
    or selection->'execution_contract' is distinct from saved.contract
    or private.graph_media_payload_digest(saved.contract) is distinct from saved.contract_digest then return false; end if;
  expected_review:=jsonb_build_object('graph_digest',grant_row->>'graph_digest','node',leg.graph_node,
    'definition_digest',grant_row->>'definition_digest','sources',grant_row->'sources','status',grant_row->'status',
    'route',media.route,'source',grant_row->>'source_token','caption_source',null,
    'seconds',grant_row->'seconds','delay',grant_row->'delay');
  if decision.graph_operation_review is distinct from expected_review
    or leg.media_wall_seconds_reserved is distinct from (grant_row#>>'{resource_reservation,wall_seconds}')::integer
    or leg.media_cpu_seconds_reserved is distinct from (grant_row#>>'{resource_reservation,cpu_seconds}')::integer
    or leg.media_storage_bytes_reserved is distinct from (grant_row#>>'{resource_reservation,storage_bytes}')::integer
    or job.deadline>least(job.created_at+make_interval(secs=>(grant_row->>'seconds')::integer),
      (grant_row->>'expires_at')::timestamptz,tree.expires_at)
    or not exists(select 1 from private.compute_allocations a where a.job_id=p_id and a.fence=p_fence
      and a.device=media.route->>'device' and a.identity=encode(sha256(convert_to(media.route::text,'UTF8')),'hex')) then return false; end if;
  select m.role::text into membership from public.workspace_members m where m.workspace_id=job.workspace_id
    and m.user_id=job.actor_id and m.status='active';
  select restrictions into rules from private.job_denials where workspace_id=job.workspace_id order by revision desc limit 1;
  if membership is null or coalesce(rules,'[]'::jsonb) @>
    jsonb_build_array(jsonb_build_object('role',membership,'kind','neural_media')) then return false; end if;
  begin
    current_sources:=private.graph_media_sources(job.workspace_id,job.actor_id,definition,grant_row->>'source_token',null);
    execution:=private.video_execution_contract(media.route,current_sources->'source',selection->>'source_sha256',
      saved.contract->'manifest',(grant_row->>'seconds')::integer,(grant_row->>'delay')::integer);
  exception when sqlstate '42501' or sqlstate '22023' then return false;
  end;
  return private.video_operation_ready(job.workspace_id,media.route,p_worker,p_id,p_fence)
    and media.source is not distinct from current_sources->'source' and saved.contract is not distinct from execution
    and grant_row->'resource_reservation' is not distinct from private.longform_resource_reservation(execution);
end
$body$;
revoke all on function private.graph_media_dispatch_current(uuid,uuid,bigint) from public,anon,authenticated,service_role;

-- Distinct worker contracts prevent the older two-attempt PCM functions from
-- admitting a new video interval or interpreting its private artifact as captions.
alter function private.neural_longform_context(uuid,uuid,bigint,text) rename to neural_longform_context_before_video;
revoke all on function private.neural_longform_context_before_video(uuid,uuid,bigint,text) from public,anon,authenticated,service_role;
create function private.neural_longform_context(p_id uuid,p_worker uuid,p_fence bigint,p_grant_digest text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare context jsonb;
begin
  context:=private.neural_longform_context_before_video(p_id,p_worker,p_fence,p_grant_digest);
  if context#>>'{graph_media_authorization,execution_contract,schema}' is distinct from 'thinkframe.neural-longform-execution.v1' then
    raise exception 'PCM chunk authorization required' using errcode='42501'; end if;
  return context;
end $$;
revoke all on function private.neural_longform_context(uuid,uuid,bigint,text) from public,anon,authenticated,service_role;

create function private.neural_video_context(p_id uuid,p_worker uuid,p_fence bigint,p_grant_digest text)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare context jsonb; saved private.neural_media_longform%rowtype;
begin
  if auth.role() is distinct from 'service_role' then raise exception 'Service role required' using errcode='42501'; end if;
  context:=public.neural_context(p_id,p_worker,p_fence);
  select * into saved from private.neural_media_longform where id=p_id;
  if context is null or not found or saved.contract->>'schema' is distinct from 'thinkframe.neural-video-intervals.v1'
    or p_grant_digest is distinct from saved.grant_digest
    or context#>>'{graph_media_authorization,grant_digest}' is distinct from p_grant_digest
    or context#>'{graph_media_authorization,execution_contract}' is distinct from saved.contract then
    raise exception 'Video interval worker authorization or fence changed' using errcode='42501'; end if;
  return context||jsonb_build_object('contract_digest',saved.contract_digest);
end
$body$;
revoke all on function private.neural_video_context(uuid,uuid,bigint,text) from public,anon,authenticated,service_role;

create function public.read_neural_video_checkpoint(p_id uuid,p_worker uuid,p_fence bigint,
  p_grant_digest text,p_ordinal integer default null)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare context jsonb; manifest jsonb; chunk jsonb; parts jsonb:='[]'::jsonb; attempts jsonb;
  completed private.neural_media_chunk_attempts%rowtype; selected jsonb;
begin
  context:=private.neural_video_context(p_id,p_worker,p_fence,p_grant_digest);
  manifest:=context#>'{graph_media_authorization,execution_contract,manifest}';
  if p_ordinal is not null and p_ordinal not between 1 and (manifest->>'interval_count')::integer then
    raise exception 'Invalid chunk selection' using errcode='22023'; end if;
  for chunk in select value from jsonb_array_elements(manifest->'chunks') loop
    select coalesce(jsonb_agg(private.longform_attempt_view(a) order by a.attempt),'[]'::jsonb)
      into attempts from private.neural_media_chunk_attempts a where a.job_id=p_id and a.ordinal=(chunk->>'ordinal')::integer;
    select * into completed from private.neural_media_chunk_attempts where job_id=p_id
      and ordinal=(chunk->>'ordinal')::integer and state='published';
    parts:=parts||jsonb_build_array(chunk||jsonb_build_object('attempts',attempts,'complete',completed.id is not null));
    if completed.id is not null and p_ordinal=completed.ordinal then
      selected:=jsonb_build_object('ordinal',completed.ordinal,'id',completed.id,'fence',completed.fence,
        'sha256',completed.sha256,'bytes',octet_length(completed.artifact),
        'data',replace(encode(completed.artifact,'base64'),E'\n',''));
    end if;
  end loop;
  return jsonb_build_object('schema','thinkframe.neural-video-checkpoint.v1','workspace_id',context->'workspace_id',
    'actor_id',context->'actor_id','id',p_id,'grant_digest',p_grant_digest,'contract_digest',context->>'contract_digest',
    'parts',parts,'selected',selected);
end
$body$;
revoke all on function public.read_neural_video_checkpoint(uuid,uuid,bigint,text,integer) from public,anon,authenticated,service_role;
grant execute on function public.read_neural_video_checkpoint(uuid,uuid,bigint,text,integer) to service_role;

create function public.begin_neural_video_interval(p_id uuid,p_worker uuid,p_fence bigint,
  p_grant_digest text,p_ordinal integer,p_input_sha256 text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare context jsonb; part jsonb; contract jsonb; prior private.neural_media_chunk_attempts%rowtype;
begin
  context:=private.neural_video_context(p_id,p_worker,p_fence,p_grant_digest);
  contract:=context#>'{graph_media_authorization,execution_contract}';
  part:=contract#>'{manifest,chunks}'->(p_ordinal-1);
  if p_ordinal is null or part is null or part->'ordinal' is distinct from to_jsonb(p_ordinal)
    or part->>'input_sha256' is distinct from p_input_sha256 then
    raise exception 'Exact video source range required' using errcode='42501'; end if;
  select * into prior from private.neural_media_chunk_attempts where job_id=p_id and ordinal=p_ordinal
    order by attempt desc limit 1 for update;
  if found then
    -- No repeat dispatch, including an interrupted or unacknowledged attempt.
    return jsonb_build_object('ordinal',p_ordinal,'state',case when prior.state='published' then 'published' else 'exhausted' end);
  end if;
  if not private.entitlement_dispatch_allowed(p_id,p_worker,p_fence) then
    raise exception 'Workspace video interval entitlement unavailable' using errcode='42501'; end if;
  update private.neural_media_longform set wall_seconds_admitted=wall_seconds_admitted+330,
    cpu_seconds_admitted=cpu_seconds_admitted+660 where id=p_id
    and wall_seconds_admitted+330<=(contract->>'wall_seconds')::integer
    and cpu_seconds_admitted+660<=(contract->>'cpu_seconds')::integer;
  if not found then raise exception 'Video aggregate processing ceiling exhausted' using errcode='42501'; end if;
  insert into private.neural_media_chunk_attempts(job_id,ordinal,attempt,fence,worker_id,input_sha256,
      wall_seconds_reserved,cpu_seconds_reserved)
    values(p_id,p_ordinal,1,p_fence,p_worker,p_input_sha256,330,660) returning * into prior;
  return private.longform_attempt_view(prior)||jsonb_build_object('ordinal',p_ordinal);
end $$;
revoke all on function public.begin_neural_video_interval(uuid,uuid,bigint,text,integer,text) from public,anon,authenticated,service_role;
grant execute on function public.begin_neural_video_interval(uuid,uuid,bigint,text,integer,text) to service_role;

create function private.video_interval_document(p_artifact bytea,p_route jsonb,p_source jsonb,p_range jsonb)
returns jsonb language plpgsql immutable set search_path='' as $$
declare document jsonb; audio jsonb; frame jsonb; key text; ordinal integer:=0;
  numerator numeric; denominator numeric; previous_n numeric; previous_d numeric;
  first_ms integer:=(p_range->>'start_ms')::integer; last_ms integer:=(p_range->>'end_ms')::integer;
  sample_count integer; start_sample integer; end_sample integer; text_value text; content text;
begin
  if p_artifact is null or octet_length(p_artifact) not between 44 and 8192 then
    raise exception 'Bounded private interval artifact required' using errcode='22023'; end if;
  content:=convert_from(p_artifact,'UTF8');
  text_value:='Source '||(p_source->>'token')||E'\nSHA-256 '||(p_range->>'input_sha256')||E'\n';
  if left(content,length(text_value)) is distinct from text_value then
    raise exception 'Source-linked interval receipt required' using errcode='22023'; end if;
  document:=substring(content from length(text_value)+1)::jsonb;
  if jsonb_typeof(document) is distinct from 'object'
    or not(document ?& array['schema','source_token','source_sha256','interval','model_digest','speech_digest','device',
      'coverage','continuous_comprehension','full_source_duration_known','complete','frames','audio'])
    or document-array['schema','source_token','source_sha256','interval','model_digest','speech_digest','device',
      'coverage','continuous_comprehension','full_source_duration_known','complete','frames','audio']<>'{}'::jsonb
    or document->>'schema' is distinct from 'thinkframe.video-interval-evidence.v1'
    or document->'source_token' is distinct from p_source->'token'
    or document->'source_sha256' is distinct from p_range->'input_sha256'
    or document->'interval' is distinct from p_range or p_range->'input_bytes' is distinct from p_source->'size'
    or document->'model_digest' is distinct from p_route->'digest' or document->'speech_digest' is distinct from p_route->'speech_digest'
    or document->'device' is distinct from p_route->'device'
    or document->>'coverage' is distinct from 'bounded_source_pts_window'
    or document->'continuous_comprehension' is distinct from 'false'::jsonb
    or document->'full_source_duration_known' is distinct from 'false'::jsonb
    or jsonb_typeof(document->'complete') is distinct from 'boolean'
    or jsonb_typeof(document->'frames') is distinct from 'array' or jsonb_array_length(document->'frames')>6 then
    raise exception 'Exact interval evidence contract changed' using errcode='22023'; end if;
  for frame in select value from jsonb_array_elements(document->'frames') loop
    ordinal:=ordinal+1;
    if jsonb_typeof(frame) is distinct from 'object'
      or not(frame ?& array['ordinal','pts','time_base_num','time_base_den','pts_ms','answer'])
      or frame-array['ordinal','pts','time_base_num','time_base_den','pts_ms','answer']<>'{}'::jsonb
      or frame->'ordinal' is distinct from to_jsonb(ordinal)
      or jsonb_typeof(frame->'answer') is distinct from 'string' or length(btrim(frame->>'answer'))<1
      or octet_length(frame->>'answer')>384 or frame->>'answer' ~ '[[:cntrl:]]'
      or frame->>'answer' ~ '[^[:print:]]'
      or frame->>'answer' ~ U&'[\0080-\009f\00a0\00ad\061c\1680\2000-\200f\2028-\202f\205f\2060-\206f\3000\feff\fff9-\fffb]' then
      raise exception 'Invalid sampled-frame observation' using errcode='22023'; end if;
    foreach key in array array['pts','time_base_num','time_base_den','pts_ms'] loop
      if jsonb_typeof(frame->key) is distinct from 'number' or frame->>key !~ '^(0|[1-9][0-9]{0,15})$' then
        raise exception 'Measured rational presentation time required' using errcode='22023'; end if;
    end loop;
    if (frame->>'pts')::numeric>9007199254740991
      or (frame->>'time_base_num')::numeric not between 1 and 1000000000
      or (frame->>'time_base_den')::numeric not between 1 and 1000000000 then
      raise exception 'Presentation clock bound exceeded' using errcode='22023'; end if;
    numerator:=(frame->>'pts')::numeric*(frame->>'time_base_num')::numeric*1000;
    denominator:=(frame->>'time_base_den')::numeric;
    if numerator<first_ms*denominator or numerator>=last_ms*denominator
      or (frame->>'pts_ms')::numeric is distinct from floor(numerator/denominator)
      or previous_n is not null and numerator*previous_d-previous_n*denominator<4000*denominator*previous_d then
      raise exception 'Sampled PTS exceeds the reviewed source range' using errcode='22023'; end if;
    previous_n:=numerator; previous_d:=denominator;
  end loop;
  audio:=document->'audio';
  if jsonb_typeof(audio) is distinct from 'object'
    or not(audio ?& array['state','sample_rate','sample_count','start_sample','end_sample','pcm_sha256','timing','language','cues'])
    or audio-array['state','sample_rate','sample_count','start_sample','end_sample','pcm_sha256','timing','language','cues']<>'{}'::jsonb
    or coalesce(audio->>'state','') not in ('empty','timed','short','untranscribed')
    or audio->'sample_rate' is distinct from '16000'::jsonb
    or jsonb_typeof(audio->'sample_count') is distinct from 'number'
    or coalesce(audio->>'sample_count','') !~ '^(0|[1-9][0-9]{0,5})$'
    or audio->>'timing' is distinct from 'ctc_relative_to_extracted_pcm'
    or jsonb_typeof(audio->'cues') is distinct from 'array' or jsonb_array_length(audio->'cues')>128
    or document->'complete' is distinct from to_jsonb(audio->>'state' in ('empty','timed')) then
    raise exception 'Measured audio evidence required' using errcode='22023'; end if;
  sample_count:=(audio->>'sample_count')::integer;
  if sample_count not between 0 and 320000 then raise exception 'PCM sample bound exceeded' using errcode='22023'; end if;
  if audio->>'state'='empty' then
    if sample_count<>0 or audio->'start_sample' is distinct from 'null'::jsonb
      or audio->'end_sample' is distinct from 'null'::jsonb or audio->'pcm_sha256' is distinct from 'null'::jsonb
      or audio->'language' is distinct from 'null'::jsonb or audio->'cues'<>'[]'::jsonb then
      raise exception 'Empty source interval has no invented audio clock' using errcode='22023'; end if;
  else
    foreach key in array array['start_sample','end_sample'] loop
      if jsonb_typeof(audio->key) is distinct from 'number' or audio->>key !~ '^(0|[1-9][0-9]{0,6})$' then
        raise exception 'Contiguous measured PCM clock required' using errcode='22023'; end if;
    end loop;
    start_sample:=(audio->>'start_sample')::integer; end_sample:=(audio->>'end_sample')::integer;
    if sample_count=0 or end_sample-start_sample<>sample_count or start_sample<first_ms*16 or end_sample>last_ms*16
      or jsonb_typeof(audio->'pcm_sha256') is distinct from 'string' or coalesce(audio->>'pcm_sha256','') !~ '^[a-f0-9]{64}$' then
      raise exception 'PCM digest or sample continuity changed' using errcode='22023'; end if;
    if audio->>'state'='timed' then
      if sample_count<4000 or jsonb_array_length(audio->'cues')=0
        or (audio->'language'<>'null'::jsonb and jsonb_typeof(audio->'language') is distinct from 'string') then
        raise exception 'Timed audio requires actual CTC cues' using errcode='22023'; end if;
      perform private.caption_bytes(audio->'cues','vtt',audio->>'language','generated');
      if exists(select 1 from jsonb_array_elements(audio->'cues') cue where
          (cue->>'end_ms')::integer>sample_count*1000/16000) then
        raise exception 'CTC offsets exceed the measured audio span' using errcode='22023'; end if;
    elsif audio->'language' is distinct from 'null'::jsonb or audio->'cues'<>'[]'::jsonb
      or (audio->>'state'='short') is distinct from (sample_count<4000) then
      raise exception 'Incomplete audio cannot fabricate timed transcription' using errcode='22023';
    end if;
  end if;
  if p_artifact is distinct from convert_to(text_value||private.graph_media_canonical_json(document),'UTF8') then
    raise exception 'Canonical immutable interval artifact required' using errcode='22023'; end if;
  return document;
end $$;
revoke all on function private.video_interval_document(bytea,jsonb,jsonb,jsonb) from public,anon,authenticated,service_role;

create function private.video_interval_summary(p_document jsonb) returns jsonb
language sql immutable set search_path='' as $$
  select jsonb_build_object('frame_count',jsonb_array_length(p_document->'frames'),
    'first_pts_ms',p_document#>'{frames,0,pts_ms}',
    'last_pts_ms',p_document->'frames'->(jsonb_array_length(p_document->'frames')-1)->'pts_ms',
    'audio_state',p_document#>'{audio,state}','audio_sample_count',p_document#>'{audio,sample_count}',
    'audio_start_sample',p_document#>'{audio,start_sample}','audio_end_sample',p_document#>'{audio,end_sample}',
    'cue_count',jsonb_array_length(p_document#>'{audio,cues}'),'complete',p_document->'complete')
$$;
revoke all on function private.video_interval_summary(jsonb) from public,anon,authenticated,service_role;

create function public.publish_neural_video_interval(p_id uuid,p_worker uuid,p_fence bigint,p_grant_digest text,
  p_attempt uuid,p_ordinal integer,p_input_sha256 text,p_bytes text,p_sha256 text,p_elapsed_ms integer)
returns jsonb language plpgsql security definer set search_path='' as $$
declare context jsonb; part jsonb; content bytea; document jsonb; saved private.neural_media_chunk_attempts%rowtype; root uuid;
begin
  context:=private.neural_video_context(p_id,p_worker,p_fence,p_grant_digest);
  part:=context#>'{graph_media_authorization,execution_contract,manifest,chunks}'->(p_ordinal-1);
  if p_ordinal is null or part is null or part->'ordinal' is distinct from to_jsonb(p_ordinal)
    or part->>'input_sha256' is distinct from p_input_sha256 or p_bytes is null or length(p_bytes)>10924
    or coalesce(p_sha256,'') !~ '^[a-f0-9]{64}$' or p_elapsed_ms is null or p_elapsed_ms not between 0 and 300000 then
    raise exception 'Invalid source interval publication' using errcode='22023'; end if;
  content:=decode(p_bytes,'base64');
  if encode(sha256(content),'hex') is distinct from p_sha256 then
    raise exception 'Interval artifact integrity failed' using errcode='22023'; end if;
  document:=private.video_interval_document(content,context->'route',context->'source',part);
  select * into saved from private.neural_media_chunk_attempts where id=p_attempt and job_id=p_id
    and ordinal=p_ordinal and attempt=1 and worker_id=p_worker and fence=p_fence and input_sha256=p_input_sha256
    and wall_seconds_reserved=330 and cpu_seconds_reserved=660 for update;
  if not found then raise exception 'Interval execution fence changed' using errcode='42501'; end if;
  if saved.state='published' then
    if saved.sha256 is distinct from p_sha256 or saved.artifact is distinct from content or saved.elapsed_ms is distinct from p_elapsed_ms then
      raise exception 'Immutable interval publication conflict' using errcode='23505'; end if;
    return private.longform_attempt_view(saved)||jsonb_build_object('ordinal',p_ordinal);
  end if;
  if saved.state<>'started' then raise exception 'Interval attempt already settled' using errcode='42501'; end if;
  update private.neural_media_chunk_attempts set state='published',artifact=content,sha256=p_sha256,
    elapsed_ms=p_elapsed_ms,finished_at=clock_timestamp(),process_released_at=clock_timestamp()
    where id=p_attempt returning * into saved;
  root:=(context#>>'{graph_media_authorization,root_id}')::uuid;
  update private.route_roots set graph_media_output_bytes=graph_media_output_bytes+octet_length(content) where root_id=root;
  return private.longform_attempt_view(saved)||jsonb_build_object('ordinal',p_ordinal);
end $$;
revoke all on function public.publish_neural_video_interval(uuid,uuid,bigint,text,uuid,integer,text,text,text,integer)
  from public,anon,authenticated,service_role;
grant execute on function public.publish_neural_video_interval(uuid,uuid,bigint,text,uuid,integer,text,text,text,integer) to service_role;

create function public.interrupt_neural_video_interval(p_id uuid,p_worker uuid,p_fence bigint,p_grant_digest text,
  p_attempt uuid,p_elapsed_ms integer)
returns jsonb language plpgsql security definer set search_path='' as $$
declare context jsonb; saved private.neural_media_chunk_attempts%rowtype;
begin
  context:=private.neural_video_context(p_id,p_worker,p_fence,p_grant_digest);
  if p_elapsed_ms is not null and p_elapsed_ms not between 0 and 300000 then
    raise exception 'Invalid observed worker duration' using errcode='22023'; end if;
  select * into saved from private.neural_media_chunk_attempts where id=p_attempt and job_id=p_id
    and worker_id=p_worker and fence=p_fence and attempt=1 and cpu_seconds_reserved=660 for update;
  if not found then raise exception 'Interval execution fence changed' using errcode='42501'; end if;
  if saved.state='started' then
    update private.neural_media_chunk_attempts set state='interrupted',elapsed_ms=p_elapsed_ms,
      finished_at=clock_timestamp() where id=p_attempt returning * into saved;
  end if;
  return private.longform_attempt_view(saved)||jsonb_build_object('ordinal',saved.ordinal);
end $$;
revoke all on function public.interrupt_neural_video_interval(uuid,uuid,bigint,text,uuid,integer) from public,anon,authenticated,service_role;
grant execute on function public.interrupt_neural_video_interval(uuid,uuid,bigint,text,uuid,integer) to service_role;

create function public.read_neural_video_progress(p_workspace uuid,p_id uuid,p_interval integer default null)
returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); job private.durable_jobs%rowtype; media private.neural_media%rowtype;
  saved private.neural_media_longform%rowtype; leg private.route_legs%rowtype; decision private.route_decisions%rowtype;
  manifest jsonb; part jsonb; attempts jsonb; intervals jsonb:='[]'::jsonb; selected jsonb; document jsonb; summary jsonb;
  completed integer:=0; visual_frames integer:=0; all_complete boolean:=true; current_source boolean; state text; part_index integer;
  latest private.neural_media_chunk_attempts%rowtype; receipt private.neural_media_chunk_attempts%rowtype;
begin
  if actor is null or p_workspace is null or p_id is null or not private.job_actor_allowed(p_workspace,actor)
    or p_interval is not null and p_interval not between 1 and 6 then
    raise exception 'Forbidden private interval request' using errcode='42501'; end if;
  select * into job from private.durable_jobs where id=p_id and workspace_id=p_workspace
    and actor_id=actor and kind='neural_media' for share;
  if not found then raise exception 'Private video job unavailable' using errcode='42501'; end if;
  select * into media from private.neural_media where id=p_id and expires_at>clock_timestamp() for share;
  if not found or media.prompt<>'video-intervals' or media.source is null or media.route->>'family'<>'video-understanding' then
    raise exception 'Private video source unavailable' using errcode='42501'; end if;
  select * into saved from private.neural_media_longform where id=p_id;
  select * into leg from private.route_legs where id=p_id and root_id=saved.root_id;
  select * into decision from private.route_decisions where id=p_id;
  if saved.id is null or saved.contract->>'schema' is distinct from 'thinkframe.neural-video-intervals.v1'
    or leg.id is null or leg.graph_node is null or decision.id is null
    or decision.graph_authorization_digest is distinct from saved.grant_digest
    or decision.graph_operation_review->>'graph_digest' is null then
    raise exception 'Private video graph receipt unavailable' using errcode='42501'; end if;
  manifest:=saved.contract->'manifest';
  current_source:=exists(select 1 from private.vision_sources(p_workspace,actor) source where source=media.source);
  if current_source then
    perform 1 from storage.objects o where o.bucket_id='thinkframe-media'
      and o.id=(media.source->>'object')::uuid and o.version=media.source->>'version'
      and o.name=media.source->>'path' and o.owner_id=actor::text for share;
    current_source:=found;
  end if;
  if p_interval is not null and not current_source then
    raise exception 'Private interval export source unavailable' using errcode='42501'; end if;
  for part in select value from jsonb_array_elements(manifest->'chunks') loop
    part_index:=(part->>'ordinal')::integer; summary:=null;
    select coalesce(jsonb_agg(private.longform_attempt_view(a) order by a.attempt),'[]'::jsonb)
      into attempts from private.neural_media_chunk_attempts a where a.job_id=p_id and a.ordinal=part_index;
    select * into latest from private.neural_media_chunk_attempts a where a.job_id=p_id and a.ordinal=part_index
      order by a.attempt desc limit 1;
    select * into receipt from private.neural_media_chunk_attempts a where a.job_id=p_id
      and a.ordinal=part_index and a.state='published';
    if receipt.id is not null then
      if receipt.attempt<>1 or receipt.process_released_at is null or receipt.sha256 is distinct from encode(sha256(receipt.artifact),'hex') then
        raise exception 'Immutable interval receipt unavailable' using errcode='23505'; end if;
      document:=private.video_interval_document(receipt.artifact,media.route,media.source,part);
      summary:=private.video_interval_summary(document);
      visual_frames:=visual_frames+(summary->>'frame_count')::integer;
      all_complete:=all_complete and (document->>'complete')::boolean;
      state:='completed'; completed:=completed+1;
    elsif latest.state='started' and job.state='running' and latest.fence=job.fence
      and latest.worker_id=job.worker_id and job.lease_until>clock_timestamp() then state:='running';
    elsif latest.id is not null then state:='exhausted';
    else state:='pending'; end if;
    intervals:=intervals||jsonb_build_array(jsonb_build_object('ordinal',part_index,
      'start_ms',part->'start_ms','end_ms',part->'end_ms','state',state,'attempts',attempts,'evidence',summary));
    if p_interval=part_index then
      if receipt.id is null then raise exception 'Private interval checkpoint unavailable' using errcode='42501'; end if;
      selected:=jsonb_build_object('ordinal',part_index,'sha256',receipt.sha256,'bytes',octet_length(receipt.artifact),
        'data',replace(encode(receipt.artifact,'base64'),E'\n',''));
    end if;
  end loop;
  if job.state='succeeded' and (completed<>6 or not all_complete or visual_frames=0) then
    raise exception 'Partial source evidence cannot establish complete parent publication' using errcode='23505'; end if;
  return jsonb_build_object('workspace_id',p_workspace,'actor_id',actor,'job_id',p_id,
    'root_id',saved.root_id,'graph_node',leg.graph_node,'graph_digest',decision.graph_operation_review->>'graph_digest',
    'source_token',media.source->>'token','source_sha256',manifest->>'source_sha256','source_current',current_source,
    'state',job.state,'coverage','bounded_source_pts_window','understanding','sampled_frames_with_ctc_audio',
    'full_source_duration_known',false,'continuous_comprehension',false,
    'window_start_ms',0,'window_end_ms',120000,'interval_ms',20000,'interval_count',6,
    'completed_count',completed,'expires_at',media.expires_at,'intervals',intervals,'selected',selected,'export',null);
end $$;
revoke all on function public.read_neural_video_progress(uuid,uuid,integer) from public,anon,authenticated,service_role;
grant execute on function public.read_neural_video_progress(uuid,uuid,integer) to authenticated;

-- Both metadata gates are supplied before a result exists. Direct short-job
-- submission cannot acquire the expanded processing contract by naming it.
alter function private.neural_jobs_impl(uuid,text,uuid,jsonb,text,integer,boolean,text,text)
  rename to neural_jobs_before_video_projection;
revoke all on function private.neural_jobs_before_video_projection(uuid,text,uuid,jsonb,text,integer,boolean,text,text)
  from public,anon,authenticated,service_role;
create function private.neural_jobs_impl(p_workspace uuid,p_action text,p_id uuid,p_route jsonb,
  p_prompt text,p_seed integer,p_consent boolean,p_source text,p_caption_source text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare result jsonb;
begin
  if p_action='submit' and p_route->>'family'='video-understanding' and p_prompt='video-intervals' then
    raise exception 'Independent exact aggregate graph authorization required' using errcode='42501'; end if;
  result:=private.neural_jobs_before_video_projection(p_workspace,p_action,p_id,p_route,p_prompt,p_seed,p_consent,p_source,p_caption_source);
  return (select coalesce(jsonb_agg(item||jsonb_build_object(
    'longform',exists(select 1 from private.neural_media_longform f where f.id=(item->>'id')::uuid
      and f.contract->>'schema'='thinkframe.neural-longform-execution.v1'),
    'video_intervals',exists(select 1 from private.neural_media_longform f where f.id=(item->>'id')::uuid
      and f.contract->>'schema'='thinkframe.neural-video-intervals.v1')) order by ordinal),'[]'::jsonb)
    from jsonb_array_elements(result) with ordinality ordered(item,ordinal));
end $$;
revoke all on function private.neural_jobs_impl(uuid,text,uuid,jsonb,text,integer,boolean,text,text)
  from public,anon,authenticated,service_role;

alter function public.publish_neural(uuid,uuid,bigint,jsonb,text,text,text,text,jsonb) rename to publish_neural_before_video;
alter function public.publish_neural_before_video(uuid,uuid,bigint,jsonb,text,text,text,text,jsonb) set schema private;
revoke all on function private.publish_neural_before_video(uuid,uuid,bigint,jsonb,text,text,text,text,jsonb)
  from public,anon,authenticated,service_role;
create function public.publish_neural(p_id uuid,p_worker uuid,p_fence bigint,p_route jsonb,
  p_bytes text,p_sha text,p_input text,p_caption_input text,p_execution_contract jsonb)
returns text language plpgsql security definer set search_path='' as $$
declare root uuid; context jsonb; authorization jsonb; part jsonb; intervals jsonb:='[]'::jsonb;
  receipt private.neural_media_chunk_attempts%rowtype; document jsonb; aggregate jsonb; visual_frames integer:=0;
  frame_excerpt text; audio_excerpt text; content bytea; result text;
begin
  if not exists(select 1 from private.neural_media_longform where id=p_id
      and contract->>'schema'='thinkframe.neural-video-intervals.v1') then
    return private.publish_neural_before_video(p_id,p_worker,p_fence,p_route,p_bytes,p_sha,p_input,p_caption_input,p_execution_contract);
  end if;
  if auth.role() is distinct from 'service_role' then raise exception 'Service role required' using errcode='42501'; end if;
  select root_id into root from private.neural_media_longform where id=p_id;
  perform 1 from private.route_roots where root_id=root for update;
  context:=public.neural_context(p_id,p_worker,p_fence);
  if context is null then return 'LOST'; end if;
  authorization:=context->'graph_media_authorization';
  if context->'route' is distinct from p_route or p_caption_input is not null
    or authorization->>'request_id' is distinct from p_id::text
    or authorization->>'source_sha256' is distinct from p_input
    or authorization->'execution_contract' is distinct from p_execution_contract
    or p_execution_contract->>'schema' is distinct from 'thinkframe.neural-video-intervals.v1'
    or p_bytes is null or length(p_bytes)>10924 or coalesce(p_sha,'') !~ '^[a-f0-9]{64}$' then
    raise exception 'Exact aggregate interval publication contract required' using errcode='42501'; end if;
  for part in select value from jsonb_array_elements(p_execution_contract#>'{manifest,chunks}') loop
    select * into receipt from private.neural_media_chunk_attempts where job_id=p_id
      and ordinal=(part->>'ordinal')::integer and attempt=1 and state='published';
    if not found or receipt.input_sha256 is distinct from part->>'input_sha256'
      or receipt.process_released_at is null or receipt.sha256 is distinct from encode(sha256(receipt.artifact),'hex') then
      raise exception 'Every reviewed interval needs an authenticated checkpoint' using errcode='42501'; end if;
    document:=private.video_interval_document(receipt.artifact,p_route,context->'source',part);
    if document->'complete' is distinct from 'true'::jsonb then
      raise exception 'Incomplete interval evidence cannot produce parent success' using errcode='42501'; end if;
    visual_frames:=visual_frames+jsonb_array_length(document->'frames');
    frame_excerpt:=document#>>'{frames,0,answer}'; audio_excerpt:=document#>>'{audio,cues,0,text}';
    intervals:=intervals||jsonb_build_array(jsonb_build_object('ordinal',part->'ordinal',
      'checkpoint_sha256',receipt.sha256,'evidence',private.video_interval_summary(document),
      'frame_excerpt',left(frame_excerpt,80),'frame_excerpt_limited',coalesce(length(frame_excerpt)>80,false),
      'audio_excerpt',left(audio_excerpt,80),'audio_excerpt_limited',coalesce(length(audio_excerpt)>80,false)));
  end loop;
  if jsonb_array_length(intervals)<>6 or visual_frames=0 then
    raise exception 'Bounded aggregate requires actual released visual evidence' using errcode='42501'; end if;
  aggregate:=jsonb_build_object('schema','thinkframe.video-window-evidence.v1',
    'source_token',context#>>'{source,token}','source_sha256',p_input,
    'model_digest',p_route->'digest','speech_digest',p_route->'speech_digest','device',p_route->'device',
    'coverage','bounded_source_pts_window','continuous_comprehension',false,'full_source_duration_known',false,
    'window_start_ms',0,'window_end_ms',120000,'interval_count',6,'intervals',intervals);
  content:=convert_to('Source '||(context#>>'{source,token}')||E'\nSHA-256 '||p_input||E'\n'||
    private.graph_media_canonical_json(aggregate),'UTF8');
  if octet_length(content)>8192 or content is distinct from decode(p_bytes,'base64')
    or encode(sha256(content),'hex') is distinct from p_sha then
    raise exception 'Final evidence differs from its immutable interval checkpoints' using errcode='23505'; end if;
  result:=private.publish_neural_before_exact_media(p_id,p_worker,p_fence,p_route,p_bytes,p_sha,p_input,null);
  if result='SUCCEEDED' then
    perform private.reconcile_longform_media_hold(p_id);
    if not exists(select 1 from private.route_legs where id=p_id and root_id=root
      and media_reservation_state='published' and media_receipt_sha256=p_sha
      and media_output_bytes=octet_length(content) and media_settlement_fence=p_fence
      and media_storage_erased_at is null) then
      raise exception 'Video aggregate settlement conflict' using errcode='23505'; end if;
  end if;
  return result;
end $$;
revoke all on function public.publish_neural(uuid,uuid,bigint,jsonb,text,text,text,text,jsonb) from public,anon,authenticated,service_role;
grant execute on function public.publish_neural(uuid,uuid,bigint,jsonb,text,text,text,text,jsonb) to service_role;

-- The existing long-form settlement and erasure hooks cover both typed
-- contracts. They refund only unadmitted processing, retain uncertain holds,
-- count receipt-verified private checkpoint bytes, and cascade their deletion.
commit;

