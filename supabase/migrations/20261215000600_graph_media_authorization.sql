-- Exact media authorization and deferred admission on the existing graph,
-- neural-media queue, compute allocation and private publication contracts.
-- Requires 002/003/004 and 005. Historical migrations remain unchanged.
begin;

alter table private.route_roots
  add column graph_media_request_limit integer not null default 14 check(graph_media_request_limit between 0 and 14),
  add column graph_media_wall_seconds_limit integer not null default 3220 check(graph_media_wall_seconds_limit between 0 and 3220),
  add column graph_media_cpu_seconds_limit integer not null default 6160 check(graph_media_cpu_seconds_limit between 0 and 6160),
  add column graph_media_storage_bytes_limit bigint not null default 7340032 check(graph_media_storage_bytes_limit between 0 and 7340032),
  add column graph_media_requests_reserved integer not null default 0 check(graph_media_requests_reserved>=0),
  add column graph_media_wall_seconds_reserved integer not null default 0 check(graph_media_wall_seconds_reserved>=0),
  add column graph_media_cpu_seconds_reserved integer not null default 0 check(graph_media_cpu_seconds_reserved>=0),
  add column graph_media_storage_bytes_reserved bigint not null default 0 check(graph_media_storage_bytes_reserved>=0),
  add column graph_media_output_bytes bigint not null default 0 check(graph_media_output_bytes>=0),
  add column graph_media_history_uncertain boolean not null default false;

alter table private.route_legs
  add column media_wall_seconds_reserved integer not null default 0 check(media_wall_seconds_reserved between 0 and 1500),
  add column media_cpu_seconds_reserved integer not null default 0 check(media_cpu_seconds_reserved between 0 and 2200),
  add column media_storage_bytes_reserved integer not null default 0 check(media_storage_bytes_reserved between 0 and 524288),
  add column media_reservation_state text not null default 'none'
    check(media_reservation_state in ('none','reserved','released','published','unresolved')),
  add column media_output_bytes integer check(media_output_bytes between 44 and 524288),
  add column media_receipt_sha256 text check(media_receipt_sha256 ~ '^[a-f0-9]{64}$'),
  add column media_settlement_fence bigint check(media_settlement_fence between 0 and 9007199254740991),
  add column media_settled_at timestamptz,
  add column media_storage_erased_at timestamptz,
  add constraint graph_media_publication_pair check((media_output_bytes is null)=(media_receipt_sha256 is null));

-- Backfill only retained evidence, without reconstructing erased private data.
-- Prior multiple-attempt jobs are charged conservatively. Root counters survive
-- later child cleanup; deleting history must not refund unknown processing.
with retained as (
  select l.id,j.state,j.attempt,j.max_attempts,j.fence,j.finished_at,
    greatest(30,ceil(extract(epoch from j.deadline-j.created_at))::integer) as seconds,
    case split_part(d.model,':',2) when 'speech-caption-srt' then 16384 when 'speech-caption-vtt' then 16384
      when 'blip-vqa' then 8192 when 'video-understanding' then 8192 else 524288 end as output_limit,
    n.id is null as erased,
    case when j.state='succeeded' and n.artifact is not null
      and encode(sha256(n.artifact),'hex')=j.result->>'sha256'
      and octet_length(n.artifact)::text=j.result->>'bytes' then octet_length(n.artifact) end as output_bytes,
    case when j.state='succeeded' and n.artifact is not null
      and encode(sha256(n.artifact),'hex')=j.result->>'sha256'
      and octet_length(n.artifact)::text=j.result->>'bytes' then j.result->>'sha256' end as receipt
  from private.route_legs l join private.route_decisions d on d.id=l.id
    join private.durable_jobs j on j.id=l.id left join private.neural_media n on n.id=l.id
  where l.graph_node is not null and j.kind='neural_media'
)
update private.route_legs l set
  media_wall_seconds_reserved=least(230*r.max_attempts,r.seconds),
  media_cpu_seconds_reserved=440*r.max_attempts,
  media_storage_bytes_reserved=r.output_limit,
  media_reservation_state=case when r.attempt=0 and r.state in ('cancelled','failed') then 'released'
    when r.output_bytes is not null then 'published' when r.state in ('queued','running') then 'reserved' else 'unresolved' end,
  media_output_bytes=r.output_bytes,media_receipt_sha256=r.receipt,
  media_settlement_fence=case when r.output_bytes is not null or (r.attempt=0 and r.state in ('cancelled','failed')) then r.fence end,
  media_settled_at=case when r.output_bytes is not null or (r.attempt=0 and r.state in ('cancelled','failed')) then r.finished_at end,
  media_storage_erased_at=case when r.erased then clock_timestamp() end
from retained r where l.id=r.id;

with charges as (
  select root_id,count(*)::integer as requests,
    coalesce(sum(media_wall_seconds_reserved) filter(where media_reservation_state<>'released'),0)::integer as wall,
    coalesce(sum(media_cpu_seconds_reserved) filter(where media_reservation_state<>'released'),0)::integer as cpu,
    coalesce(sum(coalesce(media_output_bytes,media_storage_bytes_reserved))
      filter(where media_reservation_state<>'released' and media_storage_erased_at is null),0)::bigint as storage,
    coalesce(sum(media_output_bytes),0)::bigint as output
  from private.route_legs where media_reservation_state<>'none' group by root_id
)
update private.route_roots r set graph_media_requests_reserved=c.requests,
  graph_media_wall_seconds_reserved=c.wall,graph_media_cpu_seconds_reserved=c.cpu,
  graph_media_storage_bytes_reserved=c.storage,graph_media_output_bytes=c.output
from charges c where r.root_id=c.root_id;

update private.route_roots r set graph_media_history_uncertain=true,
  graph_media_requests_reserved=greatest(r.graph_media_requests_reserved,r.graph_media_request_limit),
  graph_media_wall_seconds_reserved=greatest(r.graph_media_wall_seconds_reserved,r.graph_media_wall_seconds_limit),
  graph_media_cpu_seconds_reserved=greatest(r.graph_media_cpu_seconds_reserved,r.graph_media_cpu_seconds_limit)
where r.graph_requested and r.revision>(select count(*) from private.route_legs l
  where l.root_id=r.root_id and l.revision>0);

create function private.graph_media_canonical_json(p_value jsonb) returns text
language plpgsql immutable strict set search_path='' as $body$
declare result text;
begin
  case jsonb_typeof(p_value)
    when 'object' then
      select '{'||coalesce(string_agg(to_jsonb(key)::text||':'||private.graph_media_canonical_json(value),
        ',' order by key collate "C"),'')||'}' into result from jsonb_each(p_value);
    when 'array' then
      select '['||coalesce(string_agg(private.graph_media_canonical_json(value),',' order by ordinal),'')||']'
        into result from jsonb_array_elements(p_value) with ordinality items(value,ordinal);
    else result:=p_value::text;
  end case;
  return result;
end
$body$;
create function private.graph_media_payload_digest(p_value jsonb) returns text
language sql immutable strict set search_path='' as $body$
  select encode(sha256(convert_to(private.graph_media_canonical_json(p_value),'UTF8')),'hex')
$body$;
revoke all on function private.graph_media_canonical_json(jsonb),private.graph_media_payload_digest(jsonb)
  from public,anon,authenticated,service_role;

-- These are the currently implemented offline processor bounds. A different
-- registered artifact, operation or parameter envelope requires new consent.
create function private.graph_media_execution_contract(p_route jsonb,p_prompt text)
returns jsonb language plpgsql immutable set search_path='' as $body$
declare family text:=p_route->>'family'; parameters jsonb; output_mime text;
  fixed boolean; source_required boolean; start_ms integer; duration_ms integer;
