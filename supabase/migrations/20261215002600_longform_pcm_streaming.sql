-- Independently authorized finite PCM streaming captions. Existing short,
-- 014 whole-buffer PCM and 017 video contracts keep their original limits.
-- Reuses the neural job, graph grants, compute allocations and chunk ledger.
begin;

alter table private.route_legs drop constraint route_legs_media_wall_seconds_reserved_check;
alter table private.route_legs add constraint route_legs_media_wall_seconds_reserved_check
  check(media_wall_seconds_reserved between 0 and 3000);
alter table private.route_legs drop constraint route_legs_media_cpu_seconds_reserved_check;
alter table private.route_legs add constraint route_legs_media_cpu_seconds_reserved_check
  check(media_cpu_seconds_reserved between 0 and 5400);
alter table private.route_legs drop constraint route_legs_media_storage_bytes_reserved_check;
alter table private.route_legs add constraint route_legs_media_storage_bytes_reserved_check
  check(media_storage_bytes_reserved between 0 and 753664);
alter table private.neural_media_longform drop constraint neural_media_longform_wall_seconds_admitted_check;
alter table private.neural_media_longform add constraint neural_media_longform_wall_seconds_admitted_check
  check(wall_seconds_admitted between 0 and 3000);
alter table private.neural_media_longform drop constraint neural_media_longform_cpu_seconds_admitted_check;
alter table private.neural_media_longform add constraint neural_media_longform_cpu_seconds_admitted_check
  check(cpu_seconds_admitted between 0 and 5400);
alter table private.neural_media_longform drop constraint neural_media_longform_storage_settled_bytes_check;
alter table private.neural_media_longform add constraint neural_media_longform_storage_settled_bytes_check
  check(storage_settled_bytes between 0 and 753664);
alter table private.neural_media_chunk_attempts drop constraint neural_media_chunk_attempts_ordinal_check;
alter table private.neural_media_chunk_attempts add constraint neural_media_chunk_attempts_ordinal_check check(ordinal between 1 and 30);
alter table private.neural_media_chunk_attempts drop constraint neural_media_chunk_attempts_cpu_seconds_reserved_check;
alter table private.neural_media_chunk_attempts add constraint neural_media_chunk_attempts_cpu_seconds_reserved_check
  check(cpu_seconds_reserved in (180,440,660));
alter table private.neural_media_chunk_attempts drop constraint neural_media_chunk_attempts_wall_seconds_reserved_check;
alter table private.neural_media_chunk_attempts add constraint neural_media_chunk_attempts_wall_seconds_reserved_check
  check(wall_seconds_reserved in (100,230,330));
alter table private.neural_operation_readiness drop constraint neural_operation_readiness_operation_check;
alter table private.neural_operation_readiness add constraint neural_operation_readiness_operation_check
  check(operation in ('video_intervals_ctc_v1','pcm_stream_ctc_v2'));

-- A scoped source inventory, not a global widening of vision_sources. The
-- same immutable private object token is used by preview, dispatch and export.
create function private.streaming_pcm_sources(w uuid,a uuid)
returns setof jsonb language sql security definer set search_path='' as $$
  select jsonb_build_object('path',s.path,'title',s.title,'mime',o.metadata->>'mimetype',
    'size',(o.metadata->>'size')::integer,'object',o.id,'version',o.version,
    'token',encode(sha256(convert_to(jsonb_build_array(s.path,o.id,o.version,o.metadata->>'size',
      o.metadata->>'mimetype')::text,'UTF8')),'hex'))
  from private.media_slots s join storage.objects o on o.name=s.path and o.owner_id=a::text
    and o.bucket_id='thinkframe-media' and o.version is not null
  where s.workspace_id=w and s.actor_id=a and private.job_actor_allowed(w,a)
    and s.path ~ ('^'||w::text||'/'||a::text||'/[0-9a-f-]{36}[.](wav|aiff)$')
    and case when o.metadata->>'size' ~ '^[0-9]{2,8}$' then (o.metadata->>'size')::bigint else 0 end
      between 44 and 33554432
    and (split_part(s.path,'.',2),o.metadata->>'mimetype') in (('wav','audio/wav'),('aiff','audio/aiff'))
  order by s.created_at desc limit 20
$$;
revoke all on function private.streaming_pcm_sources(uuid,uuid) from public,anon,authenticated,service_role;
create function public.read_streaming_pcm_sources(p_workspace uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid();
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor) then
    raise exception 'Private PCM workspace membership required' using errcode='42501'; end if;
  return (select coalesce(jsonb_agg(source-array['path','version']),'[]'::jsonb)
    from private.streaming_pcm_sources(p_workspace,actor) source);
end $$;
revoke all on function public.read_streaming_pcm_sources(uuid) from public,anon,authenticated,service_role;
grant execute on function public.read_streaming_pcm_sources(uuid) to authenticated;

