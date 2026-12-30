-- Bounded PCM long-form captions on the existing neural-media job and graph
-- ledgers. A short caption grant cannot authorize these additional chunks.
-- Requires 006, 009, 010, 011, 012 and 013; no hosted migration is applied here.
begin;

alter table private.route_legs drop constraint route_legs_media_wall_seconds_reserved_check;
alter table private.route_legs add constraint route_legs_media_wall_seconds_reserved_check
  check(media_wall_seconds_reserved between 0 and 2760);
alter table private.route_legs drop constraint route_legs_media_cpu_seconds_reserved_check;
alter table private.route_legs add constraint route_legs_media_cpu_seconds_reserved_check
  check(media_cpu_seconds_reserved between 0 and 5280);

create table private.neural_media_longform (
  id uuid primary key references private.neural_media(id) on delete cascade,
  root_id uuid not null references private.route_roots(root_id) on delete cascade,
  grant_digest text not null check(grant_digest ~ '^[a-f0-9]{64}$'),
  contract jsonb not null check(jsonb_typeof(contract)='object' and octet_length(contract::text)<=32768),
  contract_digest text not null check(contract_digest=private.graph_media_payload_digest(contract)),
  wall_seconds_admitted integer not null default 0 check(wall_seconds_admitted between 0 and 2760),
  cpu_seconds_admitted integer not null default 0 check(cpu_seconds_admitted between 0 and 5280),
  storage_settled_bytes integer check(storage_settled_bytes between 0 and 114688),
  storage_settled_at timestamptz,
  created_at timestamptz not null default clock_timestamp(),
  check((storage_settled_bytes is null)=(storage_settled_at is null))
);
create table private.neural_media_chunk_attempts (
  id uuid primary key default gen_random_uuid(),
  job_id uuid not null references private.neural_media_longform(id) on delete cascade,
  ordinal integer not null check(ordinal between 1 and 6),
  attempt integer not null check(attempt between 1 and 2),
  fence bigint not null check(fence between 1 and 9007199254740991),
  worker_id uuid not null,
  input_sha256 text not null check(input_sha256 ~ '^[a-f0-9]{64}$'),
  wall_seconds_reserved integer not null default 230 check(wall_seconds_reserved=230),
  cpu_seconds_reserved integer not null default 440 check(cpu_seconds_reserved=440),
  process_released_at timestamptz,
  state text not null default 'started' check(state in ('started','published','interrupted')),
  started_at timestamptz not null default clock_timestamp(),
  finished_at timestamptz,
  elapsed_ms integer check(elapsed_ms between 0 and 300000),
  artifact bytea check(octet_length(artifact) between 44 and 16384),
  sha256 text check(sha256=encode(sha256(artifact),'hex')),
  unique(job_id,ordinal,attempt),
  check((state='published')=(artifact is not null and sha256 is not null)),
  check((artifact is null)=(sha256 is null)),
  check(state<>'published' or (finished_at is not null and elapsed_ms is not null)),
  check((state='published')=(process_released_at is not null)),
  check(state<>'started' or finished_at is null)
);
create unique index neural_media_chunk_published on private.neural_media_chunk_attempts(job_id,ordinal)
  where state='published';
alter table private.neural_media_longform enable row level security;
alter table private.neural_media_longform force row level security;
alter table private.neural_media_chunk_attempts enable row level security;
alter table private.neural_media_chunk_attempts force row level security;
revoke all on private.neural_media_longform,private.neural_media_chunk_attempts from public,anon,authenticated,service_role;

create function private.longform_history_immutable() returns trigger
language plpgsql set search_path='' as $body$
begin
  if tg_table_name='neural_media_longform' then
    if (old.id,old.root_id,old.grant_digest,old.contract,old.contract_digest,old.created_at)
      is distinct from (new.id,new.root_id,new.grant_digest,new.contract,new.contract_digest,new.created_at)
      or new.wall_seconds_admitted<old.wall_seconds_admitted or new.cpu_seconds_admitted<old.cpu_seconds_admitted
      or new.wall_seconds_admitted>(new.contract->>'wall_seconds')::integer
      or new.cpu_seconds_admitted>(new.contract->>'cpu_seconds')::integer
      or old.storage_settled_bytes is not null and (old.storage_settled_bytes,old.storage_settled_at)
        is distinct from (new.storage_settled_bytes,new.storage_settled_at) then
      raise exception 'Long-form execution contract is immutable' using errcode='23505'; end if;
  else
    if (old.id,old.job_id,old.ordinal,old.attempt,old.fence,old.worker_id,old.input_sha256,old.started_at,
        old.wall_seconds_reserved,old.cpu_seconds_reserved)
      is distinct from (new.id,new.job_id,new.ordinal,new.attempt,new.fence,new.worker_id,new.input_sha256,new.started_at,
        new.wall_seconds_reserved,new.cpu_seconds_reserved)
      or old.state<>'started' and to_jsonb(old) is distinct from to_jsonb(new)
      or old.state='started' and new.state='started' and to_jsonb(old) is distinct from to_jsonb(new) then
      raise exception 'Chunk attempt identity and settled receipts are immutable' using errcode='23505'; end if;
  end if;
  return new;
end
$body$;
revoke all on function private.longform_history_immutable() from public,anon,authenticated,service_role;
create trigger longform_contract_immutable before update on private.neural_media_longform
  for each row execute function private.longform_history_immutable();
create trigger longform_attempt_immutable before update on private.neural_media_chunk_attempts
  for each row execute function private.longform_history_immutable();

create function private.longform_execution_contract(p_route jsonb,p_source jsonb,p_sha text,p_manifest jsonb,
  p_seconds integer,p_delay integer)
returns jsonb language plpgsql immutable set search_path='' as $body$
declare short_contract jsonb; field text; chunk jsonb; ordinal integer:=0; count integer;
  frames integer; rate integer; stride integer; first_sample integer; last_sample integer; input_bytes integer;