begin
  if jsonb_typeof(p_route) is distinct from 'object' or octet_length(p_route::text)>1024
    or not(p_route ?& array['workspace','model','revision','digest','family','device','memory_mib'])
    or (p_route-array['workspace','model','revision','digest','family','device','memory_mib',
      'speech_model','speech_revision','speech_digest','speech_device'])<>'{}'::jsonb
    or coalesce(p_route->>'workspace','') !~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
    or coalesce(p_route->>'model','') !~ '^[A-Za-z0-9][A-Za-z0-9._/-]{0,95}$'
    or coalesce(p_route->>'revision','') !~ '^[A-Za-z0-9._-]{1,80}$'
    or coalesce(p_route->>'digest','') !~ '^[0-9a-f]{64}$'
    or coalesce(p_route->>'device','') !~ '^(cpu|GPU-[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12})$'
    or p_route->>'device'='GPU-00000000-0000-0000-0000-000000000000'
    or jsonb_typeof(p_route->'memory_mib') is distinct from 'number'
    or coalesce(p_route->>'memory_mib','') !~ '^[0-9]{3,5}$'
    or (p_route->>'memory_mib')::integer not between 512 and 32768
    or p_prompt is null or octet_length(btrim(p_prompt)) not between 1 and 512
    or p_prompt ~ '[[:cntrl:]]' then
    raise exception 'Invalid registered media execution contract' using errcode='22023'; end if;
  if family='video-understanding' then
    if not(p_route ?& array['speech_model','speech_revision','speech_digest','speech_device'])
      or coalesce(p_route->>'speech_model','') !~ '^[A-Za-z0-9][A-Za-z0-9._/-]{0,95}$'
      or coalesce(p_route->>'speech_revision','') !~ '^[A-Za-z0-9._-]{1,80}$'
      or coalesce(p_route->>'speech_digest','') !~ '^[0-9a-f]{64}$'
      or p_route->>'speech_device' is distinct from 'cpu' then
      raise exception 'Pinned speech deployment required' using errcode='22023'; end if;
  elsif p_route ?| array['speech_model','speech_revision','speech_digest','speech_device'] then
    raise exception 'Unexpected speech deployment' using errcode='22023';
  end if;
  fixed:=family in ('image-filter','audio-filter','video-frame','video-clip','speech-caption-srt','speech-caption-vtt');
  source_required:=family in ('stable-edit','image-filter','audio-filter','video-frame','video-clip',
    'blip-vqa','video-understanding','speech-caption-srt','speech-caption-vtt');
  if family in ('image-filter','audio-filter','video-frame','video-clip') and
    (p_route->>'model' is distinct from 'thinkframe-codec' or p_route->>'device' is distinct from 'cpu') then
    raise exception 'Pinned offline processor required' using errcode='22023'; end if;
  if family in ('speech-caption-srt','speech-caption-vtt') and
    (p_prompt<>'captions' or p_route->>'device' is distinct from 'cpu' or p_route->>'model'='thinkframe-codec') then
    raise exception 'Pinned caption processor required' using errcode='22023'; end if;
  case family
    when 'stable-diffusion' then parameters:='{"width":320,"height":320,"steps":20,"safety_checker":true}'::jsonb; output_mime:='image/png';
    when 'stable-edit' then parameters:='{"width":320,"height":320,"steps":20,"strength":0.55,"safety_checker":true}'::jsonb; output_mime:='image/png';
    when 'text-to-video' then parameters:='{"width":192,"height":192,"steps":16,"frames":8,"fps":4}'::jsonb; output_mime:='video/mp4';
    when 'vits' then parameters:='{"input_tokens":160,"duration_ms":8000,"samples":260000,"minimum_sample_rate":8000,"maximum_sample_rate":48000,"channels":1,"pcm_bits":16}'::jsonb; output_mime:='audio/wav';
    when 'musicgen' then parameters:='{"input_tokens":160,"duration_ms":8000,"samples":260000,"minimum_sample_rate":8000,"maximum_sample_rate":48000,"channels":1,"pcm_bits":16,"new_tokens":100,"sample":true}'::jsonb; output_mime:='audio/wav';
    when 'blip-vqa' then parameters:='{"input_tokens":128,"new_tokens":40,"sample":false,"source_pixels":4194304,"frames":6,"frame_width":384,"frame_height":384,"video_ms":6000}'::jsonb; output_mime:='text/plain';
    when 'video-understanding' then parameters:='{"input_tokens":128,"new_tokens":40,"sample":false,"source_pixels":4194304,"frames":6,"frame_width":384,"frame_height":384,"video_ms":6000,"audio_ms":20000,"speech_words":512,"speech_cues":128}'::jsonb; output_mime:='text/plain';
    when 'image-filter' then
      if p_prompt not in ('resize-png','square-crop','rotate-right','mirror','grayscale','contrast') then
        raise exception 'Unsupported image operation' using errcode='22023'; end if;
      parameters:='{"width":384,"height":384,"source_pixels":4194304}'::jsonb; output_mime:='image/png';
    when 'audio-filter' then
      if p_prompt not in ('mono-16khz','normalize','fade-in','denoise','speech-enhance','trim-silence','clip-0-3s','extract-soundtrack') then
        raise exception 'Unsupported audio operation' using errcode='22023'; end if;
      parameters:=jsonb_build_object('sample_rate',16000,'channels',1,'pcm_bits',16,
        'duration_ms',case when p_prompt='clip-0-3s' then 3000 else 10000 end); output_mime:='audio/wav';
    when 'video-frame' then
      if p_prompt not in ('frame-0s','frame-1s','frame-3s') then
        raise exception 'Unsupported frame operation' using errcode='22023'; end if;
      start_ms:=case p_prompt when 'frame-0s' then 0 when 'frame-1s' then 1000 else 3000 end;
      parameters:=jsonb_build_object('width',192,'height',192,'fps',8,'duration_ms',1000,'start_ms',start_ms,'output_frames',1);
      output_mime:='image/png';
    when 'video-clip' then
      if p_prompt not in ('clip-0-3s','clip-3-6s','clip-0-6s') then
        raise exception 'Unsupported clip operation' using errcode='22023'; end if;
      start_ms:=case when p_prompt='clip-3-6s' then 3000 else 0 end;
      duration_ms:=case when p_prompt='clip-0-6s' then 6000 else 3000 end;
      parameters:=jsonb_build_object('width',192,'height',192,'fps',8,'duration_ms',duration_ms,
        'start_ms',start_ms,'output_frames',duration_ms*8/1000); output_mime:='video/mp4';
    when 'speech-caption-srt' then parameters:='{"audio_ms":20000,"words":512,"cues":128,"timing":"ctc-word-offsets"}'::jsonb; output_mime:='application/x-subrip';
    when 'speech-caption-vtt' then parameters:='{"audio_ms":20000,"words":512,"cues":128,"timing":"ctc-word-offsets"}'::jsonb; output_mime:='text/vtt';
    else raise exception 'Unsupported media family' using errcode='22023';
  end case;
  return jsonb_build_object('schema','thinkframe.neural-execution.v1','family',family,
    'operation',case when fixed then p_prompt else family end,'memory_mib',p_route->'memory_mib',
    'source_bytes',case when source_required then 4194304 else 0 end,
    'caption_bytes',case when family='video-understanding' then 65536 else 0 end,
    'output_bytes',case when family in ('speech-caption-srt','speech-caption-vtt') then 16384
      when family in ('blip-vqa','video-understanding') then 8192 else 524288 end,
    'output_mime',output_mime,'wall_seconds',230,'cpu_seconds',440,'parameters',parameters);
end
$body$;
revoke all on function private.graph_media_execution_contract(jsonb,text) from public,anon,authenticated,service_role;

create function private.graph_media_sources(p_workspace uuid,p_actor uuid,p_definition jsonb,
  p_source text,p_caption_source text)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare family text:=p_definition->>'family'; source_required boolean; source jsonb; captions jsonb; allowed boolean;
begin
  source_required:=family in ('stable-edit','image-filter','audio-filter','video-frame','video-clip',
    'blip-vqa','video-understanding','speech-caption-srt','speech-caption-vtt');
  if (source_required is distinct from (p_source is not null))
    or (p_source is not null and p_source !~ '^[a-f0-9]{64}$')
    or (p_caption_source is not null and (family is distinct from 'video-understanding'
      or p_caption_source !~ '^[a-f0-9]{64}$')) then
    raise exception 'Exact private media source required' using errcode='22023'; end if;
  if p_source is not null then
    select x into source from private.vision_sources(p_workspace,p_actor) x where x->>'token'=p_source;
    if not found then raise exception 'Private media source unavailable' using errcode='42501'; end if;
    allowed:=case
      when family in ('stable-edit','image-filter') then source->>'mime' in ('image/png','image/jpeg','image/webp','image/bmp')
      when family='blip-vqa' then source->>'mime' in ('image/png','image/jpeg','image/webp','image/bmp',
        'video/mp4','video/quicktime','video/webm','video/x-matroska')
      when family in ('video-frame','video-clip','video-understanding') then source->>'mime' in
        ('video/mp4','video/quicktime','video/webm','video/x-matroska')
      when family in ('audio-filter','speech-caption-srt','speech-caption-vtt') then source->>'mime' in
        ('audio/wav','audio/mpeg','audio/aiff','audio/flac','audio/ogg','audio/mp4',
         'video/mp4','video/quicktime','video/webm','video/x-matroska')
      else false end;
    if allowed is distinct from true or (family='audio-filter' and
      ((p_definition->>'prompt'='extract-soundtrack') is distinct from (source->>'mime' like 'video/%'))) then
      raise exception 'Unsupported private media source' using errcode='22023'; end if;
  end if;
  if p_caption_source is not null then
    select x into captions from private.vision_sources(p_workspace,p_actor) x
      where x->>'token'=p_caption_source and x->>'mime' in ('text/vtt','application/x-subrip');
    if not found then raise exception 'Private caption source unavailable' using errcode='42501'; end if;
  end if;
  return jsonb_build_object('source',source,'caption_source',captions);
end
$body$;
revoke all on function private.graph_media_sources(uuid,uuid,jsonb,text,text) from public,anon,authenticated,service_role;

create function public.review_graph_media_sources(p_workspace uuid,p_root uuid,p_node text,
  p_graph_digest text,p_source text,p_caption_source text)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare actor uuid:=auth.uid(); tree private.route_roots%rowtype; definition jsonb;
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor)
    or coalesce(p_graph_digest,'') !~ '^[a-f0-9]{64}$'
    or coalesce(p_node,'') !~ '^[a-z][a-z0-9_-]{0,15}$' then
    raise exception 'Forbidden media review' using errcode='42501'; end if;
  select r.* into tree from private.route_roots r join private.durable_jobs j on j.id=r.root_id
    where r.root_id=p_root and j.workspace_id=p_workspace and j.actor_id=actor
      and r.graph_requested and r.graph_digest=p_graph_digest and r.stopped_at is null
      and r.expires_at>clock_timestamp();
  if not found or private.graph_node_cancelled(p_root,p_node) then
    raise exception 'Graph revision unavailable' using errcode='42501'; end if;
  select value into definition from jsonb_array_elements(tree.graph_plan->'tasks') where value->>'id'=p_node;
  if definition is null or definition->>'action' is distinct from 'media' then
    raise exception 'Exact media node required' using errcode='42501'; end if;
  return jsonb_build_object('workspace_id',p_workspace,'actor_id',actor,'root_id',p_root,
    'node',p_node,'graph_digest',p_graph_digest,'expires_at',tree.expires_at)||
    private.graph_media_sources(p_workspace,actor,definition,p_source,p_caption_source);
end
$body$;
revoke all on function public.review_graph_media_sources(uuid,uuid,text,text,text,text)
  from public,anon,authenticated,service_role;
grant execute on function public.review_graph_media_sources(uuid,uuid,text,text,text,text) to authenticated;

create function private.graph_media_grant(p_root uuid,p_node text,p_request uuid default null)
returns jsonb language sql stable security definer set search_path='' as $body$
  select g from private.route_roots r,
    lateral jsonb_array_elements(r.graph_authorizations) with ordinality grants(g,ordinal)
  where r.root_id=p_root and g->>'node'=p_node and g->>'action'='media'
    and (p_request is null or g->>'request_id'=p_request::text)
    and (p_request is not null or g->>'graph_digest'=r.graph_digest)
  order by (g->>'approved_at')::timestamptz desc,ordinal desc limit 1
$body$;
revoke all on function private.graph_media_grant(uuid,text,uuid) from public,anon,authenticated,service_role;

-- Existing fixed-input grants have no separate expiry; their root lifetime is
-- unchanged. Typed grants additionally honor their own expiry and tombstone.
create or replace function private.graph_authorization_current(
  p_root uuid,p_node text,p_grant_digest text,p_definition_digest text,p_workspace uuid,p_actor uuid
) returns boolean language sql stable security definer set search_path='' as $body$
  select exists(select 1 from private.route_roots r join private.durable_jobs j on j.id=r.root_id,
    lateral jsonb_array_elements(r.graph_authorizations) grants(g),
    lateral jsonb_array_elements(r.graph_plan->'tasks') definitions(n)
    where r.root_id=p_root and j.workspace_id=p_workspace and j.actor_id=p_actor
      and private.job_actor_allowed(p_workspace,p_actor) and r.graph_requested
      and r.graph_digest=g->>'graph_digest' and r.stopped_at is null and r.expires_at>now()
      and g->>'node'=p_node and n->>'id'=p_node and not private.graph_node_cancelled(p_root,p_node)
      and g->>'grant_digest'=p_grant_digest and g->>'definition_digest'=p_definition_digest
      and encode(sha256(convert_to(n::text,'UTF8')),'hex')=p_definition_digest
      and g->>'workspace_id'=p_workspace::text and g->>'actor_id'=p_actor::text
      and g->>'revoked_at' is null and g->>'payload_erased_at' is null
      and coalesce((g->>'expires_at')::timestamptz,r.expires_at)>now())