alter function private.graph_media_sources(uuid,uuid,jsonb,text,text) rename to graph_media_sources_before_streaming;
revoke all on function private.graph_media_sources_before_streaming(uuid,uuid,jsonb,text,text) from public,anon,authenticated,service_role;
create function private.graph_media_sources(p_workspace uuid,p_actor uuid,p_definition jsonb,p_source text,p_caption_source text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare source jsonb;
begin
  if p_definition->>'prompt' is distinct from 'captions-stream' then
    return private.graph_media_sources_before_streaming(p_workspace,p_actor,p_definition,p_source,p_caption_source); end if;
  if p_definition->>'action' is distinct from 'media'
    or p_definition->>'family' not in ('speech-caption-srt','speech-caption-vtt')
    or p_definition->'seed' is distinct from '0'::jsonb or p_caption_source is not null
    or coalesce(p_source,'') !~ '^[a-f0-9]{64}$' then
    raise exception 'Exact streaming PCM operation and source required' using errcode='42501'; end if;
  select value into source from private.streaming_pcm_sources(p_workspace,p_actor) value where value->>'token'=p_source;
  if not found then raise exception 'Private PCM source version unavailable' using errcode='42501'; end if;
  return jsonb_build_object('source',source,'caption_source',null);
end $$;
revoke all on function private.graph_media_sources(uuid,uuid,jsonb,text,text) from public,anon,authenticated,service_role;

create function private.streaming_caption_contract(p_route jsonb,p_source jsonb,p_sha text,p_manifest jsonb,
  p_seconds integer,p_delay integer,p_completion integer)
returns jsonb language plpgsql immutable set search_path='' as $$
declare child jsonb; field text; chunk jsonb; ordinal integer:=0; count integer;
  frames integer; rate integer; stride integer; maximum_frames integer; first_sample integer; last_sample integer; input_bytes integer;
begin
  child:=private.graph_media_execution_contract(p_route,'captions');
  if p_route->>'family' not in ('speech-caption-srt','speech-caption-vtt') or p_route->>'device' is distinct from 'cpu'
    or p_source->>'mime' not in ('audio/wav','audio/aiff') or coalesce(p_sha,'') !~ '^[a-f0-9]{64}$'
    or p_seconds is null or p_seconds not between 30 and 300 or p_delay is distinct from 0
    or p_completion is null or p_completion not between 60 and 3060
    or jsonb_typeof(p_manifest) is distinct from 'object' or octet_length(p_manifest::text)>16384
    or not(p_manifest ?& array['schema','source_sha256','source_bytes','container','sample_rate','channels','sample_width',
      'frame_count','data_offset','data_bytes','duration_ms','timeline_origin_sample','timeline_basis','chunk_limit_ms',
      'maximum_chunk_input_bytes','chunk_count','chunks'])
    or p_manifest-array['schema','source_sha256','source_bytes','container','sample_rate','channels','sample_width',
      'frame_count','data_offset','data_bytes','duration_ms','timeline_origin_sample','timeline_basis','chunk_limit_ms',
      'maximum_chunk_input_bytes','chunk_count','chunks']<>'{}'::jsonb
    or p_manifest->>'schema' is distinct from 'thinkframe.pcm-stream-manifest.v2'
    or p_manifest->>'source_sha256' is distinct from p_sha or p_manifest->'source_bytes' is distinct from p_source->'size'
    or p_manifest->>'container' is distinct from case p_source->>'mime' when 'audio/wav' then 'wav' else 'aiff' end
    or p_manifest->'timeline_origin_sample' is distinct from '0'::jsonb
    or p_manifest->>'timeline_basis' is distinct from 'source_pcm_sample_offsets'
    or p_manifest->'chunk_limit_ms' is distinct from '20000'::jsonb
    or p_manifest->'maximum_chunk_input_bytes' is distinct from '4194304'::jsonb then
    raise exception 'Independent finite streaming PCM contract required' using errcode='22023'; end if;
  foreach field in array array['source_bytes','sample_rate','channels','sample_width','frame_count','data_offset',
    'data_bytes','duration_ms','chunk_limit_ms','maximum_chunk_input_bytes','chunk_count'] loop
    if jsonb_typeof(p_manifest->field) is distinct from 'number' or coalesce(p_manifest->>field,'') !~ '^[0-9]{1,8}$' then
      raise exception 'PCM measurements must be exact bounded integers' using errcode='22023'; end if;
  end loop;
  frames:=(p_manifest->>'frame_count')::integer; rate:=(p_manifest->>'sample_rate')::integer;
  count:=(p_manifest->>'chunk_count')::integer;
  stride:=(p_manifest->>'channels')::integer*(p_manifest->>'sample_width')::integer;
  if rate not between 8000 and 48000 or (p_manifest->>'channels')::integer not in (1,2)
    or (p_manifest->>'sample_width')::integer not in (1,2,3,4)
    or (p_manifest->>'source_bytes')::integer not between 44 and 33554432 or count not between 2 and 30 then
    raise exception 'PCM profile exceeds the streaming envelope' using errcode='22023'; end if;
  maximum_frames:=least(20*rate,(4194304-44)/stride);
  if frames<=20*rate or frames>600*rate or (p_manifest->>'duration_ms')::integer<>frames::bigint*1000/rate
    or count<>(frames+maximum_frames-1)/maximum_frames or p_completion<count*100+60
    or (p_manifest->>'data_bytes')::integer<>frames*stride or (p_manifest->>'data_offset')::integer<20
    or (p_manifest->>'data_bytes')::integer+case when p_manifest->>'container'='wav' then 44 else 54 end
      >(p_manifest->>'source_bytes')::integer
    or (p_manifest->>'data_offset')::integer+(p_manifest->>'data_bytes')::integer>(p_manifest->>'source_bytes')::integer
    or jsonb_typeof(p_manifest->'chunks') is distinct from 'array' or jsonb_array_length(p_manifest->'chunks')<>count then
    raise exception 'Streaming sample continuity or completion window changed' using errcode='22023'; end if;
  for chunk in select value from jsonb_array_elements(p_manifest->'chunks') loop
    ordinal:=ordinal+1; first_sample:=(ordinal-1)*frames/count; last_sample:=ordinal*frames/count;
    input_bytes:=44+(last_sample-first_sample)*stride+(((last_sample-first_sample)*stride)%2);
    if jsonb_typeof(chunk) is distinct from 'object'
      or chunk-array['ordinal','start_sample','end_sample','input_bytes','input_sha256']<>'{}'::jsonb
      or not(chunk ?& array['ordinal','start_sample','end_sample','input_bytes','input_sha256'])
      or chunk->'ordinal' is distinct from to_jsonb(ordinal)
      or chunk->'start_sample' is distinct from to_jsonb(first_sample)
      or chunk->'end_sample' is distinct from to_jsonb(last_sample)
      or last_sample-first_sample>maximum_frames
      or chunk->'input_bytes' is distinct from to_jsonb(input_bytes) or input_bytes>4194304
      or jsonb_typeof(chunk->'input_sha256') is distinct from 'string'
      or coalesce(chunk->>'input_sha256','') !~ '^[a-f0-9]{64}$' then
      raise exception 'Immutable normalized PCM range changed' using errcode='22023'; end if;
  end loop;
  child:=jsonb_build_object('schema','thinkframe.neural-pcm-caption.v2','family',p_route->>'family',
    'operation','captions-pcm','memory_mib',p_route->'memory_mib','source_bytes',4194304,'caption_bytes',0,
    'output_bytes',16384,'output_mime',child->>'output_mime','wall_seconds',100,'cpu_seconds',180,
    'parameters',jsonb_build_object('audio_ms',20000,'words',512,'cues',128,'timing','ctc-word-offsets',
      'container','pcm-wav','generator_cpu_seconds',20,'speech_cpu_seconds',160,'speech_wall_seconds',80,'codec_delegation',false));
  return jsonb_build_object('schema','thinkframe.neural-pcm-streaming.v2','family',p_route->>'family',
    'operation','captions-stream','memory_mib',p_route->'memory_mib','source_bytes',p_manifest->'source_bytes',
    'caption_bytes',0,'output_bytes',262144,'output_mime',child->>'output_mime',
    'checkpoint_bytes',count*16384,'wall_seconds',count*100,'cpu_seconds',count*180,
    'request_seconds',p_seconds,'delay_seconds',p_delay,'completion_seconds',p_completion,
    'spool_bytes',p_manifest->'source_bytes','working_bytes',33554432,
    'chunk_attempt_limit',1,'job_attempt_limit',2,'aggregate_cues',2048,
    'required_operation_capability','pcm_stream_ctc_v2','manifest',p_manifest,'chunk_execution_contract',child);
end $$;
revoke all on function private.streaming_caption_contract(jsonb,jsonb,text,jsonb,integer,integer,integer)
  from public,anon,authenticated,service_role;

create or replace function private.video_operation_ready(p_workspace uuid,p_route jsonb,p_worker uuid default null,
  p_job uuid default null,p_fence bigint default null)
returns boolean language sql security definer set search_path='' as $$
  select exists(select 1 from private.neural_operation_readiness r
    where r.workspace_id=p_workspace and r.route=p_route and r.ready and r.operation='video_intervals_ctc_v1'
      and r.identity=encode(sha256(convert_to(p_route::text,'UTF8')),'hex')
      and (p_worker is null or r.worker_id=p_worker)
      and (p_job is null or (r.claimed_job=p_job and r.claimed_fence=p_fence))
      and (r.observed_at>clock_timestamp()-interval '45 seconds' or exists(
        select 1 from private.durable_jobs q where q.id=r.claimed_job and q.worker_id=r.worker_id
          and q.fence=r.claimed_fence and q.state='running' and q.lease_until>clock_timestamp()
          and q.deadline>clock_timestamp() and q.cancel_requested_at is null)))
$$;
revoke all on function private.video_operation_ready(uuid,jsonb,uuid,uuid,bigint) from public,anon,authenticated,service_role;

create function private.streaming_operation_ready(p_workspace uuid,p_route jsonb,p_worker uuid default null,
  p_job uuid default null,p_fence bigint default null)
returns boolean language sql security definer set search_path='' as $$
  select exists(select 1 from private.neural_operation_readiness r
    where r.workspace_id=p_workspace and r.route=p_route and r.ready and r.operation='pcm_stream_ctc_v2'
      and r.identity=encode(sha256(convert_to(p_route::text,'UTF8')),'hex')
      and (p_worker is null or r.worker_id=p_worker)
      and (p_job is null or (r.claimed_job=p_job and r.claimed_fence=p_fence))
      and (r.observed_at>clock_timestamp()-interval '45 seconds' or exists(
        select 1 from private.durable_jobs q where q.id=r.claimed_job and q.worker_id=r.worker_id
          and q.fence=r.claimed_fence and q.state='running' and q.lease_until>clock_timestamp()
          and q.deadline>clock_timestamp() and q.cancel_requested_at is null)))
$$;
revoke all on function private.streaming_operation_ready(uuid,jsonb,uuid,uuid,bigint) from public,anon,authenticated,service_role;

create or replace function public.read_neural_operation_capabilities(p_workspace uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); capacity jsonb; routes jsonb;
begin
  capacity:=public.compute_availability(p_workspace);
  if actor is null or capacity->>'actor_id' is distinct from actor::text
    or capacity->>'workspace_id' is distinct from p_workspace::text then
    raise exception 'Caller compute scope required' using errcode='42501'; end if;
  select coalesce(jsonb_agg(jsonb_build_object('route',l->'route','operation',case when l#>>'{route,family}'='video-understanding'
        then 'video_intervals_ctc_v1' else 'pcm_stream_ctc_v2' end,
      'ready',not(coalesce(capacity->'denied','[]'::jsonb) ? 'neural_media')
        and l->'policy_allowed'='true'::jsonb and case when l#>>'{route,family}'='video-understanding'
          then private.video_operation_ready(p_workspace,l->'route')
          else private.streaming_operation_ready(p_workspace,l->'route') end,
      'observed',l->'observed')),'[]'::jsonb) into routes
    from jsonb_array_elements(capacity->'listeners') l where l#>>'{route,family}' in ('video-understanding','speech-caption-srt','speech-caption-vtt');
  return jsonb_build_object('workspace_id',p_workspace,'actor_id',actor,'routes',routes);
end $$;
revoke all on function public.read_neural_operation_capabilities(uuid) from public,anon,authenticated,service_role;
grant execute on function public.read_neural_operation_capabilities(uuid) to authenticated;

create or replace function public.claim_neural_job(p_worker uuid,p_lease_seconds integer,p_routes jsonb,p_operations jsonb)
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
      or not(v ?& array['route','ready']) or v-array['route','ready','operation']<>'{}'::jsonb
      or jsonb_typeof(v->'ready') is distinct from 'boolean'
      or not exists(select 1 from jsonb_array_elements(p_routes) r where r=v->'route')
      or not coalesce((v#>>'{route,family}'='video-understanding' and coalesce(v->>'operation','video_intervals_ctc_v1')='video_intervals_ctc_v1')
        or (v#>>'{route,family}' in ('speech-caption-srt','speech-caption-vtt') and v->>'operation'='pcm_stream_ctc_v2'),false))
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
      values(p_worker,route_key,(advertised->>'workspace')::uuid,advertised,coalesce(item->>'operation','video_intervals_ctc_v1'),(item->>'ready')::boolean,clock_timestamp())
      on conflict(worker_id,identity) do update set ready=excluded.ready,operation=excluded.operation,observed_at=excluded.observed_at;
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
      and (n.prompt<>'captions-stream' or private.streaming_operation_ready(q.workspace_id,n.route,p_worker))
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


-- Expanded request recovery must still include the exact reviewed completion
-- window. Retention redacts private payloads but preserves this bounded fact.
alter function public.read_graph_media_authorization(uuid,uuid,text,text,uuid,text,jsonb,text,text,integer,integer)
  rename to read_graph_media_before_streaming;
alter function public.read_graph_media_before_streaming(uuid,uuid,text,text,uuid,text,jsonb,text,text,integer,integer) set schema private;
revoke all on function private.read_graph_media_before_streaming(uuid,uuid,text,text,uuid,text,jsonb,text,text,integer,integer)
  from public,anon,authenticated,service_role;
create function public.read_graph_media_authorization(p_workspace uuid,p_root uuid,p_graph_digest text,
  p_node text,p_request_id uuid,p_review_digest text,p_route jsonb,p_source text,p_caption_source text,
  p_seconds integer,p_delay integer)
returns jsonb language plpgsql security definer set search_path='' as $$
declare result jsonb; grant_row jsonb;
begin
  result:=private.read_graph_media_before_streaming(p_workspace,p_root,p_graph_digest,p_node,p_request_id,p_review_digest,
    p_route,p_source,p_caption_source,p_seconds,p_delay);
  grant_row:=private.graph_media_grant(p_root,p_node,p_request_id);
  if result is not null and grant_row->>'schema'='thinkframe.graph-media-streaming-authorization.v2' then
    raise exception 'Exact streaming completion window required' using errcode='23505'; end if;
  return result;
end $$;
create function public.read_graph_media_authorization(p_workspace uuid,p_root uuid,p_graph_digest text,
  p_node text,p_request_id uuid,p_review_digest text,p_route jsonb,p_source text,p_caption_source text,
  p_seconds integer,p_delay integer,p_completion_seconds integer)
returns jsonb language plpgsql security definer set search_path='' as $$
declare result jsonb; grant_row jsonb;
begin
  result:=private.read_graph_media_before_streaming(p_workspace,p_root,p_graph_digest,p_node,p_request_id,p_review_digest,
    p_route,p_source,p_caption_source,p_seconds,p_delay);
  if result is null then return null; end if;
  grant_row:=private.graph_media_grant(p_root,p_node,p_request_id);
  if grant_row->>'schema' is distinct from 'thinkframe.graph-media-streaming-authorization.v2'
    or p_completion_seconds is null or p_completion_seconds not between 60 and 3060
    or grant_row->'completion_seconds' is distinct from to_jsonb(p_completion_seconds) then
    raise exception 'Exact streaming completion window changed' using errcode='23505'; end if;
  return result;
end $$;
revoke all on function public.read_graph_media_authorization(uuid,uuid,text,text,uuid,text,jsonb,text,text,integer,integer),
  public.read_graph_media_authorization(uuid,uuid,text,text,uuid,text,jsonb,text,text,integer,integer,integer)
  from public,anon,authenticated,service_role;
grant execute on function public.read_graph_media_authorization(uuid,uuid,text,text,uuid,text,jsonb,text,text,integer,integer),
  public.read_graph_media_authorization(uuid,uuid,text,text,uuid,text,jsonb,text,text,integer,integer,integer) to authenticated;

alter function public.authorize_graph_media_operation(uuid,uuid,text,text,uuid,text,jsonb,boolean)
  rename to authorize_graph_media_before_streaming;
alter function public.authorize_graph_media_before_streaming(uuid,uuid,text,text,uuid,text,jsonb,boolean) set schema private;
revoke all on function private.authorize_graph_media_before_streaming(uuid,uuid,text,text,uuid,text,jsonb,boolean)
  from public,anon,authenticated,service_role;
create function public.authorize_graph_media_operation(p_workspace uuid,p_root uuid,p_graph_digest text,
  p_node text,p_request_id uuid,p_review_digest text,p_contract jsonb,p_consent boolean)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare actor uuid:=auth.uid(); tree private.route_roots%rowtype; graph jsonb; node jsonb; definition jsonb;
  selection jsonb:=p_contract->'selection'; execution jsonb; current_sources jsonb; sources jsonb; receipts jsonb;
  previous jsonb; fresh jsonb; grant_row jsonb; capacity jsonb; seconds integer; delay integer; completion integer;
begin
  if selection->>'prompt' is distinct from 'captions-stream' then
    return private.authorize_graph_media_before_streaming(p_workspace,p_root,p_graph_digest,p_node,p_request_id,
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
    or selection->'seed' is distinct from '0'::jsonb
    or jsonb_typeof(selection#>'{execution_contract,completion_seconds}') is distinct from 'number'
    or coalesce(selection#>>'{execution_contract,completion_seconds}','') !~ '^[0-9]{2,4}$' then
    raise exception 'Independent aggregate media consent required' using errcode='42501'; end if;
  seconds:=(p_contract->>'seconds')::integer; delay:=(p_contract->>'delay')::integer;
  completion:=(selection#>>'{execution_contract,completion_seconds}')::integer;
  select r.* into tree from private.route_roots r join private.durable_jobs j on j.id=r.root_id
    where r.root_id=p_root and j.workspace_id=p_workspace and j.actor_id=actor
      and r.graph_requested and r.graph_digest=p_graph_digest for update of r;
  if not found then raise exception 'Graph revision unavailable' using errcode='42501'; end if;
  perform pg_advisory_xact_lock(hashtextextended(p_request_id::text,0));
  previous:=private.graph_media_grant(p_root,p_node,p_request_id);
  if previous is not null then
    if previous->>'review_digest' is distinct from p_review_digest then
      raise exception 'Streaming PCM request identity was already reviewed' using errcode='23505'; end if;
    return public.read_graph_media_authorization(p_workspace,p_root,p_graph_digest,p_node,p_request_id,p_review_digest,
      selection->'route',selection->'source'->>'token',null,seconds,delay,completion);
  end if;
  if tree.stopped_at is not null or tree.expires_at<=clock_timestamp()+make_interval(secs=>completion)
    or private.graph_node_cancelled(p_root,p_node) then
    raise exception 'Graph authorization window unavailable' using errcode='42501'; end if;
  if exists(select 1 from jsonb_array_elements(tree.graph_authorizations) g where g->>'node'=p_node
      and g->>'revoked_at' is null and coalesce((g->>'expires_at')::timestamptz,tree.expires_at)>clock_timestamp())
    or exists(select 1 from private.route_roots r where r.graph_authorizations @>
      jsonb_build_array(jsonb_build_object('request_id',p_request_id)))
    or exists(select 1 from private.durable_jobs where id=p_request_id)
    or exists(select 1 from private.route_legs where root_id=p_root and graph_node=p_node) then
    raise exception 'Existing streaming PCM operation requires review or revocation' using errcode='23505'; end if;
  graph:=public.review_route_graph(p_workspace,p_root,false,null);
  select value into node from jsonb_array_elements(graph->'nodes') where value->>'id'=p_node;
  select value into definition from jsonb_array_elements(tree.graph_plan->'tasks') where value->>'id'=p_node;
  if graph->>'state' is distinct from 'bound' or node is null or definition is null
    or node->>'action' is distinct from 'media' or node->>'ready' is distinct from 'true' or node->>'job_id' is not null
    or definition->>'prompt' is distinct from 'captions-stream' or definition->'seed' is distinct from '0'::jsonb
    or selection->'route'->>'workspace' is distinct from p_workspace::text
    or selection->'route'->>'family' is distinct from definition->>'family' then
    raise exception 'Exact released streaming PCM graph node required' using errcode='42501'; end if;
  current_sources:=private.graph_media_sources(p_workspace,actor,definition,selection->'source'->>'token',null);
  execution:=private.streaming_caption_contract(selection->'route',current_sources->'source',
    selection->>'source_sha256',selection#>'{execution_contract,manifest}',seconds,delay,completion);
  if selection->'source' is distinct from current_sources->'source'
    or selection->'execution_contract' is distinct from execution then
    raise exception 'Streaming PCM source or aggregate execution contract changed' using errcode='23505'; end if;
  sources:=node->'dependency_sources';
  if jsonb_typeof(sources) is distinct from 'array' or jsonb_array_length(sources) not between 1 and 14
    or exists(select 1 from jsonb_array_elements(sources) s where
      private.route_source(p_workspace,actor,(s->>'id')::uuid)->>'digest' is distinct from s->>'digest') then
    raise exception 'Released dependency receipts changed' using errcode='42501'; end if;
  capacity:=public.compute_availability(p_workspace);
  if coalesce(capacity->'denied','[]'::jsonb) ? 'neural_media' or not exists(
    select 1 from jsonb_array_elements(capacity->'listeners') listener where listener->'route'=selection->'route' and listener->'policy_allowed'='true'::jsonb)
    or not private.streaming_operation_ready(p_workspace,selection->'route') then
    raise exception 'Registered caption deployment unavailable' using errcode='42501'; end if;
  fresh:=private.graph_media_review_contract(p_workspace,actor,p_root,p_graph_digest,p_request_id,node,selection,seconds,delay);
  if fresh is distinct from p_contract or private.graph_media_payload_digest(fresh) is distinct from p_review_digest then
    raise exception 'Exact streaming PCM review changed; renewed approval required' using errcode='23505'; end if;
  select jsonb_agg(s-'excerpt' order by ordinal) into receipts
    from jsonb_array_elements(sources) with ordinality ordered(s,ordinal);
  grant_row:=jsonb_build_object('schema','thinkframe.graph-media-streaming-authorization.v2','grant_id',gen_random_uuid(),
    'root_id',p_root,'request_id',p_request_id,'workspace_id',p_workspace,'actor_id',actor,
    'graph_digest',p_graph_digest,'node',p_node,'action','media',
    'definition_digest',encode(sha256(convert_to(definition::text,'UTF8')),'hex'),
    'review_digest',p_review_digest,'sources',receipts,'status',fresh->'status','selection',selection,
    'route_digest',private.graph_media_payload_digest(selection->'route'),
    'source_token',selection->'source'->>'token','caption_source_token',null,'seconds',seconds,'delay',delay,
    'completion_seconds',completion,'resource_reservation',private.longform_resource_reservation(execution),
    'approved_at',clock_timestamp(),'expires_at',tree.expires_at);
  grant_row:=grant_row||jsonb_build_object('grant_digest',private.graph_media_payload_digest(grant_row),'revoked_at',null);
  if jsonb_array_length(tree.graph_authorizations)>=256
    or octet_length((tree.graph_authorizations||jsonb_build_array(grant_row))::text)>524288 then
    raise exception 'Graph authorization history capacity' using errcode='22023'; end if;
  update private.route_roots set graph_authorizations=graph_authorizations||jsonb_build_array(grant_row)
    where root_id=p_root and graph_digest=p_graph_digest;
  return public.read_graph_media_authorization(p_workspace,p_root,p_graph_digest,p_node,p_request_id,p_review_digest,
    selection->'route',selection->'source'->>'token',null,seconds,delay,completion);
end
$body$;
revoke all on function public.authorize_graph_media_operation(uuid,uuid,text,text,uuid,text,jsonb,boolean)
  from public,anon,authenticated,service_role;
grant execute on function public.authorize_graph_media_operation(uuid,uuid,text,text,uuid,text,jsonb,boolean) to authenticated;


alter function private.graph_media_admission_blocker(uuid,jsonb,jsonb) rename to graph_media_blocker_before_streaming;
revoke all on function private.graph_media_blocker_before_streaming(uuid,jsonb,jsonb) from public,anon,authenticated,service_role;
create function private.graph_media_admission_blocker(p_root uuid,p_node jsonb,p_grant jsonb)
returns text language plpgsql security definer set search_path='' as $body$
declare tree private.route_roots%rowtype; workspace uuid; actor uuid; selection jsonb; definition jsonb;
  current_sources jsonb; execution jsonb; reservation jsonb; receipts jsonb; capacity jsonb; fresh jsonb;
  seconds integer; delay integer; completion integer;
begin
  if p_grant->>'schema' is distinct from 'thinkframe.graph-media-streaming-authorization.v2' then
    return private.graph_media_blocker_before_streaming(p_root,p_node,p_grant); end if;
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
  completion:=(p_grant->>'completion_seconds')::integer;
  select value into definition from jsonb_array_elements(tree.graph_plan->'tasks') where value->>'id'=p_node->>'id';
  if definition is null or definition->>'action' is distinct from 'media'
    or definition->>'prompt' is distinct from 'captions-stream' or selection->'prompt' is distinct from definition->'prompt'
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
    execution:=private.streaming_caption_contract(selection->'route',current_sources->'source',
      selection->>'source_sha256',selection#>'{execution_contract,manifest}',seconds,delay,completion);
  exception when sqlstate '42501' or sqlstate '22023' then return 'MEDIA_PRIVATE_SOURCE_OR_CONTRACT_CHANGED';
  end;
  if selection->'source' is distinct from current_sources->'source' or selection->'execution_contract' is distinct from execution
    or selection->'caption' is distinct from 'null'::jsonb or selection->'caption_sha256' is distinct from 'null'::jsonb then
    return 'MEDIA_PRIVATE_SOURCE_OR_CONTRACT_CHANGED'; end if;
  reservation:=private.longform_resource_reservation(execution);
  if p_grant->'resource_reservation' is distinct from reservation then return 'MEDIA_RESOURCE_CONTRACT_CHANGED'; end if;
  if tree.expires_at<=clock_timestamp()+make_interval(secs=>completion)
    or (p_grant->>'expires_at')::timestamptz<=clock_timestamp()+make_interval(secs=>completion) then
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
      where listener->'route'=selection->'route' and listener->'policy_allowed'='true'::jsonb) then return 'MEDIA_WORKER_UNAVAILABLE'; end if;
  if not private.streaming_operation_ready(workspace,selection->'route') then return 'MEDIA_WORKER_UNAVAILABLE'; end if;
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


-- The ordinary five-minute enqueue ceiling remains authoritative. Only the
-- exact current streaming grant allows its separately reviewed longer window.
create function private.streaming_enqueue_allowed(p_id uuid,p_workspace uuid,p_actor uuid,
  p_kind text,p_resource uuid,p_deadline timestamptz,p_attempts integer)
returns boolean language plpgsql security definer set search_path='' as $$
declare tree private.route_roots%rowtype; grant_row jsonb;
begin
  if auth.role() is distinct from 'service_role' or auth.uid() is distinct from p_actor
    or p_kind is distinct from 'neural_media' or p_resource is distinct from p_id or p_attempts is distinct from 2 then
    return false; end if;
  select r.* into tree from private.route_roots r join private.durable_jobs j on j.id=r.root_id
    where j.workspace_id=p_workspace and j.actor_id=p_actor and r.graph_requested and r.stopped_at is null
      and r.expires_at>=p_deadline and not r.graph_media_history_uncertain
      and r.graph_authorizations @> jsonb_build_array(jsonb_build_object('request_id',p_id)) for update of r;
  if not found then return false; end if;
  select value into grant_row from jsonb_array_elements(tree.graph_authorizations)
    where value->>'request_id'=p_id::text and value->>'schema'='thinkframe.graph-media-streaming-authorization.v2';
  return grant_row is not null and grant_row->>'actor_id'=p_actor::text and grant_row->>'workspace_id'=p_workspace::text
    and grant_row->>'graph_digest'=tree.graph_digest and grant_row->>'payload_erased_at' is null
    and p_deadline<=clock_timestamp()+make_interval(secs=>(grant_row->>'completion_seconds')::integer)
    and (grant_row->>'completion_seconds')::integer between 60 and 3060
    and (grant_row->>'expires_at')::timestamptz>=p_deadline
    and private.graph_authorization_current(tree.root_id,grant_row->>'node',grant_row->>'grant_digest',
      grant_row->>'definition_digest',p_workspace,p_actor);
end $$;
revoke all on function private.streaming_enqueue_allowed(uuid,uuid,uuid,text,uuid,timestamptz,integer)
  from public,anon,authenticated,service_role;

create or replace function private.enqueue_durable_job_impl(p_id uuid,p_workspace uuid,p_actor uuid,
  p_kind text,p_resource uuid,p_deadline timestamptz,p_max_attempts integer)
returns jsonb language plpgsql security definer set search_path=''
as $$
declare j private.durable_jobs%rowtype;
begin
  if p_id is null or p_workspace is null or p_actor is null or p_resource is null
    or p_kind is null or p_kind not in ('chat_response','comparison','agent_run','knowledge_ingest','team_run','workflow_run','local_chat','gemini_chat','local_speech','neural_media')
    or p_deadline is null or not isfinite(p_deadline)
    or p_max_attempts is null or p_max_attempts not between 1 and 5 then
    raise exception 'Invalid job' using errcode='22023';
  end if;
  if not private.job_actor_allowed(p_workspace,p_actor) then
    raise exception 'Forbidden' using errcode='42501';
  end if;
  select * into j from private.durable_jobs where id=p_id;
  if found then
    if (j.workspace_id,j.actor_id,j.kind,j.resource_id,j.deadline,j.max_attempts)
      is distinct from (p_workspace,p_actor,p_kind,p_resource,p_deadline,p_max_attempts) then
      raise exception 'Job idempotency conflict' using errcode='23505';
    end if;
    return private.job_projection(j);
  end if;
  if p_deadline<=clock_timestamp() or (p_deadline>clock_timestamp()+interval '5 minutes' and private.streaming_enqueue_allowed(
      p_id,p_workspace,p_actor,p_kind,p_resource,p_deadline,p_max_attempts) is not true) then
    raise exception 'Invalid deadline' using errcode='22023';
  end if;
  insert into private.durable_jobs(id,workspace_id,actor_id,kind,resource_id,deadline,max_attempts)
    values(p_id,p_workspace,p_actor,p_kind,p_resource,p_deadline,p_max_attempts)
    on conflict do nothing returning * into j;
  if found then
    perform private.record_job_event(j,'ENQUEUED');
  else
    select * into j from private.durable_jobs where id=p_id;
    if not found or (j.workspace_id,j.actor_id,j.kind,j.resource_id,j.deadline,j.max_attempts)
      is distinct from (p_workspace,p_actor,p_kind,p_resource,p_deadline,p_max_attempts) then
      raise exception 'Job idempotency conflict' using errcode='23505';
    end if;
  end if;
  return private.job_projection(j);
end;
$$;


revoke all on function private.enqueue_durable_job_impl(uuid,uuid,uuid,text,uuid,timestamptz,integer)
  from public,anon,authenticated,service_role;

alter function public.submit_reviewed_graph_operation(uuid,uuid,uuid,text,text,text,boolean,jsonb,jsonb,jsonb,text,text,integer,integer)
  rename to submit_reviewed_graph_before_streaming;
alter function public.submit_reviewed_graph_before_streaming(uuid,uuid,uuid,text,text,text,boolean,jsonb,jsonb,jsonb,text,text,integer,integer)
  set schema private;
revoke all on function private.submit_reviewed_graph_before_streaming(uuid,uuid,uuid,text,text,text,boolean,jsonb,jsonb,jsonb,text,text,integer,integer)
  from public,anon,authenticated,service_role;
create function public.submit_reviewed_graph_operation(p_workspace uuid,p_id uuid,p_root uuid,p_node text,
  p_graph_digest text,p_decision text,p_consent boolean,p_sources jsonb,p_status jsonb,p_route jsonb,
  p_source text,p_caption_source text,p_seconds integer,p_delay integer)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare actor uuid:=auth.uid(); grant_row jsonb; tree private.route_roots%rowtype; graph jsonb; node jsonb;
  reservation jsonb; execution jsonb; completion integer; reason text; reviewed jsonb; peers jsonb; leg private.route_legs%rowtype;
begin
  grant_row:=private.graph_media_grant(p_root,p_node,p_id);
  if grant_row->>'schema' is distinct from 'thinkframe.graph-media-streaming-authorization.v2' then
    return private.submit_reviewed_graph_before_streaming(p_workspace,p_id,p_root,p_node,p_graph_digest,p_decision,
      p_consent,p_sources,p_status,p_route,p_source,p_caption_source,p_seconds,p_delay); end if;
  if auth.role() is distinct from 'service_role' or actor is null or not private.job_actor_allowed(p_workspace,actor)
    or p_consent is distinct from true then
    raise exception 'Streaming PCM admission requires the existing internal controller' using errcode='42501'; end if;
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
    raise exception 'Streaming PCM admission binding changed' using errcode='42501'; end if;
  completion:=(grant_row->>'completion_seconds')::integer;
  select * into leg from private.route_legs where id=p_id;
  if found then
    if leg.root_id is distinct from p_root or leg.graph_node is distinct from p_node
      or not exists(select 1 from private.neural_media_longform where id=p_id and grant_digest=grant_row->>'grant_digest') then
      raise exception 'Streaming PCM admission identity conflict' using errcode='23505'; end if;
    return public.read_graph_media_authorization(p_workspace,p_root,p_graph_digest,p_node,p_id,p_decision,
      p_route,p_source,null,p_seconds,p_delay,completion);
  end if;
  if exists(select 1 from private.durable_jobs where id=p_id) then
    raise exception 'Existing attempt cannot be replaced' using errcode='23505'; end if;
  graph:=public.review_route_graph(p_workspace,p_root,false,null);
  select value into node from jsonb_array_elements(graph->'nodes') where value->>'id'=p_node;
  if node is null or node->'dependency_sources' is distinct from p_sources then
    raise exception 'Streaming PCM dependencies changed' using errcode='23505'; end if;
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
    least(clock_timestamp()+make_interval(secs=>completion),tree.expires_at),2);
  insert into private.neural_media(id,route,prompt,seed,source,caption_source)
    values(p_id,p_route,'captions-stream',0,grant_row#>'{selection,source}',null);
  update private.route_roots set revision=revision+1,graph_media_requests_reserved=graph_media_requests_reserved+1,
    graph_media_wall_seconds_reserved=graph_media_wall_seconds_reserved+(reservation->>'wall_seconds')::integer,
    graph_media_cpu_seconds_reserved=graph_media_cpu_seconds_reserved+(reservation->>'cpu_seconds')::integer,
    graph_media_storage_bytes_reserved=graph_media_storage_bytes_reserved+(reservation->>'storage_bytes')::integer
    where root_id=p_root and revision=tree.revision and revision<16 and graph_digest=p_graph_digest
      and stopped_at is null and expires_at>clock_timestamp()+make_interval(secs=>completion)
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
    'route',p_route,'source',p_source,'caption_source',null,'seconds',p_seconds,'delay',p_delay,
    'completion_seconds',completion);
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
    deadline=least(deadline,created_at+make_interval(secs=>completion),tree.expires_at)
    where id=p_id and state='queued' and attempt=0 and effect_started_at is null and cancel_requested_at is null;
  if not found then raise exception 'Streaming PCM attempt already started' using errcode='23505'; end if;
  return public.read_graph_media_authorization(p_workspace,p_root,p_graph_digest,p_node,p_id,p_decision,
    p_route,p_source,null,p_seconds,p_delay,completion);
end
$body$;
revoke all on function public.submit_reviewed_graph_operation(uuid,uuid,uuid,text,text,text,boolean,jsonb,jsonb,jsonb,text,text,integer,integer)
  from public,anon,authenticated,service_role;
grant execute on function public.submit_reviewed_graph_operation(uuid,uuid,uuid,text,text,text,boolean,jsonb,jsonb,jsonb,text,text,integer,integer)
  to authenticated,service_role;


alter function private.graph_media_dispatch_current(uuid,uuid,bigint) rename to graph_media_dispatch_before_streaming;
revoke all on function private.graph_media_dispatch_before_streaming(uuid,uuid,bigint) from public,anon,authenticated,service_role;
create function private.graph_media_dispatch_current(p_id uuid,p_worker uuid,p_fence bigint)
returns boolean language plpgsql security definer set search_path='' as $body$
declare job private.durable_jobs%rowtype; leg private.route_legs%rowtype; tree private.route_roots%rowtype;
  decision private.route_decisions%rowtype; media private.neural_media%rowtype; saved private.neural_media_longform%rowtype;
  grant_row jsonb; definition jsonb; selection jsonb; current_sources jsonb; execution jsonb; expected_review jsonb;
  membership text; rules jsonb;
begin
  select * into saved from private.neural_media_longform where id=p_id;
  if not found or saved.contract->>'schema' is distinct from 'thinkframe.neural-pcm-streaming.v2' then
    return private.graph_media_dispatch_before_streaming(p_id,p_worker,p_fence); end if;
  select * into job from private.durable_jobs where id=p_id and kind='neural_media' and state='running'
    and worker_id=p_worker and fence=p_fence and lease_until>clock_timestamp() and deadline>clock_timestamp()
    and cancel_requested_at is null and private.job_actor_allowed(workspace_id,actor_id);
  if not found or job.max_attempts<>2 or job.attempt not between 1 and 2
    or not private.entitlement_dispatch_allowed(p_id,p_worker,p_fence) then return false; end if;
  select * into leg from private.route_legs where id=p_id and graph_node is not null;
  select * into tree from private.route_roots where root_id=leg.root_id;
  select * into decision from private.route_decisions where id=p_id;
  grant_row:=private.graph_media_grant(leg.root_id,leg.graph_node,p_id);
  if tree.root_id is null or tree.graph_media_history_uncertain or leg.root_id is distinct from saved.root_id
    or grant_row->>'schema' is distinct from 'thinkframe.graph-media-streaming-authorization.v2'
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
  if not found or definition->>'action' is distinct from 'media' or definition->>'prompt' is distinct from 'captions-stream'
    or media.prompt is distinct from 'captions-stream' or media.seed<>0 or definition->'seed' is distinct from '0'::jsonb
    or media.route is distinct from selection->'route' or media.source is distinct from selection->'source'
    or media.caption_source is not null or selection->'caption' is distinct from 'null'::jsonb
    or selection->'execution_contract' is distinct from saved.contract
    or private.graph_media_payload_digest(saved.contract) is distinct from saved.contract_digest then return false; end if;
  expected_review:=jsonb_build_object('graph_digest',grant_row->>'graph_digest','node',leg.graph_node,
    'definition_digest',grant_row->>'definition_digest','sources',grant_row->'sources','status',grant_row->'status',
    'route',media.route,'source',grant_row->>'source_token','caption_source',null,
    'seconds',grant_row->'seconds','delay',grant_row->'delay','completion_seconds',grant_row->'completion_seconds');
  if decision.graph_operation_review is distinct from expected_review
    or leg.media_wall_seconds_reserved is distinct from (grant_row#>>'{resource_reservation,wall_seconds}')::integer
    or leg.media_cpu_seconds_reserved is distinct from (grant_row#>>'{resource_reservation,cpu_seconds}')::integer
    or leg.media_storage_bytes_reserved is distinct from (grant_row#>>'{resource_reservation,storage_bytes}')::integer
    or job.deadline>least(job.created_at+make_interval(secs=>(grant_row->>'completion_seconds')::integer),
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
    execution:=private.streaming_caption_contract(media.route,current_sources->'source',selection->>'source_sha256',
      saved.contract->'manifest',(grant_row->>'seconds')::integer,(grant_row->>'delay')::integer,
      (grant_row->>'completion_seconds')::integer);
  exception when sqlstate '42501' or sqlstate '22023' then return false;
  end;
  return private.streaming_operation_ready(job.workspace_id,media.route,p_worker,p_id,p_fence)
    and media.source is not distinct from current_sources->'source' and saved.contract is not distinct from execution
    and grant_row->'resource_reservation' is not distinct from private.longform_resource_reservation(execution);
end
$body$;
revoke all on function private.graph_media_dispatch_current(uuid,uuid,bigint) from public,anon,authenticated,service_role;


create or replace function private.neural_context_before_graph_review(p_id uuid,p_worker uuid,p_fence bigint)
returns jsonb language sql security definer set search_path='' as $$
  select jsonb_build_object('workspace_id',q.workspace_id,'actor_id',q.actor_id,'id',q.id,
    'route',n.route,'prompt',n.prompt,'seed',n.seed,'source',n.source,'caption_source',n.caption_source)
  from private.durable_jobs q join private.neural_media n on n.id=q.id
  where q.id=p_id and q.worker_id=p_worker and q.fence=p_fence and q.state='running' and q.kind='neural_media'
    and q.lease_until>clock_timestamp() and q.deadline>clock_timestamp() and q.cancel_requested_at is null
    and (n.source is null or (n.prompt='captions-stream' and exists(
      select 1 from private.streaming_pcm_sources(q.workspace_id,q.actor_id) x where x=n.source))
      or (n.prompt<>'captions-stream' and exists(select 1 from private.vision_sources(q.workspace_id,q.actor_id) x where x=n.source)))
    and (n.caption_source is null or exists(select from private.vision_sources(q.workspace_id,q.actor_id) x
      where x=n.caption_source))
    and n.expires_at>clock_timestamp() and private.job_actor_allowed(q.workspace_id,q.actor_id) for update of q
$$;

revoke all on function private.neural_context_before_graph_review(uuid,uuid,bigint) from public,anon,authenticated,service_role;

create function private.neural_streaming_context(p_id uuid,p_worker uuid,p_fence bigint,p_grant_digest text)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare context jsonb; saved private.neural_media_longform%rowtype;
begin
  if auth.role() is distinct from 'service_role' then raise exception 'Service role required' using errcode='42501'; end if;
  context:=public.neural_context(p_id,p_worker,p_fence);
  select * into saved from private.neural_media_longform where id=p_id;
  if context is null or not found or saved.contract->>'schema' is distinct from 'thinkframe.neural-pcm-streaming.v2'
    or p_grant_digest is distinct from saved.grant_digest
    or context#>>'{graph_media_authorization,grant_digest}' is distinct from p_grant_digest
    or context#>'{graph_media_authorization,execution_contract}' is distinct from saved.contract then
    raise exception 'Streaming PCM worker authorization or fence changed' using errcode='42501'; end if;
  return context||jsonb_build_object('contract_digest',saved.contract_digest);
end
$body$;
revoke all on function private.neural_streaming_context(uuid,uuid,bigint,text) from public,anon,authenticated,service_role;

create function public.read_neural_streaming_checkpoint(p_id uuid,p_worker uuid,p_fence bigint,
  p_grant_digest text,p_ordinal integer default null)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare context jsonb; manifest jsonb; chunk jsonb; parts jsonb:='[]'::jsonb; attempts jsonb;
  completed private.neural_media_chunk_attempts%rowtype; selected jsonb;
begin
  context:=private.neural_streaming_context(p_id,p_worker,p_fence,p_grant_digest);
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
  return jsonb_build_object('schema','thinkframe.neural-streaming-checkpoint.v2','workspace_id',context->'workspace_id',
    'actor_id',context->'actor_id','id',p_id,'grant_digest',p_grant_digest,'contract_digest',context->>'contract_digest',
    'parts',parts,'selected',selected);
end
$body$;
revoke all on function public.read_neural_streaming_checkpoint(uuid,uuid,bigint,text,integer) from public,anon,authenticated,service_role;
grant execute on function public.read_neural_streaming_checkpoint(uuid,uuid,bigint,text,integer) to service_role;

create function public.begin_neural_streaming_chunk(p_id uuid,p_worker uuid,p_fence bigint,
  p_grant_digest text,p_ordinal integer,p_input_sha256 text)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare context jsonb; chunk jsonb; contract jsonb; prior private.neural_media_chunk_attempts%rowtype; next_attempt integer;
begin
  context:=private.neural_streaming_context(p_id,p_worker,p_fence,p_grant_digest);
  contract:=context#>'{graph_media_authorization,execution_contract}';
  chunk:=context#>'{graph_media_authorization,execution_contract,manifest,chunks}'->(p_ordinal-1);
  if p_ordinal is null or chunk is null or chunk->'ordinal' is distinct from to_jsonb(p_ordinal)
    or chunk->>'input_sha256' is distinct from p_input_sha256 then
    raise exception 'Exact chunk source digest required' using errcode='42501'; end if;
  select * into prior from private.neural_media_chunk_attempts where job_id=p_id and ordinal=p_ordinal
    order by attempt desc limit 1 for update;
  if prior.state='published' then return private.longform_attempt_view(prior)||jsonb_build_object('ordinal',p_ordinal); end if;
  -- An existing invocation is never dispatched again, even on the same fence.
  if prior.id is not null then return jsonb_build_object('ordinal',p_ordinal,'state','exhausted'); end if;
  if not private.entitlement_dispatch_allowed(p_id,p_worker,p_fence) then
    raise exception 'Workspace streaming PCM chunk entitlement unavailable' using errcode='42501'; end if;
  if not exists(select 1 from private.durable_jobs where id=p_id
      and deadline>=clock_timestamp()+interval '100 seconds') then
    raise exception 'Streaming range completion window unavailable' using errcode='42501'; end if;
  next_attempt:=coalesce(prior.attempt,0)+1;
  if next_attempt>1 then return jsonb_build_object('ordinal',p_ordinal,'state','exhausted'); end if;
  if prior.state='started' then
    update private.neural_media_chunk_attempts set state='interrupted',finished_at=clock_timestamp()
      where id=prior.id and state='started';
  end if;
  update private.neural_media_longform set wall_seconds_admitted=wall_seconds_admitted+100,
    cpu_seconds_admitted=cpu_seconds_admitted+180 where id=p_id
    and wall_seconds_admitted+100<=(contract->>'wall_seconds')::integer
    and cpu_seconds_admitted+180<=(contract->>'cpu_seconds')::integer;
  if not found then raise exception 'Streaming PCM aggregate processing ceiling exhausted' using errcode='42501'; end if;
  insert into private.neural_media_chunk_attempts(job_id,ordinal,attempt,fence,worker_id,input_sha256,wall_seconds_reserved,cpu_seconds_reserved)
    values(p_id,p_ordinal,next_attempt,p_fence,p_worker,p_input_sha256,100,180) returning * into prior;
  return private.longform_attempt_view(prior)||jsonb_build_object('ordinal',p_ordinal);
end
$body$;
revoke all on function public.begin_neural_streaming_chunk(uuid,uuid,bigint,text,integer,text) from public,anon,authenticated,service_role;
grant execute on function public.begin_neural_streaming_chunk(uuid,uuid,bigint,text,integer,text) to service_role;

create function public.publish_neural_streaming_chunk(p_id uuid,p_worker uuid,p_fence bigint,p_grant_digest text,
  p_attempt uuid,p_ordinal integer,p_input_sha256 text,p_bytes text,p_sha256 text,p_elapsed_ms integer)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare context jsonb; chunk jsonb; media bytea; document jsonb; saved private.neural_media_chunk_attempts%rowtype;
  rate integer; duration_ms integer; format text; root uuid;
begin
  context:=private.neural_streaming_context(p_id,p_worker,p_fence,p_grant_digest);
  chunk:=context#>'{graph_media_authorization,execution_contract,manifest,chunks}'->(p_ordinal-1);
  rate:=(context#>>'{graph_media_authorization,execution_contract,manifest,sample_rate}')::integer;
  if p_ordinal is null or chunk is null or chunk->'ordinal' is distinct from to_jsonb(p_ordinal)
    or chunk->>'input_sha256' is distinct from p_input_sha256 or p_bytes is null or length(p_bytes)>21848
    or coalesce(p_sha256,'') !~ '^[a-f0-9]{64}$' or p_elapsed_ms is null or p_elapsed_ms not between 0 and 100000 then
    raise exception 'Invalid streaming PCM chunk publication' using errcode='22023'; end if;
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
revoke all on function public.publish_neural_streaming_chunk(uuid,uuid,bigint,text,uuid,integer,text,text,text,integer)
  from public,anon,authenticated,service_role;
grant execute on function public.publish_neural_streaming_chunk(uuid,uuid,bigint,text,uuid,integer,text,text,text,integer) to service_role;

create function public.interrupt_neural_streaming_chunk(p_id uuid,p_worker uuid,p_fence bigint,p_grant_digest text,
  p_attempt uuid,p_elapsed_ms integer)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare context jsonb; saved private.neural_media_chunk_attempts%rowtype;
begin
  context:=private.neural_streaming_context(p_id,p_worker,p_fence,p_grant_digest);
  if p_elapsed_ms is not null and p_elapsed_ms not between 0 and 100000 then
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
revoke all on function public.interrupt_neural_streaming_chunk(uuid,uuid,bigint,text,uuid,integer)
  from public,anon,authenticated,service_role;
grant execute on function public.interrupt_neural_streaming_chunk(uuid,uuid,bigint,text,uuid,integer) to service_role;

create function public.read_neural_streaming_progress(p_workspace uuid,p_id uuid,p_chunk integer default null)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare actor uuid:=auth.uid(); job private.durable_jobs%rowtype; media private.neural_media%rowtype;
  saved private.neural_media_longform%rowtype; leg private.route_legs%rowtype; decision private.route_decisions%rowtype;
  manifest jsonb; chunk jsonb; attempts jsonb; chunks jsonb:='[]'::jsonb; selected jsonb;
  completed integer:=0; current_source boolean; state text; chunk_index integer;
  latest private.neural_media_chunk_attempts%rowtype; receipt private.neural_media_chunk_attempts%rowtype;
begin
  if actor is null or p_workspace is null or p_id is null
    or not private.job_actor_allowed(p_workspace,actor)
    or p_chunk is not null and p_chunk not between 1 and 30 then
    raise exception 'Forbidden streaming PCM progress request' using errcode='42501'; end if;
  select * into job from private.durable_jobs where id=p_id and workspace_id=p_workspace
    and actor_id=actor and kind='neural_media' for share;
  if not found then raise exception 'Private streaming PCM job unavailable' using errcode='42501'; end if;
  select * into media from private.neural_media where id=p_id and expires_at>clock_timestamp() for share;
  if not found or media.prompt<>'captions-stream' or media.source is null then
    raise exception 'Private streaming PCM source unavailable' using errcode='42501'; end if;
  select * into saved from private.neural_media_longform where id=p_id;
  select * into leg from private.route_legs where id=p_id and root_id=saved.root_id;
  select * into decision from private.route_decisions where id=p_id;
  if saved.id is null or saved.contract->>'schema' is distinct from 'thinkframe.neural-pcm-streaming.v2' or leg.id is null or leg.graph_node is null or decision.id is null
    or decision.graph_authorization_digest is distinct from saved.grant_digest
    or decision.graph_operation_review->>'graph_digest' is null then
    raise exception 'Streaming PCM graph receipt unavailable' using errcode='42501'; end if;
  manifest:=saved.contract->'manifest';
  current_source:=exists(select 1 from private.streaming_pcm_sources(p_workspace,actor) source where source=media.source);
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
    elsif jsonb_array_length(attempts)=1 then state:='exhausted';
    elsif latest.id is not null then state:='interrupted';
    else state:='pending'; end if;
    chunks:=chunks||jsonb_build_array(jsonb_build_object('ordinal',chunk_index,
      'start_sample',chunk->'start_sample','end_sample',chunk->'end_sample','input_sha256',chunk->'input_sha256',
      'input_bytes',chunk->'input_bytes',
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
  return jsonb_build_object('schema','thinkframe.streaming-captions.v2','workspace_id',p_workspace,'actor_id',actor,'job_id',p_id,
    'root_id',saved.root_id,'grant_digest',saved.grant_digest,'graph_node',leg.graph_node,'graph_digest',decision.graph_operation_review->>'graph_digest',
    'source_token',media.source->>'token','source_sha256',manifest->>'source_sha256','source_current',current_source,
    'state',job.state,'origin','generated','timing','ctc_source_sample_offsets',
    'source_bytes',manifest->'source_bytes','channels',manifest->'channels','sample_width',manifest->'sample_width',
    'completion_seconds',saved.contract->'completion_seconds','deadline',job.deadline,
    'sample_rate',manifest->'sample_rate','frame_count',manifest->'frame_count','duration_ms',manifest->'duration_ms',
    'chunk_count',manifest->'chunk_count','completed_count',completed,'expires_at',media.expires_at,
    'chunks',chunks,'selected',selected,'export',null);
end
$body$;
revoke all on function public.read_neural_streaming_progress(uuid,uuid,integer) from public,anon,authenticated,service_role;
grant execute on function public.read_neural_streaming_progress(uuid,uuid,integer) to authenticated;


create function private.enforce_neural_chunk_profile() returns trigger
language plpgsql security definer set search_path='' as $$
declare profile jsonb; selected jsonb; attempts integer; wall integer; cpu integer;
begin
  select contract into strict profile from private.neural_media_longform where id=new.job_id;
  selected:=profile#>'{manifest,chunks}'->(new.ordinal-1);
  case profile->>'schema'
    when 'thinkframe.neural-longform-execution.v1' then attempts:=2; wall:=230; cpu:=440;
    when 'thinkframe.neural-video-intervals.v1' then attempts:=1; wall:=330; cpu:=660;
    when 'thinkframe.neural-pcm-streaming.v2' then attempts:=1; wall:=100; cpu:=180;
    else raise exception 'Unknown immutable media execution profile' using errcode='42501';
  end case;
  if selected is null or selected->'ordinal' is distinct from to_jsonb(new.ordinal)
    or selected->>'input_sha256' is distinct from new.input_sha256 or new.attempt>attempts
    or new.wall_seconds_reserved<>wall or new.cpu_seconds_reserved<>cpu
    or new.state<>'started' or new.artifact is not null or new.process_released_at is not null
    or not exists(select 1 from private.durable_jobs j where j.id=new.job_id and j.kind='neural_media'
      and j.worker_id=new.worker_id and j.fence=new.fence and j.state='running'
      and j.lease_until>clock_timestamp() and j.deadline>clock_timestamp() and j.cancel_requested_at is null) then
    raise exception 'Media attempt exceeds its immutable operation profile' using errcode='42501'; end if;
  return new;
end $$;
revoke all on function private.enforce_neural_chunk_profile() from public,anon,authenticated,service_role;
create trigger neural_chunk_profile before insert on private.neural_media_chunk_attempts
  for each row execute function private.enforce_neural_chunk_profile();

create or replace function private.neural_jobs_before_exact_graph_media(p_workspace uuid,p_action text,p_id uuid,p_route jsonb,
  p_prompt text,p_seed integer,p_consent boolean,p_source text,p_caption_source text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare src jsonb; captions jsonb; actor uuid:=auth.uid(); j private.durable_jobs%rowtype;
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor)
    or p_action is null or p_action not in ('submit','list','read','erase','cancel')
    or (p_id is null)<>(p_action='list') or p_consent is distinct from (p_action in ('submit','erase')) then
    raise exception 'Forbidden' using errcode='42501'; end if;
  if p_action='submit' then
    if p_route->>'family' in ('blip-vqa','stable-edit','image-filter','audio-filter','video-frame','video-clip','video-understanding','speech-caption-srt','speech-caption-vtt') then
      select x into src from private.vision_sources(p_workspace,actor) x where x->>'token'=p_source;
      if not found then raise exception 'Unavailable source' using errcode='42501'; end if;
      if (case p_route->>'family'
        when 'speech-caption-srt' then src->>'mime' in ('audio/wav','audio/mpeg','audio/aiff','audio/flac','audio/ogg','audio/mp4','video/mp4','video/quicktime','video/webm','video/x-matroska')
        when 'speech-caption-vtt' then src->>'mime' in ('audio/wav','audio/mpeg','audio/aiff','audio/flac','audio/ogg','audio/mp4','video/mp4','video/quicktime','video/webm','video/x-matroska')
        when 'video-understanding' then src->>'mime' in ('video/mp4','video/quicktime','video/webm','video/x-matroska')
        when 'blip-vqa' then src->>'mime' in ('image/png','image/jpeg','image/webp','image/bmp','video/mp4','video/quicktime','video/webm','video/x-matroska')
        when 'stable-edit' then src->>'mime' in ('image/png','image/jpeg','image/webp','image/bmp')
        when 'image-filter' then src->>'mime' in ('image/png','image/jpeg','image/webp','image/bmp')
        when 'audio-filter' then src->>'mime' in ('audio/wav','audio/mpeg','audio/aiff','audio/flac','audio/ogg','audio/mp4','video/mp4','video/quicktime','video/webm','video/x-matroska')
        when 'video-frame' then src->>'mime' in ('video/mp4','video/quicktime','video/webm','video/x-matroska')
        when 'video-clip' then src->>'mime' in ('video/mp4','video/quicktime','video/webm','video/x-matroska')
        else false end) is distinct from true then
        raise exception 'Unsupported source format' using errcode='22023';
      end if;
    elsif p_source is not null then raise exception 'Unexpected source' using errcode='22023'; end if;

    if p_route->>'family'='video-understanding' then
      if p_caption_source is not null then
        select x into captions from private.vision_sources(p_workspace,actor) x
          where x->>'token'=p_caption_source and x->>'mime' in ('text/vtt','application/x-subrip');
        if not found then raise exception 'Unavailable caption source' using errcode='42501'; end if;
      end if;
    elsif p_caption_source is not null then
      raise exception 'Unexpected caption source' using errcode='22023';
    end if;

    if jsonb_typeof(p_route) is distinct from 'object'
      or p_route->>'workspace' is distinct from p_workspace::text
      or coalesce(p_route->>'family','') not in
        ('vits','musicgen','stable-diffusion','text-to-video','blip-vqa','stable-edit','image-filter',
         'audio-filter','video-frame','video-clip','video-understanding','speech-caption-srt','speech-caption-vtt')
      or coalesce(p_route->>'digest','') !~ '^[a-f0-9]{64}$'
      or coalesce(p_route->>'device','') !~ '^(cpu|GPU-[a-f0-9-]{36})$'
      or (p_route-array['workspace','family','digest','device','model','revision','memory_mib',
          'speech_model','speech_revision','speech_digest','speech_device'])<>'{}'::jsonb
      or coalesce(p_route->>'model','') !~ '^[A-Za-z0-9][A-Za-z0-9._/-]{0,95}$'
      or coalesce(p_route->>'revision','') !~ '^[A-Za-z0-9._-]{1,80}$'
      or (p_route->>'family'='video-understanding' and (
          coalesce(p_route->>'speech_model','') !~ '^[A-Za-z0-9][A-Za-z0-9._/-]{0,95}$'
          or coalesce(p_route->>'speech_revision','') !~ '^[A-Za-z0-9._-]{1,80}$'
          or coalesce(p_route->>'speech_digest','') !~ '^[a-f0-9]{64}$'
          or p_route->>'speech_device' is distinct from 'cpu'))
      or (p_route->>'family'<>'video-understanding' and (
          p_route->>'speech_model' is not null or p_route->>'speech_revision' is not null
          or p_route->>'speech_digest' is not null or p_route->>'speech_device' is not null)) then
      raise exception 'Invalid deployment' using errcode='22023'; end if;

    if p_route->>'family' in ('speech-caption-srt','speech-caption-vtt') and (
      p_route->>'device' is distinct from 'cpu' or p_route->>'model'='thinkframe-codec'
      or p_prompt is distinct from 'captions' or p_seed is distinct from 0) then
      raise exception 'Invalid caption deployment or operation' using errcode='22023'; end if;
    if p_route->>'family'='audio-filter' and (
      p_prompt not in ('mono-16khz','normalize','fade-in','denoise','speech-enhance','trim-silence','clip-0-3s','extract-soundtrack')
      or p_seed is distinct from 0
      or (p_prompt='extract-soundtrack') is distinct from (src->>'mime' like 'video/%')) then
      raise exception 'Invalid audio operation' using errcode='22023'; end if;
    perform pg_advisory_xact_lock(hashtextextended(p_id::text,0));
    perform pg_advisory_xact_lock(hashtextextended(p_workspace::text,36));
    select * into j from private.durable_jobs where id=p_id;
    if found then
      if (j.actor_id,j.workspace_id,j.kind) is distinct from (actor,p_workspace,'neural_media')
        or not exists(select from private.neural_media where id=p_id and route=p_route
          and source is not distinct from src and caption_source is not distinct from captions
          and seed=p_seed and prompt=p_prompt and expires_at>clock_timestamp()) then
        raise exception 'Job conflict' using errcode='23505'; end if;
    else
      if (select count(*) from private.durable_jobs where workspace_id=p_workspace and kind='neural_media'
          and actor_id=actor and created_at>clock_timestamp()-interval '24 hours')>=20
        or exists(select from private.durable_jobs where workspace_id=p_workspace and actor_id=actor
          and kind='neural_media' and state in ('queued','running'))
        or (select count(*) from private.durable_jobs where workspace_id=p_workspace
          and kind='neural_media' and state in ('queued','running'))>=4 then
        raise exception 'Capacity reached' using errcode='22023'; end if;
      perform private.enqueue_durable_job_impl(p_id,p_workspace,actor,'neural_media',p_id,
        clock_timestamp()+interval '5 minutes',2);
      insert into private.neural_media(id,route,prompt,seed,source,caption_source)
        values(p_id,p_route,p_prompt,p_seed,src,captions);
    end if;
  elsif p_action<>'list' then
    select q.* into j from private.durable_jobs q join private.neural_media n on n.id=q.id
      where q.id=p_id and q.kind='neural_media' and q.actor_id=actor and q.workspace_id=p_workspace
        and n.expires_at>clock_timestamp() for update of q;
    if not found then raise exception 'Unavailable' using errcode='42501'; end if;
    if p_action='cancel' then perform private.cancel_durable_job_impl(p_id,p_workspace);
    elsif p_action='erase' then
      if j.state in ('queued','running') then raise exception 'Cancel first' using errcode='23505'; end if;
      delete from private.neural_media where id=p_id;
      update private.durable_jobs set result=null where id=p_id;
    end if;
  end if;
  return (select coalesce(jsonb_agg(jsonb_build_object('workspace_id',p_workspace,'actor_id',actor,
      'id',q.id,'state',q.state,'attempt',q.attempt,'route',n.route,'seed',n.seed,'expires_at',n.expires_at,
      'error',q.error_code,'receipt',case when q.result is null then null else
        q.result||jsonb_build_object('source_token',n.source->>'token','source_sha256',n.source_sha256,
          'caption_source_token',n.caption_source->>'token','caption_sha256',n.caption_sha256,
          'operation',case when n.route->>'model'='thinkframe-codec' then n.prompt else n.route->>'family' end) end,
      'data',case when p_action='read' and q.state='succeeded'
        then replace(encode(n.artifact,'base64'),E'\n','') end) order by q.created_at desc),'[]'::jsonb)
    from private.neural_media n join private.durable_jobs q on q.id=n.id
    where q.workspace_id=p_workspace and q.actor_id=actor and q.kind='neural_media' and n.expires_at>clock_timestamp()
      and (n.source is null or q.state<>'succeeded'
        or (n.prompt='captions-stream' and exists(select 1 from private.streaming_pcm_sources(p_workspace,actor) x where x=n.source))
        or (n.prompt<>'captions-stream' and exists(select 1 from private.vision_sources(p_workspace,actor) x where x=n.source)))
      and (n.caption_source is null or q.state<>'succeeded' or exists(
        select from private.vision_sources(p_workspace,actor) x where x=n.caption_source))
      and (p_action not in ('read','submit') or q.id=p_id));
end $$;


revoke all on function private.neural_jobs_before_exact_graph_media(uuid,text,uuid,jsonb,text,integer,boolean,text,text)
  from public,anon,authenticated,service_role;

alter function private.neural_jobs_impl(uuid,text,uuid,jsonb,text,integer,boolean,text,text)
  rename to neural_jobs_before_streaming_projection;
revoke all on function private.neural_jobs_before_streaming_projection(uuid,text,uuid,jsonb,text,integer,boolean,text,text)
  from public,anon,authenticated,service_role;
create function private.neural_jobs_impl(p_workspace uuid,p_action text,p_id uuid,p_route jsonb,
  p_prompt text,p_seed integer,p_consent boolean,p_source text,p_caption_source text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare result jsonb;
begin
  if p_action='submit' and p_prompt='captions-stream' then
    raise exception 'Independent exact aggregate graph authorization required' using errcode='42501'; end if;
  result:=private.neural_jobs_before_streaming_projection(p_workspace,p_action,p_id,p_route,p_prompt,p_seed,p_consent,p_source,p_caption_source);
  return (select coalesce(jsonb_agg(item||jsonb_build_object(
    'longform',exists(select 1 from private.neural_media_longform f where f.id=(item->>'id')::uuid
      and f.contract->>'schema'='thinkframe.neural-longform-execution.v1'),
    'streaming_captions',exists(select 1 from private.neural_media_longform f where f.id=(item->>'id')::uuid
      and f.contract->>'schema'='thinkframe.neural-pcm-streaming.v2'),
    'video_intervals',exists(select 1 from private.neural_media_longform f where f.id=(item->>'id')::uuid
      and f.contract->>'schema'='thinkframe.neural-video-intervals.v1')) order by ordinal),'[]'::jsonb)
    from jsonb_array_elements(result) with ordinality ordered(item,ordinal));
end $$;
revoke all on function private.neural_jobs_impl(uuid,text,uuid,jsonb,text,integer,boolean,text,text)
  from public,anon,authenticated,service_role;


-- Caption limits are derived only from the retained, immutable parent job.
-- Existing tracks remain v1; client-selected limits are never accepted.
create function private.caption_limits(p_job uuid) returns jsonb
language plpgsql stable security definer set search_path='' as $$
declare media private.neural_media%rowtype; saved private.neural_media_longform%rowtype;
begin
  select * into strict media from private.neural_media where id=p_job;
  if media.prompt<>'captions-stream' then
    return jsonb_build_object('version',1,'max_cues',128,'max_bytes',16384,'duration_ms',120000); end if;
  select * into saved from private.neural_media_longform where id=p_job;
  if not found or media.route->>'family' not in ('speech-caption-srt','speech-caption-vtt')
    or saved.contract->>'schema' is distinct from 'thinkframe.neural-pcm-streaming.v2'
    or saved.contract_digest is distinct from private.graph_media_payload_digest(saved.contract) then
    raise exception 'Immutable streaming caption profile unavailable' using errcode='42501'; end if;
  return jsonb_build_object('version',2,'max_cues',2048,'max_bytes',262144,
    'duration_ms',saved.contract#>'{manifest,duration_ms}');
end $$;
revoke all on function private.caption_limits(uuid) from public,anon,authenticated,service_role;

create function private.caption_limits_valid(p_limits jsonb) returns boolean
language sql immutable set search_path='' as $$
  select jsonb_typeof(p_limits)='object'
    and p_limits ?& array['version','max_cues','max_bytes','duration_ms']
    and p_limits-array['version','max_cues','max_bytes','duration_ms']='{}'::jsonb
    and jsonb_typeof(p_limits->'duration_ms')='number'
    and coalesce(p_limits->>'duration_ms','') ~ '^[0-9]{1,6}$'
    and ((p_limits->'version'='1'::jsonb and p_limits->'max_cues'='128'::jsonb
      and p_limits->'max_bytes'='16384'::jsonb and (p_limits->>'duration_ms')::integer between 1 and 120000)
      or (p_limits->'version'='2'::jsonb and p_limits->'max_cues'='2048'::jsonb
        and p_limits->'max_bytes'='262144'::jsonb and (p_limits->>'duration_ms')::integer between 20000 and 600000))
$$;
revoke all on function private.caption_limits_valid(jsonb) from public,anon,authenticated,service_role;

create function private.caption_bytes(p_cues jsonb,p_format text,p_language text,p_origin text,p_limits jsonb)
returns bytea language plpgsql immutable set search_path='' as $$
declare
  cue jsonb; ordinal integer:=0; previous_end integer:=0; first_ms integer; last_ms integer;
  lines text[]:='{}'; result bytea; separator text; first_stamp text; last_stamp text;
begin
  if private.caption_limits_valid(p_limits) is distinct from true or p_format is null or p_format not in ('srt','vtt') or p_origin is null
    or p_origin not in ('generated','user_edited')
    or (p_language is not null and p_language !~ '^[A-Za-z]{2,8}(-[A-Za-z0-9]{1,8}){0,3}$')
    or jsonb_typeof(p_cues) is distinct from 'array'
    or jsonb_array_length(p_cues) not between 1 and (p_limits->>'max_cues')::integer
    or octet_length(p_cues::text)>1048576 then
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
    if first_ms<previous_end or first_ms>=last_ms or last_ms>(p_limits->>'duration_ms')::integer then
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
  if octet_length(result)>(p_limits->>'max_bytes')::integer then
    raise exception 'Caption artifact limit' using errcode='22023'; end if;
  return result;
end $$;

-- Parse only this platform's original, receipt-verified generated format. The
-- immutable times originate here, never in a caller's proposed edit payload.
create function private.generated_caption_document(p_artifact bytea,p_format text,p_limits jsonb)
returns jsonb language plpgsql immutable set search_path='' as $$
declare
  document text; blocks text[]; lines text[]; stamps text[]; block_index integer:=1;
  item integer; ordinal integer:=0; first_ms integer; last_ms integer; time_line text;
  cue_text text; language text; cues jsonb:='[]'::jsonb; time_pattern text;
begin
  if private.caption_limits_valid(p_limits) is distinct from true
    or p_artifact is null or octet_length(p_artifact) not between 44 and (p_limits->>'max_bytes')::integer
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
  if cardinality(blocks)-block_index+1 not between 1 and (p_limits->>'max_cues')::integer then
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
  if p_artifact is distinct from private.caption_bytes(cues,p_format,language,'generated',p_limits) then
    raise exception 'Noncanonical generated captions' using errcode='22023'; end if;
  return jsonb_build_object('cues',cues,'language',language);
end $$;

revoke all on function private.caption_bytes(jsonb,text,text,text,jsonb),
  private.generated_caption_document(bytea,text,jsonb) from public,anon,authenticated,service_role;


alter table private.neural_caption_revisions drop constraint neural_caption_revisions_cues_check;
alter table private.neural_caption_revisions add constraint neural_caption_revisions_cues_check
  check(jsonb_typeof(cues)='array' and jsonb_array_length(cues) between 1 and 2048 and octet_length(cues::text)<=1048576);
alter table private.neural_caption_revisions drop constraint neural_caption_revisions_artifact_check;
alter table private.neural_caption_revisions add constraint neural_caption_revisions_artifact_check
  check(octet_length(artifact) between 44 and 262144);
create function private.caption_revision_profile_guard() returns trigger
language plpgsql security definer set search_path='' as $$
declare limits jsonb;
begin
  limits:=private.caption_limits(new.job_id);
  if new.artifact is null or new.cues is null or new.artifact is distinct from
      private.caption_bytes(new.cues,new.format,new.language,new.origin,limits)
    or encode(sha256(new.artifact),'hex') is distinct from new.sha256 then
    raise exception 'Caption revision exceeds its immutable parent profile' using errcode='42501'; end if;
  return new;
end $$;
revoke all on function private.caption_revision_profile_guard() from public,anon,authenticated,service_role;
create trigger caption_revision_profile_guard before insert on private.neural_caption_revisions
  for each row execute function private.caption_revision_profile_guard();

create or replace function private.reconcile_longform_media_hold(p_id uuid) returns void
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
    and octet_length(media.artifact) between 44 and (saved.contract->>'output_bytes')::integer then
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


alter function public.publish_neural(uuid,uuid,bigint,jsonb,text,text,text,text,jsonb)
  rename to publish_neural_before_streaming;
alter function public.publish_neural_before_streaming(uuid,uuid,bigint,jsonb,text,text,text,text,jsonb) set schema private;
revoke all on function private.publish_neural_before_streaming(uuid,uuid,bigint,jsonb,text,text,text,text,jsonb)
  from public,anon,authenticated,service_role;
create function public.publish_neural(p_id uuid,p_worker uuid,p_fence bigint,p_route jsonb,
  p_bytes text,p_sha text,p_input text,p_caption_input text,p_execution_contract jsonb)
returns text language plpgsql security definer set search_path='' as $body$
declare root uuid; context jsonb; authorization jsonb; manifest jsonb; chunk jsonb;
  receipt private.neural_media_chunk_attempts%rowtype; document jsonb; cue jsonb; cues jsonb:='[]'::jsonb;
  format text; language text; mixed_language boolean:=false; first_language boolean:=true;
  offset_ms integer; span_ms integer; cue_index integer:=0; rate integer; content bytea; result text;
begin
  if not exists(select 1 from private.neural_media_longform where id=p_id
      and contract->>'schema'='thinkframe.neural-pcm-streaming.v2') then
    return private.publish_neural_before_streaming(p_id,p_worker,p_fence,p_route,p_bytes,p_sha,p_input,p_caption_input,p_execution_contract);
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
    or p_execution_contract->>'schema' is distinct from 'thinkframe.neural-pcm-streaming.v2'
    or p_bytes is null or length(p_bytes)>349528 or coalesce(p_sha,'') !~ '^[a-f0-9]{64}$' then
    raise exception 'Exact streaming PCM publication contract required' using errcode='42501'; end if;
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
      if cue_index>2048 or (cue->>'end_ms')::integer>span_ms then
        raise exception 'Bounded aggregation cannot discard or extend source evidence' using errcode='22023'; end if;
      cues:=cues||jsonb_build_array(jsonb_build_object('ordinal',cue_index,
        'start_ms',(cue->>'start_ms')::integer+offset_ms,'end_ms',(cue->>'end_ms')::integer+offset_ms,
        'text',cue->>'text'));
    end loop;
  end loop;
  if mixed_language then language:=null; end if;
  content:=private.caption_bytes(cues,format,language,'generated',private.caption_limits(p_id));
  if content is distinct from decode(p_bytes,'base64') or encode(sha256(content),'hex') is distinct from p_sha then
    raise exception 'Final captions differ from their immutable source checkpoints' using errcode='23505'; end if;
  perform 1 from storage.objects o where o.bucket_id='thinkframe-media'
    and o.id=(context#>>'{source,object}')::uuid and o.version=context#>>'{source,version}'
    and o.name=context#>>'{source,path}' and o.owner_id=context->>'actor_id' for share;
  if not found then return 'LOST'; end if;
  -- Reuse the same durable terminal receipt and private artifact publication.
  -- No caller can reach this branch through the legacy eight-argument RPC.
  result:=private.finish_durable_job_impl(p_id,p_worker,p_fence,'succeeded',
    jsonb_build_object('bytes',octet_length(content),'sha256',p_sha,
      'mime',case format when 'srt' then 'application/x-subrip' else 'text/vtt' end,
      'model_digest',p_route->>'digest','seed',context->'seed','revision',p_route->>'revision','device',p_route->>'device'),null);
  if result='SUCCEEDED' then
    update private.neural_media set artifact=content,source_sha256=p_input,caption_sha256=null
      where id=p_id and artifact is null and source=context->'source' and caption_source is null;
    if not found then raise exception 'Streaming caption publication conflict' using errcode='23505'; end if;
  end if;
  if result='SUCCEEDED' then
    perform private.reconcile_longform_media_hold(p_id);
    if not exists(select 1 from private.route_legs where id=p_id and root_id=root
      and media_reservation_state='published' and media_receipt_sha256=p_sha
      and media_output_bytes=octet_length(content) and media_settlement_fence=p_fence
      and media_storage_erased_at is null) then
      raise exception 'Streaming PCM final receipt settlement conflict' using errcode='23505'; end if;
  end if;
  return result;
end
$body$;
revoke all on function public.publish_neural(uuid,uuid,bigint,jsonb,text,text,text,text,jsonb) from public,anon,authenticated,service_role;
grant execute on function public.publish_neural(uuid,uuid,bigint,jsonb,text,text,text,text,jsonb) to service_role;


create or replace function private.caption_generation_receipt(p_workspace uuid,p_actor uuid,p_job uuid,p_source jsonb,p_source_sha text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare job private.durable_jobs%rowtype; media private.neural_media%rowtype; document jsonb; format text;
  digest text; generation jsonb;
begin
  select * into job from private.durable_jobs where id=p_job and workspace_id=p_workspace and actor_id=p_actor
    and kind='neural_media' and state='succeeded' for share;
  if not found then raise exception 'Independently completed caption receipt unavailable' using errcode='42501'; end if;
  select * into media from private.neural_media where id=p_job and expires_at>clock_timestamp()
    and route->>'family' in ('speech-caption-srt','speech-caption-vtt') for share;
  if not found or media.artifact is null or media.source is distinct from p_source
    or media.source_sha256 is distinct from p_source_sha or coalesce(p_source_sha,'') !~ '^[a-f0-9]{64}$'
    or media.route->>'workspace' is distinct from p_workspace::text or media.seed<>0
    or media.prompt not in ('captions','captions-long','captions-stream') then
    raise exception 'Exact independently generated source track required' using errcode='42501'; end if;
  digest:=encode(sha256(media.artifact),'hex');
  format:=case media.route->>'family' when 'speech-caption-srt' then 'srt' else 'vtt' end;
  if job.result->>'sha256' is distinct from digest
    or job.result->>'bytes' is distinct from octet_length(media.artifact)::text
    or job.result->>'mime' is distinct from case format when 'srt' then 'application/x-subrip' else 'text/vtt' end
    or job.result->>'model_digest' is distinct from media.route->>'digest'
    or job.result->>'revision' is distinct from media.route->>'revision'
    or job.result->>'device' is distinct from media.route->>'device'
    or job.result->>'seed' is distinct from media.seed::text then
    raise exception 'Generated caption receipt integrity failed' using errcode='42501'; end if;
  if not ((media.prompt='captions-stream' and exists(select 1 from private.streaming_pcm_sources(p_workspace,p_actor) source where source=p_source))
    or (media.prompt<>'captions-stream' and exists(select 1 from private.vision_sources(p_workspace,p_actor) source where source=p_source))) then
    raise exception 'Private generation source revoked' using errcode='42501'; end if;
  perform 1 from storage.objects o where o.bucket_id='thinkframe-media'
    and o.id=(p_source->>'object')::uuid and o.version=p_source->>'version'
    and o.name=p_source->>'path' and o.owner_id=p_actor::text for share;
  if not found then raise exception 'Private generation source version changed' using errcode='42501'; end if;
  document:=private.generated_caption_document(media.artifact,format,private.caption_limits(p_job));
  generation:=jsonb_build_object('job_id',p_job,'source_object',p_source->'object','source_version',p_source->'version',
    'source_token',p_source->'token','source_sha256',p_source_sha,'sha256',digest,
    'receipt_digest',private.graph_media_payload_digest(jsonb_build_object('job_id',p_job,'fence',job.fence,
      'receipt',job.result,'source',media.source,'source_sha256',media.source_sha256,'route',media.route,'prompt',media.prompt,'seed',media.seed)),
    'model',media.route->'model','model_revision',media.route->'revision','model_digest',media.route->'digest',
    'device',media.route->'device','format',format,'bytes',octet_length(media.artifact),
    'language',document->'language','created_at',job.finished_at,'expires_at',media.expires_at);
  return jsonb_build_object('generation',generation,'cues',document->'cues',
    'data',replace(encode(media.artifact,'base64'),E'\n',''));
end $$;

revoke all on function private.caption_generation_receipt(uuid,uuid,uuid,jsonb,text) from public,anon,authenticated,service_role;

create or replace function private.caption_revisions_impl(p_workspace uuid,p_job uuid,p_action text,
  p_revision integer,p_payload jsonb,p_consent boolean)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  actor uuid:=auth.uid(); job private.durable_jobs%rowtype; media private.neural_media%rowtype;
  head private.neural_caption_heads%rowtype; saved private.neural_caption_revisions%rowtype;
  current_version integer:=0; latest integer:=0; requested integer; original_format text; original_sha text;
  head_sha text; document jsonb; summary jsonb; history jsonb; selected jsonb; source_current boolean;
  original_language text; edit jsonb; base_cue jsonb; cues jsonb:='[]'::jsonb; ordinal integer:=0;
  content bytea; format text; language text; expected integer; limits jsonb;
  timing_revision integer:=0; generation jsonb; base_document jsonb; generation_receipt jsonb;
begin
  if actor is null or p_workspace is null or p_job is null
    or not private.job_actor_allowed(p_workspace,actor)
    or p_action is null or p_action not in ('history','read','append','erase')
    or p_consent is distinct from (p_action in ('append','erase'))
    or (p_revision is not null and (p_action<>'read' or p_revision not between 0 and 64))
    or (p_action in ('history','read') and p_payload is not null) then
    raise exception 'Forbidden caption operation' using errcode='42501'; end if;
  perform pg_advisory_xact_lock(hashtextextended('caption-revisions:'||p_job::text,0));
  select * into job from private.durable_jobs where id=p_job and workspace_id=p_workspace
    and actor_id=actor and kind='neural_media' and state='succeeded' for share;
  if not found then raise exception 'Unavailable captions' using errcode='42501'; end if;
  select * into media from private.neural_media where id=p_job and expires_at>clock_timestamp()
    and route->>'family' in ('speech-caption-srt','speech-caption-vtt') for share;
  if not found or media.artifact is null or media.source is null
    or coalesce(media.source_sha256,'') !~ '^[0-9a-f]{64}$'
    or coalesce(media.source->>'token','') !~ '^[0-9a-f]{64}$' then
    raise exception 'Unavailable captions' using errcode='42501'; end if;
  limits:=private.caption_limits(p_job);
  original_format:=case media.route->>'family' when 'speech-caption-srt' then 'srt' else 'vtt' end;
  original_sha:=encode(sha256(media.artifact),'hex');
  if job.result->>'sha256' is distinct from original_sha
    or job.result->>'bytes' is distinct from octet_length(media.artifact)::text
    or job.result->>'mime' is distinct from case original_format when 'srt' then 'application/x-subrip' else 'text/vtt' end
    or job.result->>'model_digest' is distinct from media.route->>'digest'
    or job.result->>'revision' is distinct from media.route->>'revision'
    or job.result->>'device' is distinct from media.route->>'device'
    or job.result->>'seed' is distinct from media.seed::text
    or media.route->>'workspace' is distinct from p_workspace::text then
    raise exception 'Invalid generated receipt' using errcode='42501'; end if;
  source_current:=(media.prompt='captions-stream' and exists(select 1 from private.streaming_pcm_sources(p_workspace,actor) x where x=media.source))
    or (media.prompt<>'captions-stream' and exists(select 1 from private.vision_sources(p_workspace,actor) x where x=media.source));
  if source_current then
    perform 1 from storage.objects o where o.bucket_id='thinkframe-media'
      and o.id=(media.source->>'object')::uuid and o.version=media.source->>'version'
      and o.name=media.source->>'path' and o.owner_id=actor::text for share;
    source_current:=found;
  end if;
  -- Metadata-only history provides the current erase fence after source
  -- revocation. Neither history nor erasure can release revoked cue bytes.
  if not source_current and p_action in ('read','append') then
    raise exception 'Caption source unavailable' using errcode='42501'; end if;
  perform private.erase_caption_generation_payloads(p_job);
  document:=private.generated_caption_document(media.artifact,original_format,limits);
  base_document:=document;
  original_language:=document->>'language';
  select * into head from private.neural_caption_heads where job_id=p_job for update;
  if found then current_version:=head.version; latest:=head.head_revision; end if;
  head_sha:=original_sha;
  if latest>0 then
    select * into saved from private.neural_caption_revisions where job_id=p_job and revision=latest;
    if not found or (saved.actor_id,saved.workspace_id,saved.generated_sha256,saved.source_token,saved.source_sha256)
      is distinct from (actor,p_workspace,original_sha,media.source->>'token',media.source_sha256) then
      raise exception 'Invalid caption history binding' using errcode='42501'; end if;
    head_sha:=saved.sha256; timing_revision:=saved.timing_revision; generation:=saved.generation;
    if p_action='append' then
      if saved.erased_at is not null then raise exception 'Current generated timing track was erased' using errcode='42501'; end if;
      if saved.generation_job_id is not null then
        generation_receipt:=private.caption_generation_receipt(p_workspace,actor,saved.generation_job_id,media.source,media.source_sha256);
        if generation_receipt->'generation' is distinct from saved.generation then
          raise exception 'Generated timing receipt changed' using errcode='23505'; end if;
      end if;
      base_document:=jsonb_build_object('cues',saved.cues);
    end if;
  end if;

  if p_action in ('append','erase') then
    if jsonb_typeof(p_payload) is distinct from 'object' or octet_length(p_payload::text)>case when limits->'version'='2'::jsonb then 1048576 else 131072 end
      or not (p_payload ?& array['expected_version','expected_sha256'])
      or jsonb_typeof(p_payload->'expected_version') is distinct from 'number'
      or coalesce(p_payload->>'expected_version','') !~ '^(0|[1-9][0-9]?)$'
      or jsonb_typeof(p_payload->'expected_sha256') is distinct from 'string'
      or coalesce(p_payload->>'expected_sha256','') !~ '^[0-9a-f]{64}$' then
      raise exception 'Invalid caption change binding' using errcode='22023'; end if;
    expected:=(p_payload->>'expected_version')::integer;
    if expected<>current_version or p_payload->>'expected_sha256' is distinct from head_sha then
      raise exception 'Caption history changed' using errcode='23505'; end if;
  end if;
  if p_action='append' then
    -- Keep version 64 available for a final explicit erasure at the edit limit.
    if current_version>=63 then raise exception 'Caption revision limit' using errcode='22023'; end if;
    if coalesce(p_payload->'expected_timing_revision','0'::jsonb) is distinct from to_jsonb(timing_revision)
      or (p_payload ? 'expected_timing_revision' and (jsonb_typeof(p_payload->'expected_timing_revision') is distinct from 'number'
        or coalesce(p_payload->>'expected_timing_revision','') !~ '^(0|[1-9][0-9]?)$'))
      or (p_payload-array['expected_version','expected_sha256','expected_timing_revision','format','language','edits','data','sha256'])<>'{}'::jsonb
      or not (p_payload ?& array['format','language','edits','data','sha256'])
      or jsonb_typeof(p_payload->'format') is distinct from 'string'
      or coalesce(p_payload->>'format','') not in ('srt','vtt')
      or jsonb_typeof(p_payload->'language') not in ('null','string')
      or ((p_payload->>'language') is not null and (p_payload->>'language') !~ '^[A-Za-z]{2,8}(-[A-Za-z0-9]{1,8}){0,3}$')
      or jsonb_typeof(p_payload->'edits') is distinct from 'array'
      or jsonb_array_length(p_payload->'edits')<>jsonb_array_length(base_document->'cues')
      or jsonb_typeof(p_payload->'data') is distinct from 'string'
      or length(p_payload->>'data')>((limits->>'max_bytes')::integer+2)/3*4
      or jsonb_typeof(p_payload->'sha256') is distinct from 'string'
      or coalesce(p_payload->>'sha256','') !~ '^[0-9a-f]{64}$' then
      raise exception 'Invalid caption edit' using errcode='22023'; end if;
    for edit in select value from jsonb_array_elements(p_payload->'edits') loop
      ordinal:=ordinal+1;
      if jsonb_typeof(edit) is distinct from 'object' or (edit-array['ordinal','text'])<>'{}'::jsonb
        or not (edit ?& array['ordinal','text'])
        or jsonb_typeof(edit->'ordinal') is distinct from 'number'
        or edit->>'ordinal' is distinct from ordinal::text
        or jsonb_typeof(edit->'text') is distinct from 'string'
        or private.caption_text_allowed(edit->>'text') is distinct from true then
        raise exception 'Invalid caption text edit' using errcode='22023'; end if;
      base_cue:=base_document->'cues'->(ordinal-1);
      cues:=cues||jsonb_build_array(jsonb_set(base_cue,'{text}',edit->'text',false));
    end loop;
    format:=p_payload->>'format'; language:=p_payload->>'language';
    content:=private.caption_bytes(cues,format,language,'user_edited',limits);
    if replace(encode(content,'base64'),E'\n','') is distinct from p_payload->>'data'
      or encode(sha256(content),'hex') is distinct from p_payload->>'sha256' then
      raise exception 'Caption artifact differs from reviewed text and fixed timing' using errcode='22023'; end if;
    insert into private.neural_caption_revisions(job_id,revision,previous_revision,previous_sha256,
      generated_sha256,source_token,source_sha256,workspace_id,actor_id,format,language,cues,artifact,sha256,
      origin,timing_revision,generation_job_id,generation)
    values(p_job,current_version+1,latest,head_sha,original_sha,media.source->>'token',media.source_sha256,
      p_workspace,actor,format,language,cues,content,encode(sha256(content),'hex'),
      'user_edited',timing_revision,(generation->>'job_id')::uuid,generation);
    current_version:=current_version+1; latest:=current_version; head_sha:=encode(sha256(content),'hex');
    insert into private.neural_caption_heads(job_id,version,head_revision)
      values(p_job,current_version,latest) on conflict(job_id) do update
      set version=excluded.version,head_revision=excluded.head_revision,updated_at=clock_timestamp();
  elsif p_action='erase' then
    if (p_payload-array['expected_version','expected_sha256'])<>'{}'::jsonb then
      raise exception 'Unexpected erasure content' using errcode='22023'; end if;
    if latest>0 then
      delete from private.neural_caption_revisions where job_id=p_job;
      current_version:=current_version+1; latest:=0; head_sha:=original_sha;
      update private.neural_caption_heads h set version=current_version,
        head_revision=0,erased_at=clock_timestamp(),updated_at=clock_timestamp() where h.job_id=p_job;
    end if;
  end if;

  summary:=jsonb_build_object('revision',0,'sha256',original_sha,
    'mime',case original_format when 'srt' then 'application/x-subrip' else 'text/vtt' end,
    'bytes',octet_length(media.artifact),'origin','generated','language',original_language,
    'language_origin',case when original_language is null then 'unspecified' else 'model_reported' end,
    'created_at',job.finished_at,'timing_revision',0,'generation',null,'available',true,'erased_at',null);
  history:=jsonb_build_array(summary)||(select coalesce(jsonb_agg(private.caption_revision_summary(r)
    order by r.revision),'[]'::jsonb) from private.neural_caption_revisions r where r.job_id=p_job);
  if p_action<>'history' and source_current then
    requested:=case when p_action='read' then coalesce(p_revision,latest) else latest end;
    if requested=0 then
      selected:=summary||jsonb_build_object('cues',document->'cues',
        'data',replace(encode(media.artifact,'base64'),E'\n',''));
    else
      select * into saved from private.neural_caption_revisions where job_id=p_job and revision=requested;
      if not found or saved.erased_at is not null then
        raise exception 'Caption revision unavailable or erased' using errcode='42501'; end if;
      if saved.generation_job_id is not null then
        generation_receipt:=private.caption_generation_receipt(p_workspace,actor,saved.generation_job_id,media.source,media.source_sha256);
        if generation_receipt->'generation' is distinct from saved.generation then
          raise exception 'Generated revision receipt changed' using errcode='23505'; end if;
      end if;
      select value into selected from jsonb_array_elements(history) where (value->>'revision')::integer=requested;
      selected:=selected||jsonb_build_object('cues',saved.cues,
        'data',replace(encode(saved.artifact,'base64'),E'\n',''));
    end if;
  end if;
  if media.expires_at<=clock_timestamp() or not private.job_actor_allowed(p_workspace,actor) then
    raise exception 'Caption access expired' using errcode='42501'; end if;
  return jsonb_build_object('limits',limits,'workspace_id',p_workspace,'actor_id',actor,'job_id',p_job,
    'source_token',media.source->>'token','source_sha256',media.source_sha256,
    'generated_sha256',original_sha,'expires_at',least(media.expires_at,
      coalesce((selected#>>'{generation,expires_at}')::timestamptz,media.expires_at)),'version',current_version,
    'head_revision',latest,'head_sha256',head_sha,'history',history,'selected',selected);
end $$;

revoke all on function private.caption_revisions_impl(uuid,uuid,text,integer,jsonb,boolean) from public,anon,authenticated,service_role;

create or replace function public.caption_regeneration_candidates(p_workspace uuid,p_job uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); snapshot jsonb; parent private.neural_media%rowtype;
  candidate record; receipt jsonb; candidates jsonb:='[]'::jsonb;
begin
  snapshot:=private.caption_revisions_impl(p_workspace,p_job,'read',0,null,false);
  select * into strict parent from private.neural_media where id=p_job;
  for candidate in select n.id from private.neural_media n join private.durable_jobs q on q.id=n.id
    where q.workspace_id=p_workspace and q.actor_id=actor and q.kind='neural_media' and q.state='succeeded'
      and n.id<>p_job and n.expires_at>clock_timestamp() and n.artifact is not null
      and n.route->>'family' in ('speech-caption-srt','speech-caption-vtt')
      and n.source=parent.source and n.source_sha256=parent.source_sha256
    order by q.finished_at desc,q.id limit 20 loop
    begin
      receipt:=private.caption_generation_receipt(p_workspace,actor,candidate.id,parent.source,parent.source_sha256);
      perform private.caption_bytes(receipt->'cues',receipt#>>'{generation,format}',
        receipt#>>'{generation,language}','generated',snapshot->'limits');
      candidates:=candidates||jsonb_build_array(receipt->'generation');
    exception when sqlstate '42501' or sqlstate '22023' then
      -- An expired, revoked or corrupt candidate cannot suppress other valid
      -- independently completed tracks or manufacture a replacement result.
      continue;
    end;
  end loop;
  return jsonb_build_object('workspace_id',p_workspace,'actor_id',actor,'job_id',p_job,
    'source_object',parent.source->'object','source_version',parent.source->'version',
    'source_token',parent.source->'token','source_sha256',parent.source_sha256,
    'generated_sha256',snapshot->'generated_sha256','version',snapshot->'version',
    'head_revision',snapshot->'head_revision','head_sha256',snapshot->'head_sha256',
    'expires_at',parent.expires_at,'limits',snapshot->'limits','candidates',candidates);
end $$;

create or replace function private.review_caption_generation(p_workspace uuid,p_job uuid,p_candidate uuid,p_request_id uuid,
  p_expected_version integer,p_expected_sha256 text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); snapshot jsonb; parent private.neural_media%rowtype;
  candidate jsonb; contract jsonb; deadline timestamptz;
begin
  if p_candidate is null or p_candidate=p_job or p_request_id is null or p_request_id in (p_job,p_candidate)
    or p_expected_version is null or p_expected_version not between 0 and 62
    or coalesce(p_expected_sha256,'') !~ '^[a-f0-9]{64}$' then
    raise exception 'Exact parent and independent generated receipt review required' using errcode='22023'; end if;
  snapshot:=private.caption_revisions_impl(p_workspace,p_job,'read',0,null,false);
  if snapshot->'version' is distinct from to_jsonb(p_expected_version)
    or snapshot->>'head_sha256' is distinct from p_expected_sha256 then
    raise exception 'Caption head changed; review the new revision' using errcode='23505'; end if;
  if not private.workspace_feature_allowed(p_workspace,'media') then
    raise exception 'Workspace media revision entitlement unavailable' using errcode='42501'; end if;
  select * into strict parent from private.neural_media where id=p_job;
  candidate:=private.caption_generation_receipt(p_workspace,actor,p_candidate,parent.source,parent.source_sha256);
  perform private.caption_bytes(candidate->'cues',candidate#>>'{generation,format}',
    candidate#>>'{generation,language}','generated',snapshot->'limits');
  deadline:=least(parent.expires_at,(candidate#>>'{generation,expires_at}')::timestamptz);
  if deadline<=clock_timestamp() then raise exception 'Caption generation review expired' using errcode='42501'; end if;
  contract:=jsonb_build_object('schema','thinkframe.caption-regeneration-review.v1','workspace_id',p_workspace,
    'actor_id',actor,'job_id',p_job,'request_id',p_request_id,'expected_version',p_expected_version,
    'expected_head_revision',snapshot->'head_revision','expected_sha256',p_expected_sha256,
    'generated_sha256',snapshot->'generated_sha256','expires_at',deadline,'candidate',candidate->'generation');
  if snapshot#>'{limits,version}'='2'::jsonb then
    contract:=contract||jsonb_build_object('schema','thinkframe.caption-regeneration-review.v2','limits',snapshot->'limits');
  end if;
  return jsonb_build_object('contract',contract,'cues',candidate->'cues','data',candidate->'data',
    'decision_digest',private.graph_media_payload_digest(contract));
end $$;

create or replace function public.review_caption_regeneration(p_workspace uuid,p_job uuid,p_candidate uuid,p_request_id uuid,
  p_expected_version integer,p_expected_sha256 text)
returns jsonb language plpgsql security definer set search_path='' as $$
begin
  return private.review_caption_generation(p_workspace,p_job,p_candidate,p_request_id,p_expected_version,p_expected_sha256);
end $$;

create or replace function private.caption_adoption_view(p_workspace uuid,p_job uuid,p_receipt jsonb) returns jsonb
language plpgsql security definer set search_path='' as $$
declare snapshot jsonb; available boolean; actor uuid:=auth.uid();
begin
  snapshot:=private.caption_revisions_impl(p_workspace,p_job,'history',null,null,false);
  begin
    snapshot:=private.caption_revisions_impl(p_workspace,p_job,'read',null,null,false);
  exception when sqlstate '42501' then
    -- Accepted adoption is historical. An erased current track or revoked
    -- private source may still expose metadata, never reconstructed cue bytes.
    null;
  end;
  select exists(select 1 from jsonb_array_elements(snapshot->'history') entry
    where entry->'revision'=p_receipt->'revision' and entry->'sha256'=p_receipt->'sha256'
      and entry->>'origin'='generated' and entry->'available'='true'::jsonb) into available;
  return jsonb_build_object('workspace_id',p_workspace,'actor_id',actor,'job_id',p_job,
    'adoption',(p_receipt-'expected_sha256')||jsonb_build_object('available',available),'captions',snapshot);
end $$;

create or replace function public.adopt_caption_regeneration(p_workspace uuid,p_job uuid,p_candidate uuid,p_request_id uuid,
  p_expected_version integer,p_expected_sha256 text,p_decision_digest text,p_consent boolean)
returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); snapshot jsonb; review jsonb; contract jsonb; generation jsonb;
  prior jsonb; receipt jsonb; parent private.neural_media%rowtype; content bytea; next_revision integer;
begin
  if actor is null or p_request_id is null or p_candidate is null or p_candidate=p_job
    or p_consent is distinct from true or coalesce(p_decision_digest,'') !~ '^[a-f0-9]{64}$' then
    raise exception 'Explicit independently reviewed caption adoption required' using errcode='42501'; end if;
  snapshot:=private.caption_revisions_impl(p_workspace,p_job,'history',null,null,false);
  select entry into prior from private.neural_caption_heads h,lateral jsonb_array_elements(h.regeneration_requests) entry
    where h.job_id=p_job and entry->>'request_id'=p_request_id::text;
  if prior is not null then
    if prior->>'decision_digest' is distinct from p_decision_digest or prior->>'candidate_job_id' is distinct from p_candidate::text
      or (prior->>'revision')::integer-1 is distinct from p_expected_version
      or prior->>'expected_sha256' is distinct from p_expected_sha256 then
      raise exception 'Caption adoption request identity conflict' using errcode='23505'; end if;
    return private.caption_adoption_view(p_workspace,p_job,prior);
  end if;
  review:=private.review_caption_generation(p_workspace,p_job,p_candidate,p_request_id,p_expected_version,p_expected_sha256);
  if review->>'decision_digest' is distinct from p_decision_digest then
    raise exception 'Generated caption review changed; renewed approval required' using errcode='23505'; end if;
  contract:=review->'contract'; generation:=contract->'candidate';
  next_revision:=p_expected_version+1;
  select * into strict parent from private.neural_media where id=p_job;
  content:=decode(review->>'data','base64');
  if content is distinct from private.caption_bytes(review->'cues',generation->>'format',generation->>'language','generated',private.caption_limits(p_job))
    or encode(sha256(content),'hex') is distinct from generation->>'sha256' then
    raise exception 'Generated artifact does not match its released timing receipt' using errcode='23505'; end if;
  insert into private.neural_caption_revisions(job_id,revision,previous_revision,previous_sha256,generated_sha256,
    source_token,source_sha256,workspace_id,actor_id,format,language,cues,artifact,sha256,
    origin,timing_revision,generation_job_id,generation)
    values(p_job,next_revision,(contract->>'expected_head_revision')::integer,p_expected_sha256,
      contract->>'generated_sha256',parent.source->>'token',parent.source_sha256,p_workspace,actor,
      generation->>'format',generation->>'language',review->'cues',content,generation->>'sha256',
      'generated',next_revision,p_candidate,generation);
  receipt:=jsonb_build_object('request_id',p_request_id,'decision_digest',p_decision_digest,'candidate_job_id',p_candidate,
    'revision',next_revision,'sha256',generation->>'sha256','expected_sha256',p_expected_sha256,'created_at',clock_timestamp());
  insert into private.neural_caption_heads(job_id,version,head_revision,regeneration_requests)
    values(p_job,next_revision,next_revision,jsonb_build_array(receipt)) on conflict(job_id) do update
    set version=excluded.version,head_revision=excluded.head_revision,updated_at=clock_timestamp(),
      regeneration_requests=neural_caption_heads.regeneration_requests||excluded.regeneration_requests;
  return private.caption_adoption_view(p_workspace,p_job,receipt);
end $$;

revoke all on function private.review_caption_generation(uuid,uuid,uuid,uuid,integer,text),
  private.caption_adoption_view(uuid,uuid,jsonb),
  public.caption_regeneration_candidates(uuid,uuid),public.review_caption_regeneration(uuid,uuid,uuid,uuid,integer,text),
  public.adopt_caption_regeneration(uuid,uuid,uuid,uuid,integer,text,text,boolean)
  from public,anon,authenticated,service_role;
grant execute on function public.caption_regeneration_candidates(uuid,uuid),
  public.review_caption_regeneration(uuid,uuid,uuid,uuid,integer,text),
  public.adopt_caption_regeneration(uuid,uuid,uuid,uuid,integer,text,text,boolean) to authenticated;


commit;