begin
  short_contract:=private.graph_media_execution_contract(p_route,'captions');
  if p_route->>'family' not in ('speech-caption-srt','speech-caption-vtt') or p_route->>'device'<>'cpu'
    or p_source->>'mime' not in ('audio/wav','audio/aiff') or coalesce(p_sha,'') !~ '^[a-f0-9]{64}$'
    or p_seconds is null or p_seconds not between 30 and 300 or p_delay is null or p_delay not between 0 and 180
    or p_seconds-p_delay<30 or jsonb_typeof(p_manifest) is distinct from 'object'
    or octet_length(p_manifest::text)>8192
    or not(p_manifest ?& array['schema','source_sha256','source_bytes','container','sample_rate','channels','sample_width',
      'frame_count','data_offset','data_bytes','duration_ms','timeline_origin_sample','timeline_basis','chunk_limit_ms','chunk_count','chunks'])
    or (p_manifest-array['schema','source_sha256','source_bytes','container','sample_rate','channels','sample_width',
      'frame_count','data_offset','data_bytes','duration_ms','timeline_origin_sample','timeline_basis','chunk_limit_ms','chunk_count','chunks'])<>'{}'::jsonb
    or p_manifest->>'schema' is distinct from 'thinkframe.pcm-chunks.v1'
    or p_manifest->>'source_sha256' is distinct from p_sha
    or p_manifest->>'container' is distinct from case p_source->>'mime' when 'audio/wav' then 'wav' else 'aiff' end
    or p_manifest->'source_bytes' is distinct from p_source->'size'
    or p_manifest->'timeline_origin_sample' is distinct from '0'::jsonb
    or p_manifest->>'timeline_basis' is distinct from 'source_pcm_sample_offsets'
    or p_manifest->'chunk_limit_ms' is distinct from '20000'::jsonb then
    raise exception 'Exact measured PCM chunk contract required' using errcode='22023'; end if;
  foreach field in array array['source_bytes','sample_rate','channels','sample_width','frame_count','data_offset',
    'data_bytes','duration_ms','chunk_limit_ms','chunk_count'] loop
    if jsonb_typeof(p_manifest->field) is distinct from 'number' or p_manifest->>field !~ '^[0-9]{1,8}$' then
      raise exception 'PCM measurements must be exact bounded integers' using errcode='22023'; end if;
  end loop;
  frames:=(p_manifest->>'frame_count')::integer; rate:=(p_manifest->>'sample_rate')::integer;
  count:=(p_manifest->>'chunk_count')::integer;
  stride:=(p_manifest->>'channels')::integer*(p_manifest->>'sample_width')::integer;
  if rate not between 8000 and 48000 or (p_manifest->>'channels')::integer not in (1,2)
    or (p_manifest->>'sample_width')::integer not in (1,2,3,4)
    or (p_manifest->>'source_bytes')::integer not between 44 and 4194304
    or frames<=20*rate or frames>120*rate or (p_manifest->>'duration_ms')::integer<>frames::bigint*1000/rate
    or count not between 2 and 6 or count<>(frames+20*rate-1)/(20*rate)
    or (p_manifest->>'data_bytes')::integer<>frames*stride
    or (p_manifest->>'data_offset')::integer<20
    or (p_manifest->>'data_offset')::integer+(p_manifest->>'data_bytes')::integer>(p_manifest->>'source_bytes')::integer
    or jsonb_typeof(p_manifest->'chunks') is distinct from 'array' or jsonb_array_length(p_manifest->'chunks')<>count then
    raise exception 'PCM range or duration exceeds its independent authorization' using errcode='22023'; end if;
  for chunk in select value from jsonb_array_elements(p_manifest->'chunks') loop
    ordinal:=ordinal+1; first_sample:=(ordinal-1)*frames/count; last_sample:=ordinal*frames/count;
    input_bytes:=44+(last_sample-first_sample)*stride+(((last_sample-first_sample)*stride)%2);
    if jsonb_typeof(chunk) is distinct from 'object'
      or (chunk-array['ordinal','start_sample','end_sample','input_bytes','input_sha256'])<>'{}'::jsonb
      or not(chunk ?& array['ordinal','start_sample','end_sample','input_bytes','input_sha256'])
      or chunk->'ordinal' is distinct from to_jsonb(ordinal)
      or chunk->'start_sample' is distinct from to_jsonb(first_sample)
      or chunk->'end_sample' is distinct from to_jsonb(last_sample)
      or chunk->'input_bytes' is distinct from to_jsonb(input_bytes) or input_bytes>4194304
      or jsonb_typeof(chunk->'input_sha256') is distinct from 'string'
      or coalesce(chunk->>'input_sha256','') !~ '^[a-f0-9]{64}$' then
      raise exception 'PCM chunk identity or source continuity changed' using errcode='22023'; end if;
  end loop;
  return jsonb_build_object('schema','thinkframe.neural-longform-execution.v1','family',p_route->>'family',
    'operation','captions-long','memory_mib',p_route->'memory_mib','source_bytes',p_manifest->'source_bytes',
    'caption_bytes',0,'output_bytes',16384,'output_mime',short_contract->>'output_mime',
    'wall_seconds',count*2*230,'cpu_seconds',count*2*440,'request_seconds',p_seconds,'delay_seconds',p_delay,
    'checkpoint_bytes',count*16384,
    'chunk_attempt_limit',2,'job_attempt_limit',2,'aggregate_cues',128,'manifest',p_manifest,
    'chunk_execution_contract',short_contract);
end
$body$;
revoke all on function private.longform_execution_contract(jsonb,jsonb,text,jsonb,integer,integer)
  from public,anon,authenticated,service_role;

create function private.longform_resource_reservation(p_contract jsonb) returns jsonb
language sql immutable strict set search_path='' as $body$
  select jsonb_build_object('wall_seconds',(p_contract->>'wall_seconds')::integer,
    'cpu_seconds',(p_contract->>'cpu_seconds')::integer,
    'storage_bytes',(p_contract->>'output_bytes')::integer+(p_contract->>'checkpoint_bytes')::integer,
    'attempts',2,'destination','private.neural_media.artifact')
$body$;
revoke all on function private.longform_resource_reservation(jsonb) from public,anon,authenticated,service_role;

alter function public.authorize_graph_media_operation(uuid,uuid,text,text,uuid,text,jsonb,boolean)
  rename to authorize_graph_media_before_longform;
alter function public.authorize_graph_media_before_longform(uuid,uuid,text,text,uuid,text,jsonb,boolean) set schema private;
revoke all on function private.authorize_graph_media_before_longform(uuid,uuid,text,text,uuid,text,jsonb,boolean)
  from public,anon,authenticated,service_role;
create function public.authorize_graph_media_operation(p_workspace uuid,p_root uuid,p_graph_digest text,
  p_node text,p_request_id uuid,p_review_digest text,p_contract jsonb,p_consent boolean)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare actor uuid:=auth.uid(); tree private.route_roots%rowtype; graph jsonb; node jsonb; definition jsonb;
  selection jsonb:=p_contract->'selection'; execution jsonb; current_sources jsonb; sources jsonb; receipts jsonb;
  previous jsonb; fresh jsonb; grant_row jsonb; capacity jsonb; seconds integer; delay integer;