$body$;
revoke all on function private.graph_authorization_current(uuid,text,text,text,uuid,uuid)
  from public,anon,authenticated,service_role;

alter table private.route_roots drop constraint route_roots_graph_authorizations_check;
alter table private.route_roots add constraint route_roots_graph_authorizations_check check(
  jsonb_typeof(graph_authorizations)='array' and jsonb_array_length(graph_authorizations)<=256
  and octet_length(graph_authorizations::text)<=524288);

create function private.graph_media_erased_grant(p_grant jsonb,p_stamp timestamptz)
returns jsonb language sql immutable strict set search_path='' as $body$
  select (p_grant-array['selection','review','execution','sources'])||jsonb_build_object(
    'source_receipts',(select coalesce(jsonb_agg(s-'excerpt' order by ordinal),'[]'::jsonb)
      from jsonb_array_elements(coalesce(p_grant->'sources','[]'::jsonb)) with ordinality ordered(s,ordinal)),
    'payload_erased_at',p_stamp,'revoked_at',coalesce(nullif(p_grant->'revoked_at','null'::jsonb),to_jsonb(p_stamp)))
$body$;
revoke all on function private.graph_media_erased_grant(jsonb,timestamptz) from public,anon,authenticated,service_role;

create or replace function private.enforce_graph_authorizations_append_only() returns trigger
language plpgsql set search_path='' as $body$
declare entry record; old_entry jsonb; new_entry jsonb; erasure boolean;
begin
  if jsonb_typeof(new.graph_authorizations) is distinct from 'array'
    or jsonb_array_length(new.graph_authorizations)>256
    or jsonb_array_length(new.graph_authorizations)<jsonb_array_length(old.graph_authorizations)
    or octet_length(new.graph_authorizations::text)>524288 then
    raise exception 'Invalid graph authorization history' using errcode='22023'; end if;
  for entry in select value,ordinality from jsonb_array_elements(old.graph_authorizations) with ordinality loop
    old_entry:=entry.value; new_entry:=new.graph_authorizations->(entry.ordinality::integer-1);
    erasure:=old_entry->>'action'='media' and old_entry->>'payload_erased_at' is null
      and new_entry->>'payload_erased_at' is not null
      and (new_entry->>'payload_erased_at')::timestamptz<=clock_timestamp()
      and new_entry=private.graph_media_erased_grant(old_entry,(new_entry->>'payload_erased_at')::timestamptz);
    if new_entry is null or new_entry->>'grant_id' is distinct from old_entry->>'grant_id'
      or (not coalesce(erasure,false) and ((old_entry-'revoked_at') is distinct from (new_entry-'revoked_at')
        or (old_entry->>'revoked_at' is not null
          and new_entry->>'revoked_at' is distinct from old_entry->>'revoked_at'))) then
      raise exception 'Graph authorization history is append-only' using errcode='23505'; end if;
  end loop;
  if exists(select 1 from jsonb_array_elements(new.graph_authorizations) g
      group by g->>'grant_id' having count(*)>1) then
    raise exception 'Duplicate graph authorization identity' using errcode='23505'; end if;
  return new;
end
$body$;

create function private.graph_media_review_contract(p_workspace uuid,p_actor uuid,p_root uuid,
  p_graph_digest text,p_request uuid,p_node jsonb,p_selection jsonb,p_seconds integer,p_delay integer)
returns jsonb language sql immutable set search_path='' as $body$
  select jsonb_build_object('schema','thinkframe.graph-operation-review.v1',
    'actor',p_actor,'workspace',p_workspace,'request',p_request,'root',p_root,'graph_digest',p_graph_digest,
    'node',(select jsonb_object_agg(key,value) from jsonb_each(p_node)
      where key=any(array['id','action','objective','after','max_output','when','tool','input','family','prompt','seed'])),
    'sources',p_node->'dependency_sources','status',jsonb_build_object(
      'skipped_dependencies',coalesce(p_node->'skipped_dependencies','[]'::jsonb),
      'unavailable_dependencies',coalesce(p_node->'unavailable_dependencies','[]'::jsonb)),
    'selection',p_selection,'seconds',p_seconds,'delay',p_delay)
$body$;
revoke all on function private.graph_media_review_contract(uuid,uuid,uuid,text,uuid,jsonb,jsonb,integer,integer)
  from public,anon,authenticated,service_role;

create function public.read_graph_media_authorization(p_workspace uuid,p_root uuid,p_graph_digest text,
  p_node text,p_request_id uuid,p_review_digest text,p_route jsonb,p_source text,p_caption_source text,
  p_seconds integer,p_delay integer)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare actor uuid:=auth.uid(); grant_row jsonb; job private.durable_jobs%rowtype; authorization text;
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor) or not exists(
    select 1 from private.route_roots r join private.durable_jobs j on j.id=r.root_id
    where r.root_id=p_root and r.graph_digest=p_graph_digest and j.workspace_id=p_workspace and j.actor_id=actor) then
    raise exception 'Forbidden' using errcode='42501'; end if;
  grant_row:=private.graph_media_grant(p_root,p_node,p_request_id);
  if grant_row is null then return null; end if;
  if grant_row->>'graph_digest' is distinct from p_graph_digest
    or grant_row->>'review_digest' is distinct from p_review_digest
    or grant_row->>'workspace_id' is distinct from p_workspace::text
    or grant_row->>'actor_id' is distinct from actor::text
    or grant_row->>'route_digest' is distinct from private.graph_media_payload_digest(p_route)
    or grant_row->>'source_token' is distinct from p_source
    or grant_row->>'caption_source_token' is distinct from p_caption_source
    or grant_row->'seconds' is distinct from to_jsonb(p_seconds)
    or grant_row->'delay' is distinct from to_jsonb(p_delay) then
    raise exception 'Exact media request identity conflict' using errcode='23505'; end if;
  select * into job from private.durable_jobs where id=p_request_id and workspace_id=p_workspace and actor_id=actor;
  if found and (job.kind<>'neural_media' or not exists(select 1 from private.route_legs l
      join private.route_decisions d on d.id=l.id where l.id=p_request_id and l.root_id=p_root and l.graph_node=p_node
        and d.graph_authorization_digest=grant_row->>'grant_digest')) then
    raise exception 'Media request was used outside this authorization' using errcode='23505'; end if;
  authorization:=case when grant_row->>'revoked_at' is not null then 'revoked'
    when (grant_row->>'expires_at')::timestamptz<=clock_timestamp() then 'expired' else 'authorized' end;
  return jsonb_build_object('workspace_id',p_workspace,'actor_id',actor,'id',p_request_id,
    'graph_root',p_root,'graph_node',p_node,'graph_digest',p_graph_digest,'decision',p_review_digest,
    'operation_kind','media','provider','local_media','kind','neural_media',
    'grant_digest',grant_row->>'grant_digest','authorization_state',authorization,
    'state',coalesce(job.state,authorization),'available_at',job.available_at,'deadline',job.deadline,
    'expires_at',grant_row->>'expires_at');
end
$body$;
revoke all on function public.read_graph_media_authorization(uuid,uuid,text,text,uuid,text,jsonb,text,text,integer,integer)
  from public,anon,authenticated,service_role;
grant execute on function public.read_graph_media_authorization(uuid,uuid,text,text,uuid,text,jsonb,text,text,integer,integer)
  to authenticated;

create function public.authorize_graph_media_operation(p_workspace uuid,p_root uuid,p_graph_digest text,
  p_node text,p_request_id uuid,p_review_digest text,p_contract jsonb,p_consent boolean)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare
  actor uuid:=auth.uid(); tree private.route_roots%rowtype; graph jsonb; node jsonb; definition jsonb;
  selection jsonb; execution jsonb; sources jsonb; current_sources jsonb; receipts jsonb; fresh jsonb;
  capacity jsonb; previous jsonb; grant_row jsonb; grant_id uuid:=gen_random_uuid(); grant_digest text;
  seconds integer; delay integer; reservation jsonb;
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor) or p_consent is distinct from true
    or p_request_id is null or p_request_id=p_root or coalesce(p_node,'') !~ '^[a-z][a-z0-9_-]{0,15}$'
    or coalesce(p_graph_digest,'') !~ '^[a-f0-9]{64}$' or coalesce(p_review_digest,'') !~ '^[a-f0-9]{64}$'
    or jsonb_typeof(p_contract) is distinct from 'object' or octet_length(p_contract::text)>32768
    or jsonb_typeof(p_contract->'seconds') is distinct from 'number'
    or coalesce(p_contract->>'seconds','') !~ '^[0-9]{2,3}$'
    or jsonb_typeof(p_contract->'delay') is distinct from 'number'
    or coalesce(p_contract->>'delay','') !~ '^(0|[1-9][0-9]{0,2})$'
    or private.graph_media_payload_digest(p_contract) is distinct from p_review_digest then
    raise exception 'Explicit exact media operation consent required' using errcode='42501'; end if;
  seconds:=(p_contract->>'seconds')::integer; delay:=(p_contract->>'delay')::integer;
  if seconds not between 30 and 300 or delay not between 0 and 180 or seconds-delay<30 then
    raise exception 'Invalid reviewed media deadline' using errcode='22023'; end if;
  selection:=p_contract->'selection';
  if jsonb_typeof(selection) is distinct from 'object'
    or not(selection ?& array['route','source','caption','prompt','seed','source_sha256','caption_sha256','execution_contract'])
    or (selection-array['route','source','caption','prompt','seed','source_sha256','caption_sha256','execution_contract'])<>'{}'::jsonb then
    raise exception 'Complete exact media selection required' using errcode='22023'; end if;
  select r.* into tree from private.route_roots r join private.durable_jobs j on j.id=r.root_id
    where r.root_id=p_root and j.workspace_id=p_workspace and j.actor_id=actor
      and r.graph_requested and r.graph_digest=p_graph_digest for update of r;
  if not found then raise exception 'Graph revision unavailable' using errcode='42501'; end if;
  perform pg_advisory_xact_lock(hashtextextended(p_request_id::text,0));
  previous:=private.graph_media_grant(p_root,p_node,p_request_id);
  if previous is not null then
    if previous->>'review_digest' is distinct from p_review_digest then
      raise exception 'Media request identity was already reviewed' using errcode='23505'; end if;
    return public.read_graph_media_authorization(p_workspace,p_root,p_graph_digest,p_node,p_request_id,p_review_digest,
      selection->'route',selection->'source'->>'token',selection->'caption'->>'token',seconds,delay);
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
    raise exception 'Existing media operation requires review or revocation' using errcode='23505'; end if;
  graph:=public.review_route_graph(p_workspace,p_root,false,null);
  select value into node from jsonb_array_elements(graph->'nodes') where value->>'id'=p_node;
  select value into definition from jsonb_array_elements(tree.graph_plan->'tasks') where value->>'id'=p_node;
  if graph->>'state' is distinct from 'bound' or graph->>'graph_digest' is distinct from p_graph_digest
    or node is null or definition is null or node->>'action' is distinct from 'media'
    or node->>'ready' is distinct from 'true' or node->>'job_id' is not null
    or selection->'prompt' is distinct from definition->'prompt'
    or selection->'seed' is distinct from definition->'seed'
    or selection->'route'->>'workspace' is distinct from p_workspace::text
    or selection->'route'->>'family' is distinct from definition->>'family' then
    raise exception 'Exact released media node required' using errcode='42501'; end if;
  execution:=private.graph_media_execution_contract(selection->'route',definition->>'prompt');
  if selection->'execution_contract' is distinct from execution
    or (definition->>'family' in ('image-filter','audio-filter','video-frame','video-clip','speech-caption-srt','speech-caption-vtt')
      and definition->>'seed' is distinct from '0') then
    raise exception 'Media processor contract changed' using errcode='23505'; end if;
  current_sources:=private.graph_media_sources(p_workspace,actor,definition,
    selection->'source'->>'token',selection->'caption'->>'token');
  if selection->'source' is distinct from current_sources->'source'
    or selection->'caption' is distinct from current_sources->'caption_source'
    or ((selection->'source'='null'::jsonb) is distinct from (selection->>'source_sha256' is null))
    or ((selection->'caption'='null'::jsonb) is distinct from (selection->>'caption_sha256' is null))
    or (selection->>'source_sha256' is not null and (jsonb_typeof(selection->'source_sha256') is distinct from 'string'
      or selection->>'source_sha256' !~ '^[a-f0-9]{64}$'))
    or (selection->>'caption_sha256' is not null and (jsonb_typeof(selection->'caption_sha256') is distinct from 'string'
      or selection->>'caption_sha256' !~ '^[a-f0-9]{64}$')) then
    raise exception 'Exact private source snapshot and digest required' using errcode='23505'; end if;
  sources:=node->'dependency_sources';
  if jsonb_typeof(sources) is distinct from 'array' or jsonb_array_length(sources) not between 1 and 14
    or exists(select 1 from jsonb_array_elements(sources) s
      where private.route_source(p_workspace,actor,(s->>'id')::uuid)->>'digest' is distinct from s->>'digest') then
    raise exception 'Released dependency receipts changed' using errcode='42501'; end if;
  capacity:=public.compute_availability(p_workspace);
  if coalesce(capacity->'denied','[]'::jsonb) ? 'neural_media' or not exists(
    select 1 from jsonb_array_elements(capacity->'listeners') listener where listener->'route'=selection->'route') then
    raise exception 'Registered media deployment unavailable' using errcode='42501'; end if;
  fresh:=private.graph_media_review_contract(p_workspace,actor,p_root,p_graph_digest,p_request_id,node,selection,seconds,delay);
  if fresh is distinct from p_contract or private.graph_media_payload_digest(fresh) is distinct from p_review_digest then
    raise exception 'Exact media review changed; renewed approval required' using errcode='23505'; end if;
  select jsonb_agg(s-'excerpt' order by ordinal) into receipts
    from jsonb_array_elements(sources) with ordinality ordered(s,ordinal);
  reservation:=jsonb_build_object('wall_seconds',least((execution->>'wall_seconds')::integer,seconds-delay),
    'cpu_seconds',(execution->>'cpu_seconds')::integer,'storage_bytes',(execution->>'output_bytes')::integer,
    'attempts',1,'destination','private.neural_media.artifact');
  -- Keep exact receipt references and the decision digest, without duplicating
  -- predecessor excerpts in the grant. Admission recomputes the entire review.
  grant_row:=jsonb_build_object('schema','thinkframe.graph-media-authorization.v1','grant_id',grant_id,
    'root_id',p_root,'request_id',p_request_id,'workspace_id',p_workspace,'actor_id',actor,
    'graph_digest',p_graph_digest,'node',p_node,'action','media',
    'definition_digest',encode(sha256(convert_to(definition::text,'UTF8')),'hex'),
    'review_digest',p_review_digest,'sources',receipts,'status',fresh->'status','selection',selection,
    'route_digest',private.graph_media_payload_digest(selection->'route'),
    'source_token',selection->'source'->>'token','caption_source_token',selection->'caption'->>'token',
    'seconds',seconds,'delay',delay,'resource_reservation',reservation,
    'approved_at',clock_timestamp(),'expires_at',tree.expires_at);
  grant_digest:=private.graph_media_payload_digest(grant_row);
  grant_row:=grant_row||jsonb_build_object('grant_digest',grant_digest,'revoked_at',null);
  if jsonb_array_length(tree.graph_authorizations)>=256
    or octet_length((tree.graph_authorizations||jsonb_build_array(grant_row))::text)>524288 then
    raise exception 'Graph authorization history capacity' using errcode='22023'; end if;
  update private.route_roots set graph_authorizations=graph_authorizations||jsonb_build_array(grant_row)
    where root_id=p_root and graph_digest=p_graph_digest;
  return public.read_graph_media_authorization(p_workspace,p_root,p_graph_digest,p_node,p_request_id,p_review_digest,
    selection->'route',selection->'source'->>'token',selection->'caption'->>'token',seconds,delay);
end
$body$;
revoke all on function public.authorize_graph_media_operation(uuid,uuid,text,text,uuid,text,jsonb,boolean)
  from public,anon,authenticated,service_role;
grant execute on function public.authorize_graph_media_operation(uuid,uuid,text,text,uuid,text,jsonb,boolean) to authenticated;

-- Reconcile only durable facts that can be independently proved. Processing
-- ceilings remain occupied after a started attempt until an independent usage
-- receipt can settle them. A missing artifact never proves that no work ran.
-- Lock the objective before its attempts, including publication and erasure.
create function private.reconcile_graph_media_holds(p_root uuid) returns void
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

create function private.graph_media_admission_blocker(p_root uuid,p_node jsonb,p_grant jsonb)
returns text language plpgsql security definer set search_path='' as $body$
declare
  tree private.route_roots%rowtype; workspace uuid; actor uuid; definition jsonb; selection jsonb;
  current_sources jsonb; receipts jsonb; fresh jsonb; capacity jsonb; execution jsonb; reservation jsonb;
  seconds integer; delay integer;
begin
  select * into tree from private.route_roots where root_id=p_root;
  select workspace_id,actor_id into workspace,actor from private.durable_jobs where id=p_root;
  if tree.graph_media_history_uncertain then return 'MEDIA_ROOT_RECONCILIATION_REQUIRED'; end if;
  if p_grant is null or tree.root_id is null or p_grant->>'action' is distinct from 'media'
    or p_grant->>'payload_erased_at' is not null then return 'MEDIA_AUTHORIZATION_REQUIRED'; end if;
  if p_grant->>'revoked_at' is not null then return 'MEDIA_AUTHORIZATION_REVOKED'; end if;
  if (p_grant->>'expires_at')::timestamptz<=clock_timestamp() then return 'MEDIA_AUTHORIZATION_EXPIRED'; end if;
  if not private.graph_authorization_current(p_root,p_node->>'id',p_grant->>'grant_digest',
      p_grant->>'definition_digest',workspace,actor) then return 'MEDIA_AUTHORIZATION_CHANGED'; end if;
  if p_node->>'ready' is distinct from 'true' or p_node->>'job_id' is not null then
    return 'MEDIA_DEPENDENCIES_PENDING'; end if;
  selection:=p_grant->'selection'; seconds:=(p_grant->>'seconds')::integer; delay:=(p_grant->>'delay')::integer;
  select value into definition from jsonb_array_elements(tree.graph_plan->'tasks') where value->>'id'=p_node->>'id';
  if definition is null or definition->>'action' is distinct from 'media'
    or selection->'prompt' is distinct from definition->'prompt'
    or selection->'seed' is distinct from definition->'seed'
    or selection->'route'->>'family' is distinct from definition->>'family'
    or selection->'route'->>'workspace' is distinct from workspace::text then
    return 'MEDIA_OPERATION_CHANGED'; end if;
  select coalesce(jsonb_agg(s-'excerpt' order by ordinal),'[]'::jsonb) into receipts
    from jsonb_array_elements(p_node->'dependency_sources') with ordinality ordered(s,ordinal);
  if p_grant->'sources' is distinct from receipts or exists(select 1 from jsonb_array_elements(receipts) s
    where private.route_source(workspace,actor,(s->>'id')::uuid)->>'digest' is distinct from s->>'digest') then
    return 'MEDIA_DEPENDENCY_RECEIPTS_CHANGED'; end if;
  fresh:=private.graph_media_review_contract(workspace,actor,p_root,tree.graph_digest,
    (p_grant->>'request_id')::uuid,p_node,selection,seconds,delay);
  if private.graph_media_payload_digest(fresh) is distinct from p_grant->>'review_digest' then
    return 'MEDIA_REVIEW_CHANGED'; end if;
  begin
    current_sources:=private.graph_media_sources(workspace,actor,definition,
      selection->'source'->>'token',selection->'caption'->>'token');
    execution:=private.graph_media_execution_contract(selection->'route',selection->>'prompt');
  exception when sqlstate '42501' or sqlstate '22023' then
    return 'MEDIA_PRIVATE_SOURCE_OR_CONTRACT_CHANGED';
  end;
  if selection->'source' is distinct from current_sources->'source'
    or selection->'caption' is distinct from current_sources->'caption_source'
    or selection->'execution_contract' is distinct from execution then
    return 'MEDIA_PRIVATE_SOURCE_OR_CONTRACT_CHANGED'; end if;
  reservation:=jsonb_build_object('wall_seconds',least((execution->>'wall_seconds')::integer,seconds-delay),
    'cpu_seconds',(execution->>'cpu_seconds')::integer,'storage_bytes',(execution->>'output_bytes')::integer,
    'attempts',1,'destination','private.neural_media.artifact');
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
      where listener->'route'=selection->'route' and listener->'available'='true'::jsonb) then
    return 'MEDIA_DEVICE_CAPACITY'; end if;
  if exists(select 1 from private.durable_jobs where workspace_id=workspace and actor_id=actor
      and kind='neural_media' and state in ('queued','running')) then return 'MEDIA_ACTOR_QUEUE_CAPACITY'; end if;
  if (select count(*) from private.durable_jobs where workspace_id=workspace and kind='neural_media'
      and state in ('queued','running'))>=4 then return 'MEDIA_WORKSPACE_QUEUE_CAPACITY'; end if;
  if (select count(*) from private.durable_jobs where workspace_id=workspace and actor_id=actor
      and kind='neural_media' and created_at>clock_timestamp()-interval '24 hours')>=20 then
    return 'MEDIA_DAILY_CAPACITY'; end if;
  return null;