begin
  if selection->>'prompt' is distinct from 'captions-long' then
    return private.authorize_graph_media_before_longform(p_workspace,p_root,p_graph_digest,p_node,p_request_id,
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
      raise exception 'Long-form request identity was already reviewed' using errcode='23505'; end if;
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
    raise exception 'Existing long-form operation requires review or revocation' using errcode='23505'; end if;
  graph:=public.review_route_graph(p_workspace,p_root,false,null);
  select value into node from jsonb_array_elements(graph->'nodes') where value->>'id'=p_node;
  select value into definition from jsonb_array_elements(tree.graph_plan->'tasks') where value->>'id'=p_node;
  if graph->>'state' is distinct from 'bound' or node is null or definition is null
    or node->>'action' is distinct from 'media' or node->>'ready' is distinct from 'true' or node->>'job_id' is not null
    or definition->>'prompt' is distinct from 'captions-long' or definition->'seed' is distinct from '0'::jsonb
    or selection->'route'->>'workspace' is distinct from p_workspace::text
    or selection->'route'->>'family' is distinct from definition->>'family' then
    raise exception 'Exact released long-form graph node required' using errcode='42501'; end if;
  current_sources:=private.graph_media_sources(p_workspace,actor,definition,selection->'source'->>'token',null);
  execution:=private.longform_execution_contract(selection->'route',current_sources->'source',
    selection->>'source_sha256',selection#>'{execution_contract,manifest}',seconds,delay);
  if selection->'source' is distinct from current_sources->'source'
    or selection->'execution_contract' is distinct from execution then
    raise exception 'Long-form source or aggregate execution contract changed' using errcode='23505'; end if;
  sources:=node->'dependency_sources';
  if jsonb_typeof(sources) is distinct from 'array' or jsonb_array_length(sources) not between 1 and 14
    or exists(select 1 from jsonb_array_elements(sources) s where
      private.route_source(p_workspace,actor,(s->>'id')::uuid)->>'digest' is distinct from s->>'digest') then
    raise exception 'Released dependency receipts changed' using errcode='42501'; end if;
  capacity:=public.compute_availability(p_workspace);
  if coalesce(capacity->'denied','[]'::jsonb) ? 'neural_media' or not exists(
    select 1 from jsonb_array_elements(capacity->'listeners') listener where listener->'route'=selection->'route') then
    raise exception 'Registered caption deployment unavailable' using errcode='42501'; end if;
  fresh:=private.graph_media_review_contract(p_workspace,actor,p_root,p_graph_digest,p_request_id,node,selection,seconds,delay);
  if fresh is distinct from p_contract or private.graph_media_payload_digest(fresh) is distinct from p_review_digest then
    raise exception 'Exact long-form review changed; renewed approval required' using errcode='23505'; end if;
  select jsonb_agg(s-'excerpt' order by ordinal) into receipts
    from jsonb_array_elements(sources) with ordinality ordered(s,ordinal);
  grant_row:=jsonb_build_object('schema','thinkframe.graph-media-longform-authorization.v1','grant_id',gen_random_uuid(),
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

alter function private.graph_media_admission_blocker(uuid,jsonb,jsonb) rename to graph_media_blocker_before_longform;
revoke all on function private.graph_media_blocker_before_longform(uuid,jsonb,jsonb) from public,anon,authenticated,service_role;
create function private.graph_media_admission_blocker(p_root uuid,p_node jsonb,p_grant jsonb)
returns text language plpgsql security definer set search_path='' as $body$
declare tree private.route_roots%rowtype; workspace uuid; actor uuid; selection jsonb; definition jsonb;
  current_sources jsonb; execution jsonb; reservation jsonb; receipts jsonb; capacity jsonb; fresh jsonb;
  seconds integer; delay integer;
begin
  if p_grant->>'schema' is distinct from 'thinkframe.graph-media-longform-authorization.v1' then
    return private.graph_media_blocker_before_longform(p_root,p_node,p_grant); end if;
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
    or definition->>'prompt' is distinct from 'captions-long' or selection->'prompt' is distinct from definition->'prompt'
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
    execution:=private.longform_execution_contract(selection->'route',current_sources->'source',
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
  rename to submit_reviewed_graph_before_longform;
alter function public.submit_reviewed_graph_before_longform(uuid,uuid,uuid,text,text,text,boolean,jsonb,jsonb,jsonb,text,text,integer,integer)
  set schema private;
revoke all on function private.submit_reviewed_graph_before_longform(uuid,uuid,uuid,text,text,text,boolean,jsonb,jsonb,jsonb,text,text,integer,integer)
  from public,anon,authenticated,service_role;
create function public.submit_reviewed_graph_operation(p_workspace uuid,p_id uuid,p_root uuid,p_node text,
  p_graph_digest text,p_decision text,p_consent boolean,p_sources jsonb,p_status jsonb,p_route jsonb,
  p_source text,p_caption_source text,p_seconds integer,p_delay integer)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare actor uuid:=auth.uid(); grant_row jsonb; tree private.route_roots%rowtype; graph jsonb; node jsonb;
  reservation jsonb; execution jsonb; reason text; reviewed jsonb; peers jsonb; leg private.route_legs%rowtype;
begin
  grant_row:=private.graph_media_grant(p_root,p_node,p_id);
  if grant_row->>'schema' is distinct from 'thinkframe.graph-media-longform-authorization.v1' then
    return private.submit_reviewed_graph_before_longform(p_workspace,p_id,p_root,p_node,p_graph_digest,p_decision,
      p_consent,p_sources,p_status,p_route,p_source,p_caption_source,p_seconds,p_delay); end if;
  if auth.role() is distinct from 'service_role' or actor is null or not private.job_actor_allowed(p_workspace,actor)
    or p_consent is distinct from true then
    raise exception 'Long-form admission requires the existing internal controller' using errcode='42501'; end if;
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
    raise exception 'Long-form admission binding changed' using errcode='42501'; end if;
  select * into leg from private.route_legs where id=p_id;
  if found then
    if leg.root_id is distinct from p_root or leg.graph_node is distinct from p_node
      or not exists(select 1 from private.neural_media_longform where id=p_id and grant_digest=grant_row->>'grant_digest') then
      raise exception 'Long-form admission identity conflict' using errcode='23505'; end if;
    return public.read_graph_media_authorization(p_workspace,p_root,p_graph_digest,p_node,p_id,p_decision,
      p_route,p_source,null,p_seconds,p_delay);
  end if;
  if exists(select 1 from private.durable_jobs where id=p_id) then
    raise exception 'Existing attempt cannot be replaced' using errcode='23505'; end if;
  graph:=public.review_route_graph(p_workspace,p_root,false,null);
  select value into node from jsonb_array_elements(graph->'nodes') where value->>'id'=p_node;
  if node is null or node->'dependency_sources' is distinct from p_sources then
    raise exception 'Long-form dependencies changed' using errcode='23505'; end if;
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
    values(p_id,p_route,'captions-long',0,grant_row#>'{selection,source}',null);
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
  if not found then raise exception 'Long-form attempt already started' using errcode='23505'; end if;
  return public.read_graph_media_authorization(p_workspace,p_root,p_graph_digest,p_node,p_id,p_decision,
    p_route,p_source,null,p_seconds,p_delay);
end
$body$;
revoke all on function public.submit_reviewed_graph_operation(uuid,uuid,uuid,text,text,text,boolean,jsonb,jsonb,jsonb,text,text,integer,integer)
  from public,anon,authenticated,service_role;
grant execute on function public.submit_reviewed_graph_operation(uuid,uuid,uuid,text,text,text,boolean,jsonb,jsonb,jsonb,text,text,integer,integer)
  to authenticated,service_role;

alter function private.graph_media_dispatch_current(uuid,uuid,bigint) rename to graph_media_dispatch_before_longform;
revoke all on function private.graph_media_dispatch_before_longform(uuid,uuid,bigint) from public,anon,authenticated,service_role;
create function private.graph_media_dispatch_current(p_id uuid,p_worker uuid,p_fence bigint)
returns boolean language plpgsql security definer set search_path='' as $body$
declare job private.durable_jobs%rowtype; leg private.route_legs%rowtype; tree private.route_roots%rowtype;
  decision private.route_decisions%rowtype; media private.neural_media%rowtype; saved private.neural_media_longform%rowtype;
  grant_row jsonb; definition jsonb; selection jsonb; current_sources jsonb; execution jsonb; expected_review jsonb;
  membership text; rules jsonb;
begin
  select * into saved from private.neural_media_longform where id=p_id;
  if not found then return private.graph_media_dispatch_before_longform(p_id,p_worker,p_fence); end if;
  select * into job from private.durable_jobs where id=p_id and kind='neural_media' and state='running'
    and worker_id=p_worker and fence=p_fence and lease_until>clock_timestamp() and deadline>clock_timestamp()
    and cancel_requested_at is null and private.job_actor_allowed(workspace_id,actor_id);
  if not found or job.max_attempts<>2 or job.attempt not between 1 and 2 then return false; end if;
  select * into leg from private.route_legs where id=p_id and graph_node is not null;
  select * into tree from private.route_roots where root_id=leg.root_id;
  select * into decision from private.route_decisions where id=p_id;
  grant_row:=private.graph_media_grant(leg.root_id,leg.graph_node,p_id);
  if tree.root_id is null or tree.graph_media_history_uncertain or leg.root_id is distinct from saved.root_id
    or grant_row->>'schema' is distinct from 'thinkframe.graph-media-longform-authorization.v1'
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
  if not found or definition->>'action' is distinct from 'media' or definition->>'prompt' is distinct from 'captions-long'
    or media.prompt is distinct from 'captions-long' or media.seed<>0 or definition->'seed' is distinct from '0'::jsonb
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
    execution:=private.longform_execution_contract(media.route,current_sources->'source',selection->>'source_sha256',
      saved.contract->'manifest',(grant_row->>'seconds')::integer,(grant_row->>'delay')::integer);
  exception when sqlstate '42501' or sqlstate '22023' then return false;
  end;
  return media.source is not distinct from current_sources->'source' and saved.contract is not distinct from execution
    and grant_row->'resource_reservation' is not distinct from private.longform_resource_reservation(execution);
end
$body$;
revoke all on function private.graph_media_dispatch_current(uuid,uuid,bigint) from public,anon,authenticated,service_role;

create function private.neural_longform_context(p_id uuid,p_worker uuid,p_fence bigint,p_grant_digest text)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare context jsonb; saved private.neural_media_longform%rowtype;
begin
  if auth.role() is distinct from 'service_role' then raise exception 'Service role required' using errcode='42501'; end if;
  context:=public.neural_context(p_id,p_worker,p_fence);
  select * into saved from private.neural_media_longform where id=p_id;
  if context is null or not found or p_grant_digest is distinct from saved.grant_digest
    or context#>>'{graph_media_authorization,grant_digest}' is distinct from p_grant_digest
    or context#>'{graph_media_authorization,execution_contract}' is distinct from saved.contract then
    raise exception 'Long-form worker authorization or fence changed' using errcode='42501'; end if;
  return context||jsonb_build_object('contract_digest',saved.contract_digest);
end
$body$;
revoke all on function private.neural_longform_context(uuid,uuid,bigint,text) from public,anon,authenticated,service_role;

create function private.longform_attempt_view(p_attempt private.neural_media_chunk_attempts) returns jsonb
language sql stable set search_path='' as $body$
  select jsonb_build_object('id',p_attempt.id,'attempt',p_attempt.attempt,'fence',p_attempt.fence,'state',p_attempt.state,
    'started_at',p_attempt.started_at,'finished_at',p_attempt.finished_at,'elapsed_ms',p_attempt.elapsed_ms,
    'process_release',case when p_attempt.process_released_at is not null then 'confirmed' else 'unconfirmed' end,
    'sha256',p_attempt.sha256,'bytes',octet_length(p_attempt.artifact))
$body$;
revoke all on function private.longform_attempt_view(private.neural_media_chunk_attempts) from public,anon,authenticated,service_role;

create function public.read_neural_longform_checkpoint(p_id uuid,p_worker uuid,p_fence bigint,
  p_grant_digest text,p_ordinal integer default null)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare context jsonb; manifest jsonb; chunk jsonb; parts jsonb:='[]'::jsonb; attempts jsonb;
  completed private.neural_media_chunk_attempts%rowtype; selected jsonb;
begin
  context:=private.neural_longform_context(p_id,p_worker,p_fence,p_grant_digest);
  manifest:=context#>'{graph_media_authorization,execution_contract,manifest}';
  if p_ordinal is not null and p_ordinal not between 1 and (manifest->>'chunk_count')::integer then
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
  return jsonb_build_object('schema','thinkframe.neural-longform-checkpoint.v1','workspace_id',context->'workspace_id',
    'actor_id',context->'actor_id','id',p_id,'grant_digest',p_grant_digest,'contract_digest',context->>'contract_digest',
    'parts',parts,'selected',selected);
end
$body$;
revoke all on function public.read_neural_longform_checkpoint(uuid,uuid,bigint,text,integer) from public,anon,authenticated,service_role;
grant execute on function public.read_neural_longform_checkpoint(uuid,uuid,bigint,text,integer) to service_role;

create function public.begin_neural_longform_chunk(p_id uuid,p_worker uuid,p_fence bigint,
  p_grant_digest text,p_ordinal integer,p_input_sha256 text)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare context jsonb; chunk jsonb; contract jsonb; prior private.neural_media_chunk_attempts%rowtype; next_attempt integer;
begin
  context:=private.neural_longform_context(p_id,p_worker,p_fence,p_grant_digest);
  contract:=context#>'{graph_media_authorization,execution_contract}';
  chunk:=context#>'{graph_media_authorization,execution_contract,manifest,chunks}'->(p_ordinal-1);
  if p_ordinal is null or chunk is null or chunk->'ordinal' is distinct from to_jsonb(p_ordinal)
    or chunk->>'input_sha256' is distinct from p_input_sha256 then
    raise exception 'Exact chunk source digest required' using errcode='42501'; end if;
  select * into prior from private.neural_media_chunk_attempts where job_id=p_id and ordinal=p_ordinal
    order by attempt desc limit 1 for update;
  if prior.state='published' then return private.longform_attempt_view(prior)||jsonb_build_object('ordinal',p_ordinal); end if;
  if prior.state='started' and prior.fence=p_fence and prior.worker_id=p_worker then
    return private.longform_attempt_view(prior)||jsonb_build_object('ordinal',p_ordinal); end if;
  if not private.entitlement_dispatch_allowed(p_id,p_worker,p_fence) then
    raise exception 'Workspace long-form chunk entitlement unavailable' using errcode='42501'; end if;
  next_attempt:=coalesce(prior.attempt,0)+1;
  if next_attempt>2 then return jsonb_build_object('ordinal',p_ordinal,'state','exhausted'); end if;
  if prior.state='started' then
    update private.neural_media_chunk_attempts set state='interrupted',finished_at=clock_timestamp()
      where id=prior.id and state='started';
  end if;
  update private.neural_media_longform set wall_seconds_admitted=wall_seconds_admitted+230,
    cpu_seconds_admitted=cpu_seconds_admitted+440 where id=p_id
    and wall_seconds_admitted+230<=(contract->>'wall_seconds')::integer
    and cpu_seconds_admitted+440<=(contract->>'cpu_seconds')::integer;
  if not found then raise exception 'Long-form aggregate processing ceiling exhausted' using errcode='42501'; end if;
  insert into private.neural_media_chunk_attempts(job_id,ordinal,attempt,fence,worker_id,input_sha256)
    values(p_id,p_ordinal,next_attempt,p_fence,p_worker,p_input_sha256) returning * into prior;
  return private.longform_attempt_view(prior)||jsonb_build_object('ordinal',p_ordinal);
end
$body$;
revoke all on function public.begin_neural_longform_chunk(uuid,uuid,bigint,text,integer,text) from public,anon,authenticated,service_role;
grant execute on function public.begin_neural_longform_chunk(uuid,uuid,bigint,text,integer,text) to service_role;

create function public.publish_neural_longform_chunk(p_id uuid,p_worker uuid,p_fence bigint,p_grant_digest text,
  p_attempt uuid,p_ordinal integer,p_input_sha256 text,p_bytes text,p_sha256 text,p_elapsed_ms integer)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare context jsonb; chunk jsonb; media bytea; document jsonb; saved private.neural_media_chunk_attempts%rowtype;
  rate integer; duration_ms integer; format text; root uuid;
begin
  context:=private.neural_longform_context(p_id,p_worker,p_fence,p_grant_digest);
  chunk:=context#>'{graph_media_authorization,execution_contract,manifest,chunks}'->(p_ordinal-1);
  rate:=(context#>>'{graph_media_authorization,execution_contract,manifest,sample_rate}')::integer;
  if p_ordinal is null or chunk is null or chunk->'ordinal' is distinct from to_jsonb(p_ordinal)
    or chunk->>'input_sha256' is distinct from p_input_sha256 or p_bytes is null or length(p_bytes)>21848
    or coalesce(p_sha256,'') !~ '^[a-f0-9]{64}$' or p_elapsed_ms is null or p_elapsed_ms not between 0 and 300000 then
    raise exception 'Invalid long-form chunk publication' using errcode='22023'; end if;
  media:=decode(p_bytes,'base64');
  if octet_length(media) not between 44 and 16384 or encode(sha256(media),'hex') is distinct from p_sha256 then
    raise exception 'Chunk receipt integrity failed' using errcode='22023'; end if;
  format:=case context#>>'{route,family}' when 'speech-caption-srt' then 'srt' else 'vtt' end;
  document:=private.generated_caption_document(media,format);
  duration_ms:=((chunk->>'end_sample')::bigint-(chunk->>'start_sample')::bigint)*1000/rate;
  if exists(select 1 from jsonb_array_elements(document->'cues') cue where (cue->>'end_ms')::integer>duration_ms) then
    raise exception 'Chunk captions exceed the measured sample range' using errcode='22023'; end if;
  select * into saved from private.neural_media_chunk_attempts where id=p_attempt and job_id=p_id
    and ordinal=p_ordinal and worker_id=p_worker and fence=p_fence and input_sha256=p_input_sha256 for update;
  if not found then raise exception 'Chunk execution fence changed' using errcode='42501'; end if;
  if saved.state='published' then
    if saved.sha256 is distinct from p_sha256 or saved.artifact is distinct from media or saved.elapsed_ms is distinct from p_elapsed_ms then
      raise exception 'Immutable chunk publication conflict' using errcode='23505'; end if;
    return private.longform_attempt_view(saved)||jsonb_build_object('ordinal',p_ordinal);
  end if;
  if saved.state<>'started' then raise exception 'Chunk attempt is already settled' using errcode='42501'; end if;
  update private.neural_media_chunk_attempts set state='published',artifact=media,sha256=p_sha256,
    elapsed_ms=p_elapsed_ms,finished_at=clock_timestamp(),process_released_at=clock_timestamp()
    where id=p_attempt returning * into saved;
  root:=(context#>>'{graph_media_authorization,root_id}')::uuid;
  update private.route_roots set graph_media_output_bytes=graph_media_output_bytes+octet_length(media) where root_id=root;
  return private.longform_attempt_view(saved)||jsonb_build_object('ordinal',p_ordinal);
end
$body$;
revoke all on function public.publish_neural_longform_chunk(uuid,uuid,bigint,text,uuid,integer,text,text,text,integer)
  from public,anon,authenticated,service_role;
grant execute on function public.publish_neural_longform_chunk(uuid,uuid,bigint,text,uuid,integer,text,text,text,integer) to service_role;

create function public.interrupt_neural_longform_chunk(p_id uuid,p_worker uuid,p_fence bigint,p_grant_digest text,
  p_attempt uuid,p_elapsed_ms integer)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare context jsonb; saved private.neural_media_chunk_attempts%rowtype;
begin
  context:=private.neural_longform_context(p_id,p_worker,p_fence,p_grant_digest);
  if p_elapsed_ms is not null and p_elapsed_ms not between 0 and 300000 then
    raise exception 'Invalid worker duration' using errcode='22023'; end if;
  select * into saved from private.neural_media_chunk_attempts where id=p_attempt and job_id=p_id
    and worker_id=p_worker and fence=p_fence for update;
  if not found then raise exception 'Chunk execution fence changed' using errcode='42501'; end if;
  if saved.state='started' then
    update private.neural_media_chunk_attempts set state='interrupted',elapsed_ms=p_elapsed_ms,
      finished_at=clock_timestamp() where id=p_attempt returning * into saved;
  end if;
  return private.longform_attempt_view(saved)||jsonb_build_object('ordinal',saved.ordinal);
end
$body$;
revoke all on function public.interrupt_neural_longform_chunk(uuid,uuid,bigint,text,uuid,integer)
  from public,anon,authenticated,service_role;
grant execute on function public.interrupt_neural_longform_chunk(uuid,uuid,bigint,text,uuid,integer) to service_role;

-- Preserve the caption revision text, count, provenance and byte rules while
-- accepting the reviewed source-relative clock of bounded PCM aggregation.
create or replace function private.caption_bytes(p_cues jsonb,p_format text,p_language text,p_origin text)
returns bytea language plpgsql immutable set search_path='' as $$
declare
  cue jsonb; ordinal integer:=0; previous_end integer:=0; first_ms integer; last_ms integer;
  lines text[]:='{}'; result bytea; separator text; first_stamp text; last_stamp text;
begin
  if p_format is null or p_format not in ('srt','vtt') or p_origin is null
    or p_origin not in ('generated','user_edited')
    or (p_language is not null and p_language !~ '^[A-Za-z]{2,8}(-[A-Za-z0-9]{1,8}){0,3}$')
    or jsonb_typeof(p_cues) is distinct from 'array'
    or jsonb_array_length(p_cues) not between 1 and 128 or octet_length(p_cues::text)>65536 then
    raise exception 'Invalid caption document' using errcode='22023'; end if;
  separator:=case when p_format='vtt' then '.' else ',' end;
  if p_format='vtt' then
    lines:=array['WEBVTT','',case when p_origin='generated'
      then 'NOTE CTC-derived offsets relative to decoded audio; not verified subtitles.'
      else 'NOTE User-edited captions; original generated timing is preserved.' end,''];
    if p_language is not null then
      lines:=lines||array['NOTE '||case when p_origin='generated' then 'Model tokenizer language: '
        else 'User-supplied language: ' end||p_language,''];
    end if;
  end if;
  for cue in select value from jsonb_array_elements(p_cues) loop
    ordinal:=ordinal+1;
    if jsonb_typeof(cue) is distinct from 'object'
      or (cue-array['ordinal','start_ms','end_ms','text'])<>'{}'::jsonb
      or not (cue ?& array['ordinal','start_ms','end_ms','text'])
      or jsonb_typeof(cue->'ordinal') is distinct from 'number'
      or cue->>'ordinal' is distinct from ordinal::text
      or jsonb_typeof(cue->'start_ms') is distinct from 'number'
      or jsonb_typeof(cue->'end_ms') is distinct from 'number'
      or (cue->>'start_ms') !~ '^(0|[1-9][0-9]{0,5})$'
      or (cue->>'end_ms') !~ '^[1-9][0-9]{0,5}$'
      or jsonb_typeof(cue->'text') is distinct from 'string'
      or private.caption_text_allowed(cue->>'text') is distinct from true then
      raise exception 'Invalid caption cue' using errcode='22023'; end if;
    first_ms:=(cue->>'start_ms')::integer;
    last_ms:=(cue->>'end_ms')::integer;
    if first_ms<previous_end or first_ms>=last_ms or last_ms>120000 then
      raise exception 'Invalid caption timing' using errcode='22023'; end if;
    previous_end:=last_ms;
    first_stamp:=lpad((first_ms/3600000)::text,2,'0')||':'||lpad(((first_ms/60000)%60)::text,2,'0')||':'||
      lpad(((first_ms/1000)%60)::text,2,'0')||separator||lpad((first_ms%1000)::text,3,'0');
    last_stamp:=lpad((last_ms/3600000)::text,2,'0')||':'||lpad(((last_ms/60000)%60)::text,2,'0')||':'||
      lpad(((last_ms/1000)%60)::text,2,'0')||separator||lpad((last_ms%1000)::text,3,'0');
    if p_format='srt' then lines:=array_append(lines,ordinal::text); end if;
    lines:=lines||array[first_stamp||' --> '||last_stamp,cue->>'text',''];
  end loop;
  result:=convert_to(array_to_string(lines,E'\n'),'UTF8');
  if octet_length(result)<44 then
    result:=result||convert_to(repeat(E'\n',44-octet_length(result)),'UTF8');
  end if;
  if octet_length(result)>16384 then
    raise exception 'Caption artifact limit' using errcode='22023'; end if;
  return result;
end $$;

-- Parse only this platform's original, receipt-verified generated format. The
-- immutable times originate here, never in a caller's proposed edit payload.
create or replace function private.generated_caption_document(p_artifact bytea,p_format text)
returns jsonb language plpgsql immutable set search_path='' as $$
declare
  document text; blocks text[]; lines text[]; stamps text[]; block_index integer:=1;
  item integer; ordinal integer:=0; first_ms integer; last_ms integer; time_line text;
  cue_text text; language text; cues jsonb:='[]'::jsonb; time_pattern text;
begin
  if p_artifact is null or octet_length(p_artifact) not between 44 and 16384
    or p_format is null or p_format not in ('srt','vtt') then
    raise exception 'Unavailable generated captions' using errcode='22023'; end if;
  document:=convert_from(p_artifact,'UTF8');
  blocks:=regexp_split_to_array(rtrim(document,E'\n'),E'\n\n+');
  if p_format='vtt' then
    if cardinality(blocks)<3 or blocks[1]<>'WEBVTT' or blocks[2]<>
      'NOTE CTC-derived offsets relative to decoded audio; not verified subtitles.' then
      raise exception 'Invalid generated WebVTT' using errcode='22023'; end if;
    block_index:=3;
    if blocks[block_index] like 'NOTE Model tokenizer language: %' then
      language:=substr(blocks[block_index],32);
      if language !~ '^[A-Za-z]{2,8}(-[A-Za-z0-9]{1,8}){0,3}$' then
        raise exception 'Invalid generated language' using errcode='22023'; end if;
      block_index:=block_index+1;
    end if;
  end if;
  time_pattern:='^([0-9]{2}):([0-9]{2}):([0-9]{2})'||case when p_format='srt' then ',' else '[.]' end||
    '([0-9]{3}) --> ([0-9]{2}):([0-9]{2}):([0-9]{2})'||case when p_format='srt' then ',' else '[.]' end||'([0-9]{3})$';
  if cardinality(blocks)-block_index+1 not between 1 and 128 then
    raise exception 'Generated caption count limit' using errcode='22023'; end if;
  for item in block_index..cardinality(blocks) loop
    ordinal:=ordinal+1;
    lines:=string_to_array(blocks[item],E'\n');
    if p_format='srt' then
      if cardinality(lines)<>3 or lines[1] is distinct from ordinal::text then
        raise exception 'Invalid generated SRT' using errcode='22023'; end if;
      time_line:=lines[2]; cue_text:=lines[3];
    else
      if cardinality(lines)<>2 then
        raise exception 'Invalid generated WebVTT cue' using errcode='22023'; end if;
      time_line:=lines[1]; cue_text:=lines[2];
    end if;
    stamps:=regexp_match(time_line,time_pattern);
    if stamps is null or stamps[2]::integer>=60 or stamps[3]::integer>=60
      or stamps[6]::integer>=60 or stamps[7]::integer>=60 then
      raise exception 'Invalid generated cue times' using errcode='22023'; end if;
    first_ms:=((stamps[1]::integer*60+stamps[2]::integer)*60+stamps[3]::integer)*1000+stamps[4]::integer;
    last_ms:=((stamps[5]::integer*60+stamps[6]::integer)*60+stamps[7]::integer)*1000+stamps[8]::integer;
    cues:=cues||jsonb_build_array(jsonb_build_object('ordinal',ordinal,'start_ms',first_ms,
      'end_ms',last_ms,'text',cue_text));
  end loop;
  if p_artifact is distinct from private.caption_bytes(cues,p_format,language,'generated') then
    raise exception 'Noncanonical generated captions' using errcode='22023'; end if;
  return jsonb_build_object('cues',cues,'language',language);
end $$;

revoke all on function private.caption_bytes(jsonb,text,text,text),
  private.generated_caption_document(bytea,text) from public,anon,authenticated,service_role;

-- A private checkpoint can be exported independently of parent success. It
-- remains bound to this actor, retained source version and immutable range.
-- After source removal only progress metadata is readable; no cue bytes are
-- released, and the existing parent erasure command removes all checkpoints.
create function public.read_neural_longform_progress(p_workspace uuid,p_id uuid,p_chunk integer default null)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare actor uuid:=auth.uid(); job private.durable_jobs%rowtype; media private.neural_media%rowtype;
  saved private.neural_media_longform%rowtype; leg private.route_legs%rowtype; decision private.route_decisions%rowtype;
  manifest jsonb; chunk jsonb; attempts jsonb; chunks jsonb:='[]'::jsonb; selected jsonb;
  completed integer:=0; current_source boolean; state text; chunk_index integer;
  latest private.neural_media_chunk_attempts%rowtype; receipt private.neural_media_chunk_attempts%rowtype;
begin
  if actor is null or p_workspace is null or p_id is null
    or not private.job_actor_allowed(p_workspace,actor)
    or p_chunk is not null and p_chunk not between 1 and 6 then
    raise exception 'Forbidden long-form progress request' using errcode='42501'; end if;
  select * into job from private.durable_jobs where id=p_id and workspace_id=p_workspace
    and actor_id=actor and kind='neural_media' for share;
  if not found then raise exception 'Private long-form job unavailable' using errcode='42501'; end if;
  select * into media from private.neural_media where id=p_id and expires_at>clock_timestamp() for share;
  if not found or media.prompt<>'captions-long' or media.source is null then
    raise exception 'Private long-form source unavailable' using errcode='42501'; end if;
  select * into saved from private.neural_media_longform where id=p_id;
  select * into leg from private.route_legs where id=p_id and root_id=saved.root_id;
  select * into decision from private.route_decisions where id=p_id;
  if saved.id is null or leg.id is null or leg.graph_node is null or decision.id is null
    or decision.graph_authorization_digest is distinct from saved.grant_digest
    or decision.graph_operation_review->>'graph_digest' is null then
    raise exception 'Long-form graph receipt unavailable' using errcode='42501'; end if;
  manifest:=saved.contract->'manifest';
  current_source:=exists(select 1 from private.vision_sources(p_workspace,actor) source where source=media.source);
  if current_source then
    perform 1 from storage.objects o where o.bucket_id='thinkframe-media'
      and o.id=(media.source->>'object')::uuid and o.version=media.source->>'version'
      and o.name=media.source->>'path' and o.owner_id=actor::text for share;
    current_source:=found;
  end if;
  if p_chunk is not null and not current_source then
    raise exception 'Partial export source unavailable' using errcode='42501'; end if;
  if p_chunk is not null and p_chunk>(manifest->>'chunk_count')::integer then
    raise exception 'Unknown source interval' using errcode='22023'; end if;
  for chunk in select value from jsonb_array_elements(manifest->'chunks') loop
    chunk_index:=(chunk->>'ordinal')::integer;
    select coalesce(jsonb_agg(private.longform_attempt_view(a) order by a.attempt),'[]'::jsonb)
      into attempts from private.neural_media_chunk_attempts a where a.job_id=p_id and a.ordinal=chunk_index;
    select * into latest from private.neural_media_chunk_attempts a where a.job_id=p_id and a.ordinal=chunk_index
      order by a.attempt desc limit 1;
    select * into receipt from private.neural_media_chunk_attempts a where a.job_id=p_id
      and a.ordinal=chunk_index and a.state='published';
    if receipt.id is not null then
      state:='completed'; completed:=completed+1;
    elsif latest.state='started' and job.state='running' and latest.fence=job.fence
      and latest.worker_id=job.worker_id and job.lease_until>clock_timestamp() then state:='running';
    elsif jsonb_array_length(attempts)=2 then state:='exhausted';
    elsif latest.id is not null then state:='interrupted';
    else state:='pending'; end if;
    chunks:=chunks||jsonb_build_array(jsonb_build_object('ordinal',chunk_index,
      'start_sample',chunk->'start_sample','end_sample',chunk->'end_sample','input_sha256',chunk->'input_sha256',
      'state',state,'attempts',attempts));
    if p_chunk=chunk_index then
      if receipt.id is null or receipt.sha256 is distinct from encode(sha256(receipt.artifact),'hex') then
        raise exception 'Partial checkpoint unavailable' using errcode='42501'; end if;
      selected:=jsonb_build_object('ordinal',chunk_index,
        'format',case media.route->>'family' when 'speech-caption-srt' then 'srt' else 'vtt' end,
        'sha256',receipt.sha256,'bytes',octet_length(receipt.artifact),
        'data',replace(encode(receipt.artifact,'base64'),E'\n',''));
    end if;
  end loop;
  if job.state='succeeded' and completed<>(manifest->>'chunk_count')::integer then
    raise exception 'Incomplete parent publication receipt' using errcode='23505'; end if;
  return jsonb_build_object('workspace_id',p_workspace,'actor_id',actor,'job_id',p_id,
    'root_id',saved.root_id,'graph_node',leg.graph_node,'graph_digest',decision.graph_operation_review->>'graph_digest',
    'source_token',media.source->>'token','source_sha256',manifest->>'source_sha256','source_current',current_source,
    'state',job.state,'origin','generated','timing','ctc_source_sample_offsets',
    'sample_rate',manifest->'sample_rate','frame_count',manifest->'frame_count','duration_ms',manifest->'duration_ms',
    'chunk_count',manifest->'chunk_count','completed_count',completed,'expires_at',media.expires_at,
    'chunks',chunks,'selected',selected,'export',null);
end
$body$;
revoke all on function public.read_neural_longform_progress(uuid,uuid,integer) from public,anon,authenticated,service_role;
grant execute on function public.read_neural_longform_progress(uuid,uuid,integer) to authenticated;

-- Metadata identifies this separately authorized operation before any result
-- exists. Existing cancellation, deletion and direct short-job policy stays in
-- the original command implementation; no new direct submission is introduced.
alter function private.neural_jobs_impl(uuid,text,uuid,jsonb,text,integer,boolean,text,text)
  rename to neural_jobs_before_longform_projection;
revoke all on function private.neural_jobs_before_longform_projection(uuid,text,uuid,jsonb,text,integer,boolean,text,text)
  from public,anon,authenticated,service_role;
create function private.neural_jobs_impl(p_workspace uuid,p_action text,p_id uuid,p_route jsonb,
  p_prompt text,p_seed integer,p_consent boolean,p_source text,p_caption_source text)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare result jsonb;
begin
  result:=private.neural_jobs_before_longform_projection(p_workspace,p_action,p_id,p_route,p_prompt,p_seed,
    p_consent,p_source,p_caption_source);
  return (select coalesce(jsonb_agg(item||jsonb_build_object('longform',exists(
    select 1 from private.neural_media_longform f where f.id=(item->>'id')::uuid)) order by ordinal),'[]'::jsonb)
    from jsonb_array_elements(result) with ordinality ordered(item,ordinal));
end
$body$;
revoke all on function private.neural_jobs_impl(uuid,text,uuid,jsonb,text,integer,boolean,text,text)
  from public,anon,authenticated,service_role;

-- Settle only capacity never admitted to a chunk and independently retained
-- storage. A terminal parent does not prove that an uncertain generator or
-- speech process stopped. All admitted processing ceilings remain charged.
create function private.reconcile_longform_media_hold(p_id uuid) returns void
language plpgsql security definer set search_path='' as $body$
declare root uuid; leg private.route_legs%rowtype; saved private.neural_media_longform%rowtype;
  job private.durable_jobs%rowtype; media private.neural_media%rowtype; retained integer;
  final_bytes integer:=0; wall_release integer; cpu_release integer; storage_release integer;
  stamp timestamptz:=clock_timestamp();
begin
  select root_id into root from private.neural_media_longform where id=p_id;
  if root is null then return; end if;
  perform 1 from private.route_roots where root_id=root for update;
  if not found then return; end if;
  select * into leg from private.route_legs where id=p_id for update;
  select * into saved from private.neural_media_longform where id=p_id for update;
  select * into job from private.durable_jobs where id=p_id;
  if leg.id is null or saved.id is null or job.id is null or job.state in ('queued','running')
    or saved.storage_settled_at is not null or leg.media_storage_erased_at is not null then return; end if;
  select * into media from private.neural_media where id=p_id;
  if job.state='succeeded' and media.artifact is not null
    and job.result->>'sha256'=encode(sha256(media.artifact),'hex')
    and job.result->>'bytes'=octet_length(media.artifact)::text
    and octet_length(media.artifact) between 44 and 16384 then
    final_bytes:=octet_length(media.artifact);
  end if;
  select coalesce(sum(octet_length(artifact)),0)::integer+final_bytes into retained
    from private.neural_media_chunk_attempts where job_id=p_id and state='published';
  wall_release:=leg.media_wall_seconds_reserved-saved.wall_seconds_admitted;
  cpu_release:=leg.media_cpu_seconds_reserved-saved.cpu_seconds_admitted;
  storage_release:=leg.media_storage_bytes_reserved-retained;
  if wall_release<0 or cpu_release<0 or storage_release<0
    or job.state='succeeded' and final_bytes=0 then
    raise exception 'Long-form retained resource evidence conflicts' using errcode='23505'; end if;
  update private.route_roots set
    graph_media_wall_seconds_reserved=graph_media_wall_seconds_reserved-wall_release,
    graph_media_cpu_seconds_reserved=graph_media_cpu_seconds_reserved-cpu_release,
    graph_media_storage_bytes_reserved=graph_media_storage_bytes_reserved-storage_release,
    graph_media_output_bytes=graph_media_output_bytes+final_bytes
    where root_id=root and graph_media_wall_seconds_reserved>=wall_release
      and graph_media_cpu_seconds_reserved>=cpu_release and graph_media_storage_bytes_reserved>=storage_release;
  if not found then raise exception 'Long-form settlement would erase an unresolved hold' using errcode='23505'; end if;
  update private.neural_media_longform set storage_settled_bytes=retained,storage_settled_at=stamp where id=p_id;
  if final_bytes>0 then
    update private.route_legs set media_reservation_state='published',media_output_bytes=final_bytes,
      media_receipt_sha256=job.result->>'sha256',media_settlement_fence=job.fence,
      media_settled_at=coalesce(job.finished_at,stamp) where id=p_id;
  else
    update private.route_legs set media_reservation_state=case when saved.wall_seconds_admitted=0
        then 'released' else 'unresolved' end,
      media_settlement_fence=job.fence,media_settled_at=coalesce(job.finished_at,stamp) where id=p_id;
  end if;
end
$body$;
revoke all on function private.reconcile_longform_media_hold(uuid) from public,anon,authenticated,service_role;

-- The final bytes are reconstructed from every immutable chunk receipt. The
-- worker's aggregation is checked independently, and cannot replace missing
-- intervals with fabricated timestamps or silently discard excess cues.
alter function public.publish_neural(uuid,uuid,bigint,jsonb,text,text,text,text,jsonb)
  rename to publish_neural_before_longform;
alter function public.publish_neural_before_longform(uuid,uuid,bigint,jsonb,text,text,text,text,jsonb) set schema private;
revoke all on function private.publish_neural_before_longform(uuid,uuid,bigint,jsonb,text,text,text,text,jsonb)
  from public,anon,authenticated,service_role;
create function public.publish_neural(p_id uuid,p_worker uuid,p_fence bigint,p_route jsonb,
  p_bytes text,p_sha text,p_input text,p_caption_input text,p_execution_contract jsonb)
returns text language plpgsql security definer set search_path='' as $body$
declare root uuid; context jsonb; authorization jsonb; manifest jsonb; chunk jsonb;
  receipt private.neural_media_chunk_attempts%rowtype; document jsonb; cue jsonb; cues jsonb:='[]'::jsonb;
  format text; language text; mixed_language boolean:=false; first_language boolean:=true;
  offset_ms integer; span_ms integer; cue_index integer:=0; rate integer; content bytea; result text;
begin
  if not exists(select 1 from private.neural_media_longform where id=p_id) then
    return private.publish_neural_before_longform(p_id,p_worker,p_fence,p_route,p_bytes,p_sha,p_input,p_caption_input,p_execution_contract);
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
    or p_execution_contract->>'schema' is distinct from 'thinkframe.neural-longform-execution.v1'
    or p_bytes is null or length(p_bytes)>21848 or coalesce(p_sha,'') !~ '^[a-f0-9]{64}$' then
    raise exception 'Exact long-form publication contract required' using errcode='42501'; end if;
  manifest:=p_execution_contract->'manifest'; rate:=(manifest->>'sample_rate')::integer;
  format:=case p_route->>'family' when 'speech-caption-srt' then 'srt' else 'vtt' end;
  for chunk in select value from jsonb_array_elements(manifest->'chunks') loop
    select * into receipt from private.neural_media_chunk_attempts where job_id=p_id
      and ordinal=(chunk->>'ordinal')::integer and state='published';
    if not found or receipt.input_sha256 is distinct from chunk->>'input_sha256'
      or receipt.process_released_at is null or receipt.sha256 is distinct from encode(sha256(receipt.artifact),'hex') then
      raise exception 'Every source interval requires an authenticated checkpoint' using errcode='42501'; end if;
    document:=private.generated_caption_document(receipt.artifact,format);
    if first_language then language:=document->>'language'; first_language:=false;
    elsif language is distinct from document->>'language' then mixed_language:=true; end if;
    offset_ms:=(chunk->>'start_sample')::bigint*1000/rate;
    span_ms:=((chunk->>'end_sample')::bigint-(chunk->>'start_sample')::bigint)*1000/rate;
    for cue in select value from jsonb_array_elements(document->'cues') loop
      cue_index:=cue_index+1;
      if cue_index>128 or (cue->>'end_ms')::integer>span_ms then
        raise exception 'Bounded aggregation cannot discard or extend source evidence' using errcode='22023'; end if;
      cues:=cues||jsonb_build_array(jsonb_build_object('ordinal',cue_index,
        'start_ms',(cue->>'start_ms')::integer+offset_ms,'end_ms',(cue->>'end_ms')::integer+offset_ms,
        'text',cue->>'text'));
    end loop;
  end loop;
  if mixed_language then language:=null; end if;
  content:=private.caption_bytes(cues,format,language,'generated');
  if content is distinct from decode(p_bytes,'base64') or encode(sha256(content),'hex') is distinct from p_sha then
    raise exception 'Final captions differ from their immutable source checkpoints' using errcode='23505'; end if;
  result:=private.publish_neural_before_exact_media(p_id,p_worker,p_fence,p_route,p_bytes,p_sha,p_input,null);
  if result='SUCCEEDED' then
    perform private.reconcile_longform_media_hold(p_id);
    if not exists(select 1 from private.route_legs where id=p_id and root_id=root
      and media_reservation_state='published' and media_receipt_sha256=p_sha
      and media_output_bytes=octet_length(content) and media_settlement_fence=p_fence
      and media_storage_erased_at is null) then
      raise exception 'Long-form final receipt settlement conflict' using errcode='23505'; end if;
  end if;
  return result;
end
$body$;
revoke all on function public.publish_neural(uuid,uuid,bigint,jsonb,text,text,text,text,jsonb) from public,anon,authenticated,service_role;
grant execute on function public.publish_neural(uuid,uuid,bigint,jsonb,text,text,text,text,jsonb) to service_role;

-- Keep all earlier short-media settlement rules, with explicit attribution
-- for a long-form parent and its separately retained private checkpoints.
create or replace function private.reconcile_graph_media_holds(p_root uuid) returns void
language plpgsql security definer set search_path='' as $body$
declare item record; wall_release integer; cpu_release integer; storage_release bigint;
  published integer; stamp timestamptz:=clock_timestamp();
begin
  perform 1 from private.route_roots where root_id=p_root for update;
  if not found then return; end if;
  for item in
    select l.*,j.state as job_state,j.attempt as job_attempt,j.fence as job_fence,
      j.finished_at as job_finished_at,j.result as job_result,n.id as artifact_id,n.artifact
    from private.route_legs l join private.durable_jobs j on j.id=l.id
      left join private.neural_media n on n.id=l.id
    where l.root_id=p_root and l.media_reservation_state<>'none'
    order by l.revision,l.id for update of l
  loop
    if exists(select 1 from private.neural_media_longform where id=item.id) then
      perform private.reconcile_longform_media_hold(item.id);
      continue;
    end if;
    wall_release:=0; cpu_release:=0; storage_release:=0; published:=0;
    if item.media_reservation_state<>'released' and item.job_attempt=0
      and item.job_state in ('cancelled','failed') then
      wall_release:=item.media_wall_seconds_reserved;
      cpu_release:=item.media_cpu_seconds_reserved;
      if item.media_storage_erased_at is null then storage_release:=item.media_storage_bytes_reserved; end if;
      update private.route_legs set media_reservation_state='released',
        media_settlement_fence=item.job_fence,media_settled_at=coalesce(item.job_finished_at,stamp),
        media_storage_erased_at=coalesce(media_storage_erased_at,stamp) where id=item.id;
    elsif item.job_state='succeeded' and item.artifact is not null
      and item.media_receipt_sha256 is null and item.media_storage_erased_at is null
      and octet_length(item.artifact) between 44 and item.media_storage_bytes_reserved
      and encode(sha256(item.artifact),'hex')=item.job_result->>'sha256'
      and octet_length(item.artifact)::text=item.job_result->>'bytes' then
      published:=octet_length(item.artifact);
      storage_release:=item.media_storage_bytes_reserved-published;
      update private.route_legs set media_reservation_state='published',media_output_bytes=published,
        media_receipt_sha256=item.job_result->>'sha256',media_settlement_fence=item.job_fence,
        media_settled_at=coalesce(item.job_finished_at,stamp) where id=item.id;
    elsif item.job_state not in ('queued','running') and item.artifact is null
      and item.media_storage_erased_at is null then
      storage_release:=case when item.media_reservation_state='released' then 0
        else coalesce(item.media_output_bytes,item.media_storage_bytes_reserved) end;
      update private.route_legs set media_storage_erased_at=stamp,
        media_reservation_state=case when media_reservation_state in ('released','published')
          then media_reservation_state else 'unresolved' end where id=item.id;
    elsif item.job_state not in ('queued','running') and item.media_reservation_state='reserved' then
      update private.route_legs set media_reservation_state='unresolved' where id=item.id;
    end if;
    if wall_release<>0 or cpu_release<>0 or storage_release<>0 or published<>0 then
      update private.route_roots set
        graph_media_wall_seconds_reserved=graph_media_wall_seconds_reserved-wall_release,
        graph_media_cpu_seconds_reserved=graph_media_cpu_seconds_reserved-cpu_release,
        graph_media_storage_bytes_reserved=graph_media_storage_bytes_reserved-storage_release,
        graph_media_output_bytes=graph_media_output_bytes+published
      where root_id=p_root and graph_media_wall_seconds_reserved>=wall_release
        and graph_media_cpu_seconds_reserved>=cpu_release and graph_media_storage_bytes_reserved>=storage_release;
      if not found then raise exception 'Media settlement would erase an unresolved hold' using errcode='23505'; end if;
    end if;
  end loop;
end
$body$;
revoke all on function private.reconcile_graph_media_holds(uuid) from public,anon,authenticated,service_role;

alter function private.release_erased_graph_media_storage(uuid) rename to release_media_storage_before_longform;
revoke all on function private.release_media_storage_before_longform(uuid) from public,anon,authenticated,service_role;
create function private.release_erased_graph_media_storage(p_id uuid) returns void
language plpgsql security definer set search_path='' as $body$
declare root uuid; leg private.route_legs%rowtype; saved private.neural_media_longform%rowtype;
  released bigint; wall_release integer:=0; cpu_release integer:=0; stamp timestamptz:=clock_timestamp();
begin
  select root_id into root from private.neural_media_longform where id=p_id;
  if root is null then perform private.release_media_storage_before_longform(p_id); return; end if;
  perform 1 from private.route_roots where root_id=root for update nowait;
  if not found then return; end if;
  perform private.reconcile_longform_media_hold(p_id);
  select * into leg from private.route_legs where id=p_id for update;
  select * into saved from private.neural_media_longform where id=p_id for update;
  if leg.id is null or saved.id is null or leg.media_storage_erased_at is not null then return; end if;
  if saved.storage_settled_at is null then
    -- Erasure serializes with chunk admission under the root lock. Only work
    -- never admitted can be released; an absent final output proves no more.
    released:=leg.media_storage_bytes_reserved;
    wall_release:=leg.media_wall_seconds_reserved-saved.wall_seconds_admitted;
    cpu_release:=leg.media_cpu_seconds_reserved-saved.cpu_seconds_admitted;
    if wall_release<0 or cpu_release<0 then
      raise exception 'Long-form erasure has conflicting processing holds' using errcode='23505'; end if;
    update private.neural_media_longform set storage_settled_bytes=0,storage_settled_at=stamp where id=p_id;
  else released:=saved.storage_settled_bytes; end if;
  update private.route_roots set graph_media_storage_bytes_reserved=graph_media_storage_bytes_reserved-released,
    graph_media_wall_seconds_reserved=graph_media_wall_seconds_reserved-wall_release,
    graph_media_cpu_seconds_reserved=graph_media_cpu_seconds_reserved-cpu_release
    where root_id=root and graph_media_storage_bytes_reserved>=released
      and graph_media_wall_seconds_reserved>=wall_release and graph_media_cpu_seconds_reserved>=cpu_release;
  if not found then raise exception 'Long-form erased storage settlement conflict' using errcode='23505'; end if;
  update private.route_legs set media_storage_erased_at=stamp,
    media_reservation_state=case when media_reservation_state in ('released','published') then media_reservation_state
      when saved.wall_seconds_admitted=0 then 'released' else 'unresolved' end where id=p_id;
exception when lock_not_available then
  raise exception 'Long-form publication is in progress; retry erasure' using errcode='40001';
end
$body$;
revoke all on function private.release_erased_graph_media_storage(uuid) from public,anon,authenticated,service_role;


-- Extend the existing complete resource totals before detail truncation.
-- Actor/workspace checks, local/provider reservations and device occupancy
-- remain identical to 012; chunk work is never charged as model tokens.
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

commit;