end
$body$;
revoke all on function private.graph_media_admission_blocker(uuid,jsonb,jsonb) from public,anon,authenticated,service_role;

create function private.graph_media_hold_immutable() returns trigger
language plpgsql set search_path='' as $body$
begin
  if old.media_reservation_state<>'none' and (
    (old.media_wall_seconds_reserved,old.media_cpu_seconds_reserved,old.media_storage_bytes_reserved)
      is distinct from (new.media_wall_seconds_reserved,new.media_cpu_seconds_reserved,new.media_storage_bytes_reserved)
    or new.media_reservation_state='none') then
    raise exception 'Media reservation ceilings are immutable' using errcode='23505'; end if;
  if old.media_receipt_sha256 is not null and
    (old.media_output_bytes,old.media_receipt_sha256,old.media_settlement_fence,old.media_settled_at)
      is distinct from (new.media_output_bytes,new.media_receipt_sha256,new.media_settlement_fence,new.media_settled_at) then
    raise exception 'Media publication settlement is immutable' using errcode='23505'; end if;
  if old.media_storage_erased_at is not null and old.media_storage_erased_at is distinct from new.media_storage_erased_at then
    raise exception 'Erased media storage cannot be restored' using errcode='23505'; end if;
  if old.media_reservation_state in ('released','published') and new.media_reservation_state<>old.media_reservation_state then
    raise exception 'Settled media reservation state is immutable' using errcode='23505'; end if;
  return new;
end
$body$;
revoke all on function private.graph_media_hold_immutable() from public,anon,authenticated,service_role;
create trigger graph_media_hold_immutable before update on private.route_legs
  for each row execute function private.graph_media_hold_immutable();

-- Only the existing internal controller can consume a new exact media grant.
-- The prior admission function still creates the job, route decision and leg.
alter function public.submit_reviewed_graph_operation(uuid,uuid,uuid,text,text,text,boolean,jsonb,jsonb,jsonb,text,text,integer,integer)
  rename to submit_graph_operation_before_media_authorization;
alter function public.submit_graph_operation_before_media_authorization(uuid,uuid,uuid,text,text,text,boolean,jsonb,jsonb,jsonb,text,text,integer,integer)
  set schema private;
revoke all on function private.submit_graph_operation_before_media_authorization(uuid,uuid,uuid,text,text,text,boolean,jsonb,jsonb,jsonb,text,text,integer,integer)
  from public,anon,authenticated,service_role;
create function public.submit_reviewed_graph_operation(p_workspace uuid,p_id uuid,p_root uuid,p_node text,
  p_graph_digest text,p_decision text,p_consent boolean,p_sources jsonb,p_status jsonb,p_route jsonb,
  p_source text,p_caption_source text,p_seconds integer,p_delay integer)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare
  actor uuid:=auth.uid(); tree private.route_roots%rowtype; grant_row jsonb; graph jsonb; node jsonb;
  reason text; result jsonb; reservation jsonb; existing private.route_legs%rowtype;
begin
  if p_route is null then
    return private.submit_graph_operation_before_media_authorization(p_workspace,p_id,p_root,p_node,p_graph_digest,
      p_decision,p_consent,p_sources,p_status,p_route,p_source,p_caption_source,p_seconds,p_delay);
  end if;
  if auth.role() is distinct from 'service_role' or actor is null
    or not private.job_actor_allowed(p_workspace,actor) or p_consent is distinct from true then
    raise exception 'Exact media authorization must be consumed by the internal controller' using errcode='42501'; end if;
  select r.* into tree from private.route_roots r join private.durable_jobs j on j.id=r.root_id
    where r.root_id=p_root and j.workspace_id=p_workspace and j.actor_id=actor and r.graph_digest=p_graph_digest
      and r.graph_requested and r.stopped_at is null and r.expires_at>clock_timestamp() for update of r;
  if not found then raise exception 'Graph revision unavailable' using errcode='42501'; end if;
  perform pg_advisory_xact_lock(hashtextextended(p_id::text,0));
  grant_row:=private.graph_media_grant(p_root,p_node,p_id);
  if grant_row is null or grant_row->>'review_digest' is distinct from p_decision
    or grant_row->'selection'->'route' is distinct from p_route
    or grant_row->>'source_token' is distinct from p_source
    or grant_row->>'caption_source_token' is distinct from p_caption_source
    or grant_row->'seconds' is distinct from to_jsonb(p_seconds)
    or grant_row->'delay' is distinct from to_jsonb(p_delay)
    or grant_row->'status' is distinct from p_status then
    raise exception 'Exact media authorization binding changed' using errcode='42501'; end if;
  select * into existing from private.route_legs where id=p_id;
  if found then
    if existing.root_id is distinct from p_root or existing.graph_node is distinct from p_node
      or existing.media_reservation_state='none' or not exists(select 1 from private.route_decisions d
        where d.id=p_id and d.graph_authorization_digest=grant_row->>'grant_digest') then
      raise exception 'Media admission identity conflict' using errcode='23505'; end if;
    return public.read_graph_media_authorization(p_workspace,p_root,p_graph_digest,p_node,p_id,p_decision,
      p_route,p_source,p_caption_source,p_seconds,p_delay);
  end if;
  graph:=public.review_route_graph(p_workspace,p_root,false,null);
  select value into node from jsonb_array_elements(graph->'nodes') where value->>'id'=p_node;
  if node is null or node->'dependency_sources' is distinct from p_sources then
    raise exception 'Media dependencies changed' using errcode='23505'; end if;
  reason:=private.graph_media_admission_blocker(p_root,node,grant_row);
  if reason is not null then
    if reason like '%CAPACITY' or reason='MEDIA_WORKER_UNAVAILABLE' then
      raise exception '%',reason using errcode='55000';
    end if;
    raise exception '%',reason using errcode='42501';
  end if;
  -- Atomic device admission remains the existing worker claim. This lock also
  -- makes the enqueue-time availability recheck consistent with that claim.
  if not pg_try_advisory_xact_lock(hashtextextended(p_route->>'device',3901)) then
    raise exception 'MEDIA_DEVICE_CAPACITY' using errcode='55000'; end if;
  reservation:=grant_row->'resource_reservation';
  result:=private.submit_graph_operation_before_media_authorization(p_workspace,p_id,p_root,p_node,p_graph_digest,
    p_decision,p_consent,p_sources,p_status,p_route,p_source,p_caption_source,p_seconds,p_delay);
  update private.route_decisions set graph_authorization_digest=grant_row->>'grant_digest'
    where id=p_id and graph_review_digest=p_decision and graph_authorization_digest is null;
  if not found then raise exception 'Media authorization was not bound to admission' using errcode='23505'; end if;
  update private.route_legs set media_wall_seconds_reserved=(reservation->>'wall_seconds')::integer,
    media_cpu_seconds_reserved=(reservation->>'cpu_seconds')::integer,
    media_storage_bytes_reserved=(reservation->>'storage_bytes')::integer,media_reservation_state='reserved'
    where id=p_id and root_id=p_root and graph_node=p_node and media_reservation_state='none';
  if not found then raise exception 'Media resource reservation conflict' using errcode='23505'; end if;
  update private.route_roots set graph_media_requests_reserved=graph_media_requests_reserved+1,
    graph_media_wall_seconds_reserved=graph_media_wall_seconds_reserved+(reservation->>'wall_seconds')::integer,
    graph_media_cpu_seconds_reserved=graph_media_cpu_seconds_reserved+(reservation->>'cpu_seconds')::integer,
    graph_media_storage_bytes_reserved=graph_media_storage_bytes_reserved+(reservation->>'storage_bytes')::integer
    where root_id=p_root and graph_digest=p_graph_digest and stopped_at is null
      and graph_media_requests_reserved+1<=graph_media_request_limit
      and graph_media_wall_seconds_reserved+(reservation->>'wall_seconds')::integer<=graph_media_wall_seconds_limit
      and graph_media_cpu_seconds_reserved+(reservation->>'cpu_seconds')::integer<=graph_media_cpu_seconds_limit
      and graph_media_storage_bytes_reserved+(reservation->>'storage_bytes')::integer<=graph_media_storage_bytes_limit;
  if not found then raise exception 'MEDIA_ROOT_RESOURCE_CAPACITY' using errcode='55000'; end if;
  -- A replacement needs a distinct reviewed attempt and its own reservation.
  update private.durable_jobs set max_attempts=1 where id=p_id and kind='neural_media' and state='queued'
    and attempt=0 and effect_started_at is null and cancel_requested_at is null;
  if not found then raise exception 'Media attempt already started' using errcode='23505'; end if;
  return public.read_graph_media_authorization(p_workspace,p_root,p_graph_digest,p_node,p_id,p_decision,
    p_route,p_source,p_caption_source,p_seconds,p_delay);
end
$body$;
revoke all on function public.submit_reviewed_graph_operation(uuid,uuid,uuid,text,text,text,boolean,jsonb,jsonb,jsonb,text,text,integer,integer)
  from public,anon,authenticated,service_role;
grant execute on function public.submit_reviewed_graph_operation(uuid,uuid,uuid,text,text,text,boolean,jsonb,jsonb,jsonb,text,text,integer,integer)
  to authenticated,service_role;

alter function private.graph_node_auto_eligible(uuid,jsonb,boolean) rename to graph_node_auto_eligible_before_media;
revoke all on function private.graph_node_auto_eligible_before_media(uuid,jsonb,boolean) from public,anon,authenticated,service_role;
create function private.graph_node_auto_eligible(p_root uuid,p_node jsonb,p_tools_enabled boolean)
returns boolean language plpgsql security definer set search_path='' as $body$
begin
  if p_node->>'action' is distinct from 'media' then
    return private.graph_node_auto_eligible_before_media(p_root,p_node,p_tools_enabled); end if;
  if p_node->>'ready' is distinct from 'true' or p_node->>'job_id' is not null then return false; end if;
  return private.graph_media_admission_blocker(p_root,p_node,private.graph_media_grant(p_root,p_node->>'id')) is null;
end
$body$;
revoke all on function private.graph_node_auto_eligible(uuid,jsonb,boolean) from public,anon,authenticated,service_role;

alter function public.advance_reviewed_graph(uuid,uuid,bigint,uuid,boolean) rename to advance_graph_before_media;
alter function public.advance_graph_before_media(uuid,uuid,bigint,uuid,boolean) set schema private;
revoke all on function private.advance_graph_before_media(uuid,uuid,bigint,uuid,boolean) from public,anon,authenticated,service_role;
create function public.advance_reviewed_graph(p_id uuid,p_worker uuid,p_fence bigint,p_root uuid,p_tools_enabled boolean)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare
  result jsonb; context jsonb; payload jsonb; workspace uuid; actor uuid; tree private.route_roots%rowtype;
  graph jsonb; node jsonb; grant_row jsonb; reason text; accepted jsonb; admitted jsonb; waiting jsonb; blocked jsonb;
  prior_actor text:=current_setting('request.jwt.claim.sub',true);
  prior_role text:=current_setting('request.jwt.claim.role',true);
begin
  if auth.role() is distinct from 'service_role' then raise exception 'Service role required' using errcode='42501'; end if;
  result:=private.advance_graph_before_media(p_id,p_worker,p_fence,p_root,p_tools_enabled);
  admitted:=coalesce(result->'admitted','[]'::jsonb); waiting:=coalesce(result->'waiting','[]'::jsonb);
  blocked:=coalesce(result->'blocked','[]'::jsonb);
  context:=private.read_tool_workflow_context_impl(p_id,p_worker,p_fence);
  if context is null or context->>'id' is distinct from p_id::text
    or jsonb_typeof(context->'plan') is distinct from 'array' or jsonb_array_length(context->'plan')<>1
    or context->'plan'->0->>'tool' is distinct from 'graph_advance' then
    raise exception 'Internal graph controller lease required' using errcode='42501'; end if;
  payload:=(context->'plan'->0->>'input')::jsonb;
  if payload is distinct from jsonb_build_object('root',p_root) then
    raise exception 'Internal graph controller root changed' using errcode='42501'; end if;
  workspace:=(context->>'workspace_id')::uuid; actor:=(context->>'actor_id')::uuid;
  perform set_config('request.jwt.claim.sub',actor::text,true);
  perform set_config('request.jwt.claim.role','service_role',true);
  select r.* into tree from private.route_roots r join private.durable_jobs j on j.id=r.root_id
    where r.root_id=p_root and j.workspace_id=workspace and j.actor_id=actor
      and r.stopped_at is null and r.expires_at>clock_timestamp() for update of r;
  if found and private.job_actor_allowed(workspace,actor) then
    graph:=public.review_route_graph(workspace,p_root,false,null);
    if graph->>'state'='bound' and graph->>'graph_digest'=tree.graph_digest then
      for node in select value from jsonb_array_elements(graph->'nodes') loop
        if node->>'action' is distinct from 'media' or node->>'job_id' is not null
          or node->>'ready' is distinct from 'true' then continue; end if;
        grant_row:=private.graph_media_grant(p_root,node->>'id');
        reason:=private.graph_media_admission_blocker(p_root,node,grant_row);
        if reason is not null then
          if reason like '%CAPACITY' or reason='MEDIA_WORKER_UNAVAILABLE' then
            waiting:=waiting||jsonb_build_array(node->>'id');
          else blocked:=blocked||jsonb_build_array(node->>'id'); end if;
          continue;
        end if;
        begin
          accepted:=public.submit_reviewed_graph_operation(workspace,(grant_row->>'request_id')::uuid,p_root,
            node->>'id',tree.graph_digest,grant_row->>'review_digest',true,node->'dependency_sources',
            grant_row->'status',grant_row->'selection'->'route',grant_row->>'source_token',
            grant_row->>'caption_source_token',(grant_row->>'seconds')::integer,(grant_row->>'delay')::integer);
          admitted:=admitted||jsonb_build_array(jsonb_build_object('node',node->>'id','job_id',accepted->>'id'));
        exception when sqlstate '55000' or sqlstate '40001' then
          waiting:=waiting||jsonb_build_array(node->>'id');
        when sqlstate '42501' or sqlstate '23505' or sqlstate '22023' then
          if sqlerrm in ('Capacity reached','Registered media route unavailable') then
            waiting:=waiting||jsonb_build_array(node->>'id');
          else blocked:=blocked||jsonb_build_array(node->>'id'); end if;
        end;
      end loop;
    end if;
  end if;
  perform set_config('request.jwt.claim.sub',coalesce(prior_actor,''),true);
  perform set_config('request.jwt.claim.role',coalesce(prior_role,''),true);
  return result||jsonb_build_object('admitted',admitted,'waiting',waiting,'blocked',blocked);
exception when others then
  perform set_config('request.jwt.claim.sub',coalesce(prior_actor,''),true);
  perform set_config('request.jwt.claim.role',coalesce(prior_role,''),true);
  raise;
end
$body$;
revoke all on function public.advance_reviewed_graph(uuid,uuid,bigint,uuid,boolean) from public,anon,authenticated,service_role;
grant execute on function public.advance_reviewed_graph(uuid,uuid,bigint,uuid,boolean) to service_role;

-- Dispatch remains on the registered neural worker and its physical-device
-- allocation. A pure-operation grant can never satisfy this typed contract.
create function private.graph_media_dispatch_current(p_id uuid,p_worker uuid,p_fence bigint)
returns boolean language plpgsql security definer set search_path='' as $body$
declare job private.durable_jobs%rowtype; leg private.route_legs%rowtype;
  decision private.route_decisions%rowtype; tree private.route_roots%rowtype;
  media private.neural_media%rowtype; grant_row jsonb; definition jsonb; selection jsonb;
  current_sources jsonb; execution jsonb; expected_review jsonb; membership text; rules jsonb;
begin
  select * into job from private.durable_jobs where id=p_id and kind='neural_media'
    and state='running' and worker_id=p_worker and fence=p_fence
    and lease_until>clock_timestamp() and deadline>clock_timestamp() and cancel_requested_at is null
    and private.job_actor_allowed(workspace_id,actor_id);
  if not found then return false; end if;
  select * into leg from private.route_legs where id=p_id and graph_node is not null;
  if not found then return true; end if;
  select * into decision from private.route_decisions where id=p_id;
  if decision.graph_authorization_digest is null then return true; end if;
  select * into tree from private.route_roots where root_id=leg.root_id;
  grant_row:=private.graph_media_grant(leg.root_id,leg.graph_node,p_id);
  if tree.root_id is null or tree.graph_media_history_uncertain or grant_row is null
    or grant_row->>'schema' is distinct from 'thinkframe.graph-media-authorization.v1'
    or grant_row->>'grant_digest' is distinct from decision.graph_authorization_digest
    or grant_row->>'review_digest' is distinct from decision.graph_review_digest
    or not private.graph_authorization_current(leg.root_id,leg.graph_node,grant_row->>'grant_digest',
      grant_row->>'definition_digest',job.workspace_id,job.actor_id)
    or leg.media_reservation_state<>'reserved' or leg.media_storage_erased_at is not null
    or job.max_attempts<>1 or job.attempt<>1 then return false; end if;
  select value into definition from jsonb_array_elements(tree.graph_plan->'tasks') where value->>'id'=leg.graph_node;
  selection:=grant_row->'selection';
  select * into media from private.neural_media where id=p_id and expires_at>clock_timestamp();
  if not found or definition->>'action' is distinct from 'media'
    or media.route is distinct from selection->'route' or media.prompt is distinct from selection->>'prompt'
    or to_jsonb(media.seed) is distinct from selection->'seed'
    or media.source is distinct from nullif(selection->'source','null'::jsonb)
    or media.caption_source is distinct from nullif(selection->'caption','null'::jsonb)
    or definition->'prompt' is distinct from selection->'prompt'
    or definition->'seed' is distinct from selection->'seed'
    or media.route->>'family' is distinct from definition->>'family'
    or media.route->>'workspace' is distinct from job.workspace_id::text then return false; end if;
  expected_review:=jsonb_build_object('graph_digest',grant_row->>'graph_digest','node',leg.graph_node,
    'definition_digest',grant_row->>'definition_digest','sources',grant_row->'sources',
    'status',grant_row->'status','route',media.route,'source',grant_row->>'source_token',
    'caption_source',grant_row->>'caption_source_token','seconds',grant_row->'seconds','delay',grant_row->'delay');
  if decision.graph_operation_review is distinct from expected_review
    or leg.media_wall_seconds_reserved is distinct from (grant_row#>>'{resource_reservation,wall_seconds}')::integer
    or leg.media_cpu_seconds_reserved is distinct from (grant_row#>>'{resource_reservation,cpu_seconds}')::integer
    or leg.media_storage_bytes_reserved is distinct from (grant_row#>>'{resource_reservation,storage_bytes}')::integer
    or job.deadline>least(job.created_at+make_interval(secs=>(grant_row->>'seconds')::integer),
      (grant_row->>'expires_at')::timestamptz,tree.expires_at)
    or job.available_at is distinct from job.created_at+make_interval(secs=>(grant_row->>'delay')::integer)
    or not exists(select 1 from private.compute_allocations a where a.job_id=p_id and a.fence=p_fence
      and a.device=media.route->>'device' and a.identity=encode(sha256(convert_to(media.route::text,'UTF8')),'hex')) then
    return false; end if;
  select m.role::text into membership from public.workspace_members m where m.workspace_id=job.workspace_id
    and m.user_id=job.actor_id and m.status='active';
  select restrictions into rules from private.job_denials where workspace_id=job.workspace_id order by revision desc limit 1;
  if membership is null or coalesce(rules,'[]'::jsonb) @>
    jsonb_build_array(jsonb_build_object('role',membership,'kind','neural_media')) then return false; end if;
  begin
    current_sources:=private.graph_media_sources(job.workspace_id,job.actor_id,definition,
      grant_row->>'source_token',grant_row->>'caption_source_token');
    execution:=private.graph_media_execution_contract(media.route,media.prompt);
  exception when sqlstate '42501' or sqlstate '22023' then return false;
  end;
  return selection->'source' is not distinct from current_sources->'source'
    and selection->'caption' is not distinct from current_sources->'caption_source'
    and selection->'execution_contract' is not distinct from execution;
end
$body$;
revoke all on function private.graph_media_dispatch_current(uuid,uuid,bigint) from public,anon,authenticated,service_role;

alter function private.graph_operation_dispatch_current(uuid,uuid,bigint) rename to graph_operation_dispatch_before_media;
revoke all on function private.graph_operation_dispatch_before_media(uuid,uuid,bigint) from public,anon,authenticated,service_role;
create function private.graph_operation_dispatch_current(p_id uuid,p_worker uuid,p_fence bigint)
returns boolean language plpgsql security definer set search_path='' as $body$
begin
  if not private.graph_operation_dispatch_before_media(p_id,p_worker,p_fence) then return false; end if;
  if exists(select 1 from private.durable_jobs where id=p_id and kind='neural_media') then
    return private.graph_media_dispatch_current(p_id,p_worker,p_fence);
  end if;
  return true;
end
$body$;
revoke all on function private.graph_operation_dispatch_current(uuid,uuid,bigint) from public,anon,authenticated,service_role;

alter function public.neural_context(uuid,uuid,bigint) rename to neural_context_before_exact_media;
alter function public.neural_context_before_exact_media(uuid,uuid,bigint) set schema private;
revoke all on function private.neural_context_before_exact_media(uuid,uuid,bigint) from public,anon,authenticated,service_role;
create function public.neural_context(p_id uuid,p_worker uuid,p_fence bigint)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare context jsonb; leg private.route_legs%rowtype; grant_row jsonb; digest text;
begin
  if auth.role() is distinct from 'service_role' then raise exception 'Service role required' using errcode='42501'; end if;
  select * into leg from private.route_legs where id=p_id and graph_node is not null;
  if found then perform 1 from private.route_roots where root_id=leg.root_id for update; end if;
  context:=private.neural_context_before_exact_media(p_id,p_worker,p_fence);
  if context is null then return null; end if;
  select graph_authorization_digest into digest from private.route_decisions where id=p_id;
  if digest is null then return context; end if;
  grant_row:=private.graph_media_grant(leg.root_id,leg.graph_node,p_id);
  if grant_row is null or grant_row->>'grant_digest' is distinct from digest
    or not private.graph_media_dispatch_current(p_id,p_worker,p_fence) then return null; end if;
  return context||jsonb_build_object('graph_media_authorization',jsonb_build_object(
    'schema','thinkframe.graph-media-dispatch.v1','workspace_id',context->'workspace_id','actor_id',context->'actor_id',
    'root_id',leg.root_id,'node',leg.graph_node,'graph_digest',grant_row->>'graph_digest',
    'grant_digest',digest,'request_id',p_id,'decision',grant_row->>'review_digest','expires_at',grant_row->'expires_at',
    'source_sha256',grant_row#>'{selection,source_sha256}','caption_sha256',grant_row#>'{selection,caption_sha256}',
    'execution_contract',grant_row#>'{selection,execution_contract}'));
end
$body$;
revoke all on function public.neural_context(uuid,uuid,bigint) from public,anon,authenticated,service_role;
grant execute on function public.neural_context(uuid,uuid,bigint) to service_role;

-- The eight-argument contract is retained only for legacy direct operations.
-- An automatically admitted graph job must independently report the exact
-- input hashes and execution envelope in the nine-argument fenced publisher.
alter function public.publish_neural(uuid,uuid,bigint,jsonb,text,text,text,text) rename to publish_neural_before_exact_media;
alter function public.publish_neural_before_exact_media(uuid,uuid,bigint,jsonb,text,text,text,text) set schema private;
revoke all on function private.publish_neural_before_exact_media(uuid,uuid,bigint,jsonb,text,text,text,text)
  from public,anon,authenticated,service_role;
create function public.publish_neural(p_id uuid,p_worker uuid,p_fence bigint,p_route jsonb,
  p_bytes text,p_sha text,p_input text,p_caption_input text)
returns text language plpgsql security definer set search_path='' as $body$
declare root uuid; result text;
begin
  if auth.role() is distinct from 'service_role' then raise exception 'Service role required' using errcode='42501'; end if;
  select root_id into root from private.route_legs where id=p_id;
  if root is not null then perform 1 from private.route_roots where root_id=root for update; end if;
  if exists(select 1 from private.route_decisions where id=p_id and graph_authorization_digest is not null) then
    raise exception 'Exact graph media publication contract required' using errcode='42501'; end if;
  result:=private.publish_neural_before_exact_media(p_id,p_worker,p_fence,p_route,p_bytes,p_sha,p_input,p_caption_input);
  if result='SUCCEEDED' and root is not null then perform private.reconcile_graph_media_holds(root); end if;
  return result;
end
$body$;
create function public.publish_neural(p_id uuid,p_worker uuid,p_fence bigint,p_route jsonb,
  p_bytes text,p_sha text,p_input text,p_caption_input text,p_execution_contract jsonb)
returns text language plpgsql security definer set search_path='' as $body$
declare root uuid; context jsonb; authorization jsonb; result text; output_bytes integer;
begin
  if auth.role() is distinct from 'service_role' then raise exception 'Service role required' using errcode='42501'; end if;
  select root_id into root from private.route_legs where id=p_id and graph_node is not null;
  if root is null then raise exception 'Exact graph media attempt required' using errcode='42501'; end if;
  perform 1 from private.route_roots where root_id=root for update;
  context:=public.neural_context(p_id,p_worker,p_fence);
  if context is null then return 'LOST'; end if;
  authorization:=context->'graph_media_authorization';
  if authorization is null or authorization->>'request_id' is distinct from p_id::text
    or context->'route' is distinct from p_route
    or authorization->>'source_sha256' is distinct from p_input
    or authorization->>'caption_sha256' is distinct from p_caption_input
    or authorization->'execution_contract' is distinct from p_execution_contract then
    raise exception 'Media publication exceeds the exact authorization' using errcode='42501'; end if;
  if p_bytes is null or length(p_bytes)>699052 then raise exception 'Too large' using errcode='22023'; end if;
  output_bytes:=octet_length(decode(p_bytes,'base64'));
  if output_bytes not between 44 and (p_execution_contract->>'output_bytes')::integer then
    raise exception 'Media output exceeds authorized storage' using errcode='22023'; end if;
  result:=private.publish_neural_before_exact_media(p_id,p_worker,p_fence,p_route,p_bytes,p_sha,p_input,p_caption_input);
  if result='SUCCEEDED' then
    perform private.reconcile_graph_media_holds(root);
    if not exists(select 1 from private.route_legs where id=p_id and root_id=root
      and media_reservation_state='published' and media_output_bytes=output_bytes
      and media_receipt_sha256=p_sha and media_settlement_fence=p_fence and media_storage_erased_at is null) then
      raise exception 'Media receipt settlement conflict' using errcode='23505'; end if;
  end if;
  return result;
end
$body$;
revoke all on function public.publish_neural(uuid,uuid,bigint,jsonb,text,text,text,text),
  public.publish_neural(uuid,uuid,bigint,jsonb,text,text,text,text,jsonb) from public,anon,authenticated,service_role;
grant execute on function public.publish_neural(uuid,uuid,bigint,jsonb,text,text,text,text),
  public.publish_neural(uuid,uuid,bigint,jsonb,text,text,text,text,jsonb) to service_role;

create function private.mark_graph_media_unresolved() returns trigger
language plpgsql security definer set search_path='' as $body$
begin
  if new.kind='neural_media' and new.state in ('failed','cancelled','reconciliation_required') then
    update private.route_legs set media_reservation_state='unresolved'
      where id=new.id and media_reservation_state='reserved';
  end if;
  return new;
end
$body$;
revoke all on function private.mark_graph_media_unresolved() from public,anon,authenticated,service_role;
create trigger graph_media_unresolved_after_terminal after update of state on private.durable_jobs
  for each row when (old.state is distinct from new.state) execute function private.mark_graph_media_unresolved();

-- Take the same objective-first lock for existing user cancellation/deletion.
-- The delegated function retains its caller membership, source and consent
-- checks, and remains the single direct-media command implementation.
alter function private.neural_jobs_impl(uuid,text,uuid,jsonb,text,integer,boolean,text,text)
  rename to neural_jobs_before_exact_graph_media;
revoke all on function private.neural_jobs_before_exact_graph_media(uuid,text,uuid,jsonb,text,integer,boolean,text,text)
  from public,anon,authenticated,service_role;
create function private.neural_jobs_impl(p_workspace uuid,p_action text,p_id uuid,p_route jsonb,
  p_prompt text,p_seed integer,p_consent boolean,p_source text,p_caption_source text)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare root uuid; result jsonb;
begin
  if p_action in ('cancel','erase') and auth.uid() is not null and private.job_actor_allowed(p_workspace,auth.uid()) then
    select l.root_id into root from private.route_legs l join private.durable_jobs j on j.id=l.id
      where l.id=p_id and j.kind='neural_media' and j.workspace_id=p_workspace and j.actor_id=auth.uid();
    if root is not null then perform 1 from private.route_roots where root_id=root for update; end if;
  end if;
  result:=private.neural_jobs_before_exact_graph_media(p_workspace,p_action,p_id,p_route,p_prompt,p_seed,
    p_consent,p_source,p_caption_source);
  if root is not null then perform private.reconcile_graph_media_holds(root); end if;
  return result;
end
$body$;
revoke all on function private.neural_jobs_impl(uuid,text,uuid,jsonb,text,integer,boolean,text,text)
  from public,anon,authenticated,service_role;

create function private.erase_graph_media_payloads(p_root uuid,p_removed uuid default null,p_storage_object uuid default null)
returns integer language plpgsql security definer set search_path='' as $body$
declare tree private.route_roots%rowtype; entry jsonb; history jsonb:='[]'::jsonb;
  changed integer:=0; expired boolean; stamp timestamptz:=clock_timestamp();
begin
  select * into tree from private.route_roots where root_id=p_root for update nowait;
  if not found then return 0; end if;
  for entry in select value from jsonb_array_elements(tree.graph_authorizations) with ordinality ordered(value,ordinal)
    order by ordinal loop
    expired:=entry->>'action'='media' and entry->>'payload_erased_at' is null and (
      tree.expires_at<=stamp or (entry->>'expires_at')::timestamptz<=stamp
      or (p_removed is not null and (p_removed=p_root or entry->>'request_id'=p_removed::text
        or exists(select 1 from jsonb_array_elements(coalesce(entry->'sources','[]'::jsonb)) s
          where s->>'id'=p_removed::text)))
      or (p_storage_object is not null and (entry#>>'{selection,source,object}'=p_storage_object::text
        or entry#>>'{selection,caption,object}'=p_storage_object::text)));
    if expired then
      entry:=private.graph_media_erased_grant(entry,stamp); changed:=changed+1;
    end if;
    history:=history||jsonb_build_array(entry);
  end loop;
  if changed>0 then update private.route_roots set graph_authorizations=history where root_id=p_root; end if;
  return changed;
exception when lock_not_available then
  -- Storage or retention already owns its source row. Fail this mutation
  -- atomically rather than invert the objective-first publication lock order.
  raise exception 'Media graph publication is in progress; retry erasure' using errcode='40001';
end
$body$;
revoke all on function private.erase_graph_media_payloads(uuid,uuid,uuid) from public,anon,authenticated,service_role;

create function private.release_erased_graph_media_storage(p_id uuid) returns void
language plpgsql security definer set search_path='' as $body$
declare root uuid; leg private.route_legs%rowtype; released bigint;
begin
  select root_id into root from private.route_legs where id=p_id and media_reservation_state<>'none';
  if root is null then return; end if;
  perform 1 from private.route_roots where root_id=root for update nowait;
  if not found then return; end if;
  -- Preserve a valid publication receipt before the artifact is removed.
  perform private.reconcile_graph_media_holds(root);
  select * into leg from private.route_legs where id=p_id for update;
  if leg.media_storage_erased_at is not null then return; end if;
  released:=case when leg.media_reservation_state='released' then 0
    else coalesce(leg.media_output_bytes,leg.media_storage_bytes_reserved) end;
  update private.route_roots set graph_media_storage_bytes_reserved=graph_media_storage_bytes_reserved-released
    where root_id=root and graph_media_storage_bytes_reserved>=released;
  if not found then raise exception 'Erased media storage settlement conflict' using errcode='23505'; end if;
  update private.route_legs set media_storage_erased_at=clock_timestamp(),
    media_reservation_state=case when media_reservation_state in ('released','published')
      then media_reservation_state else 'unresolved' end where id=p_id;
exception when lock_not_available then
  raise exception 'Media graph publication is in progress; retry erasure' using errcode='40001';
end
$body$;
revoke all on function private.release_erased_graph_media_storage(uuid) from public,anon,authenticated,service_role;

create function private.erase_graph_media_before_source_delete() returns trigger
language plpgsql security definer set search_path='' as $body$
declare target uuid;
begin
  for target in select r.root_id from private.route_roots r
    where r.root_id=old.id or exists(select 1 from jsonb_array_elements(r.graph_authorizations) g
      where g->>'action'='media' and g->>'payload_erased_at' is null
        and (g->>'request_id'=old.id::text
          or exists(select 1 from jsonb_array_elements(coalesce(g->'sources','[]'::jsonb)) s where s->>'id'=old.id::text)))
    order by r.root_id loop
    perform private.erase_graph_media_payloads(target,old.id,null);
  end loop;
  perform private.release_erased_graph_media_storage(old.id);
  return old;
end
$body$;
revoke all on function private.erase_graph_media_before_source_delete() from public,anon,authenticated,service_role;
create trigger erase_graph_media_payloads_before_job_delete before delete on private.durable_jobs
  for each row execute function private.erase_graph_media_before_source_delete();
create trigger erase_graph_media_payloads_before_artifact_delete before delete on private.neural_media
  for each row execute function private.erase_graph_media_before_source_delete();

create function private.erase_graph_media_before_storage_change() returns trigger
language plpgsql security definer set search_path='' as $body$
declare target uuid;
begin
  if old.bucket_id='thinkframe-media' then
    if tg_op='UPDATE' and (old.id,old.version,old.name,old.bucket_id,old.owner_id,
        old.metadata->>'size',old.metadata->>'mimetype') is not distinct from
      (new.id,new.version,new.name,new.bucket_id,new.owner_id,new.metadata->>'size',new.metadata->>'mimetype') then
      return new;
    end if;
    for target in select r.root_id from private.route_roots r
      where exists(select 1 from jsonb_array_elements(r.graph_authorizations) g
        where g->>'action'='media' and g->>'payload_erased_at' is null
          and (g#>>'{selection,source,object}'=old.id::text or g#>>'{selection,caption,object}'=old.id::text))
      order by r.root_id loop
      perform private.erase_graph_media_payloads(target,null,old.id);
    end loop;
  end if;
  if tg_op='DELETE' then return old; end if;
  return new;
end
$body$;
revoke all on function private.erase_graph_media_before_storage_change() from public,anon,authenticated,service_role;
create trigger erase_graph_media_payloads_before_storage_change
  before delete or update of id,version,name,bucket_id,owner_id,metadata on storage.objects
  for each row execute function private.erase_graph_media_before_storage_change();

create function private.purge_expired_graph_media_payloads(p_limit integer) returns integer
language plpgsql security definer set search_path='' as $body$
declare target uuid; changed integer:=0;
begin
  if p_limit is null or p_limit not between 1 and 100 then raise exception 'Invalid retention batch' using errcode='22023'; end if;
  for target in select r.root_id from private.route_roots r where r.graph_requested
    and exists(select 1 from jsonb_array_elements(r.graph_authorizations) g where g->>'action'='media'
      and g->>'payload_erased_at' is null
      and ((g->>'expires_at')::timestamptz<=clock_timestamp() or r.expires_at<=clock_timestamp()))
    order by r.expires_at,r.root_id limit p_limit for update skip locked loop
    changed:=changed+private.erase_graph_media_payloads(target);
    perform private.reconcile_graph_media_holds(target);
  end loop;
  return changed;
end
$body$;
revoke all on function private.purge_expired_graph_media_payloads(integer) from public,anon,authenticated,service_role;

alter function public.purge_expired_local_ai_runs(integer) rename to purge_local_runs_before_graph_media;
alter function public.purge_local_runs_before_graph_media(integer) set schema private;
revoke all on function private.purge_local_runs_before_graph_media(integer) from public,anon,authenticated,service_role;
create function public.purge_expired_local_ai_runs(p_limit integer) returns integer
language plpgsql security definer set search_path='' as $body$
begin
  perform private.purge_expired_graph_media_payloads(p_limit);
  return private.purge_local_runs_before_graph_media(p_limit);
end
$body$;
revoke all on function public.purge_expired_local_ai_runs(integer) from public,anon,authenticated,service_role;
grant execute on function public.purge_expired_local_ai_runs(integer) to service_role;

alter function public.purge_expired_gemini_chats(integer) rename to purge_gemini_runs_before_graph_media;
alter function public.purge_gemini_runs_before_graph_media(integer) set schema private;
revoke all on function private.purge_gemini_runs_before_graph_media(integer) from public,anon,authenticated,service_role;
create function public.purge_expired_gemini_chats(p_limit integer) returns integer
language plpgsql security definer set search_path='' as $body$
begin
  perform private.purge_expired_graph_media_payloads(p_limit);
  return private.purge_gemini_runs_before_graph_media(p_limit);
end
$body$;
revoke all on function public.purge_expired_gemini_chats(integer) from public,anon,authenticated,service_role;
grant execute on function public.purge_expired_gemini_chats(integer) to service_role;

alter function public.review_route_graph(uuid,uuid,boolean,text) rename to review_route_graph_before_exact_media;
alter function public.review_route_graph_before_exact_media(uuid,uuid,boolean,text) set schema private;
revoke all on function private.review_route_graph_before_exact_media(uuid,uuid,boolean,text)
  from public,anon,authenticated,service_role;
create function public.review_route_graph(p_workspace uuid,p_root uuid,p_bind boolean default false,p_digest text default null)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare report jsonb; tree private.route_roots%rowtype; node jsonb; grant_row jsonb; nodes jsonb:='[]'::jsonb;
  current_grant boolean; revocable boolean; reason text; resource_wait boolean; resources jsonb;
begin
  report:=private.review_route_graph_before_exact_media(p_workspace,p_root,p_bind,p_digest);
  if report->>'state' not in ('review','bound') then return report; end if;
  perform private.reconcile_graph_media_holds(p_root);
  select r.* into strict tree from private.route_roots r join private.durable_jobs j on j.id=r.root_id
    where r.root_id=p_root and j.workspace_id=p_workspace and j.actor_id=auth.uid();
  for node in select value from jsonb_array_elements(report->'nodes') loop
    if node->>'action'='media' then
      grant_row:=private.graph_media_grant(p_root,node->>'id');
      current_grant:=grant_row is not null and private.graph_authorization_current(p_root,node->>'id',
        grant_row->>'grant_digest',grant_row->>'definition_digest',p_workspace,auth.uid());
      revocable:=grant_row is not null and grant_row->>'revoked_at' is null and grant_row->>'payload_erased_at' is null;
      reason:=null; resource_wait:=false;
      if node->>'ready'='true' and node->>'job_id' is null and report->>'state'='bound' then
        reason:=private.graph_media_admission_blocker(p_root,node,grant_row);
        resource_wait:=reason like '%CAPACITY' or reason='MEDIA_WORKER_UNAVAILABLE';
      end if;
      node:=node||jsonb_build_object('auto_authorized',current_grant,
        'auto_authorization_state',case when current_grant then 'authorized'
          when grant_row->>'revoked_at' is not null then 'revoked' else 'none' end,
        'grant_revocable',revocable,
        'authorization_required',reason is not null and not coalesce(resource_wait,false)
          and reason<>'MEDIA_ROOT_RECONCILIATION_REQUIRED',
        'resource_wait_reason',case when resource_wait then reason else null end,
        'media_authorization',case when grant_row is null then null else jsonb_build_object(
          'request_id',grant_row->>'request_id','review_digest',grant_row->>'review_digest',
          'grant_digest',grant_row->>'grant_digest','expires_at',grant_row->'expires_at',
          'resource_reservation',grant_row->'resource_reservation') end);
      if reason is not null and not coalesce(resource_wait,false) then
        node:=node||jsonb_build_object('blocked_reason',reason);
      end if;
    end if;
    nodes:=nodes||jsonb_build_array(node);
  end loop;
  resources:=jsonb_build_object(
    'requests',jsonb_build_object('unit','admissions','ceiling',tree.graph_media_request_limit,
      'reserved',tree.graph_media_requests_reserved,'remaining',greatest(0,tree.graph_media_request_limit-tree.graph_media_requests_reserved),
      'overcommitted',greatest(0,tree.graph_media_requests_reserved-tree.graph_media_request_limit)),
    'wall',jsonb_build_object('unit','seconds','ceiling',tree.graph_media_wall_seconds_limit,
      'reserved',tree.graph_media_wall_seconds_reserved,'remaining',greatest(0,tree.graph_media_wall_seconds_limit-tree.graph_media_wall_seconds_reserved),
      'overcommitted',greatest(0,tree.graph_media_wall_seconds_reserved-tree.graph_media_wall_seconds_limit)),
    'cpu',jsonb_build_object('unit','seconds','ceiling',tree.graph_media_cpu_seconds_limit,
      'reserved',tree.graph_media_cpu_seconds_reserved,'remaining',greatest(0,tree.graph_media_cpu_seconds_limit-tree.graph_media_cpu_seconds_reserved),
      'overcommitted',greatest(0,tree.graph_media_cpu_seconds_reserved-tree.graph_media_cpu_seconds_limit)),
    'storage',jsonb_build_object('unit','bytes','ceiling',tree.graph_media_storage_bytes_limit,
      'reserved',tree.graph_media_storage_bytes_reserved,'remaining',greatest(0,tree.graph_media_storage_bytes_limit-tree.graph_media_storage_bytes_reserved),
      'overcommitted',greatest(0,tree.graph_media_storage_bytes_reserved-tree.graph_media_storage_bytes_limit)),
    'verified_published_output_bytes',tree.graph_media_output_bytes,
    'history_uncertain',tree.graph_media_history_uncertain,'processing_usage_status',case
      when tree.graph_media_history_uncertain then 'historical_usage_unavailable' else 'reserved_ceiling' end,
    'actual_hardware_utilization',null);
  return report||jsonb_build_object('nodes',nodes,'media_resources',resources,'objective_state',case
    when tree.graph_media_history_uncertain then 'reconciliation_required' else report->>'objective_state' end);
end
$body$;
revoke all on function public.review_route_graph(uuid,uuid,boolean,text) from public,anon,authenticated,service_role;
grant execute on function public.review_route_graph(uuid,uuid,boolean,text) to authenticated;

commit;
