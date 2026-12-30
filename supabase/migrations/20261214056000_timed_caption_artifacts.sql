-- Phase 16: source-bound CTC timed captions in the existing private media ledger.
-- New forward migration; no model activation or hosted data changes.
begin;
create or replace function private.neural_jobs_impl(p_workspace uuid,p_action text,p_id uuid,p_route jsonb,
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
      and (n.source is null or q.state<>'succeeded' or exists(
        select from private.vision_sources(p_workspace,actor) x where x=n.source))
      and (n.caption_source is null or q.state<>'succeeded' or exists(
        select from private.vision_sources(p_workspace,actor) x where x=n.caption_source))
      and (p_action not in ('read','submit') or q.id=p_id));
end $$;


create or replace function private.publish_neural(p_id uuid,p_worker uuid,p_fence bigint,p_route jsonb,p_bytes text,p_sha text)
returns text language plpgsql security definer set search_path='' as $$
declare ctx jsonb; media bytea; mime text; result text;
begin
  ctx:=public.neural_context(p_id,p_worker,p_fence);
  if ctx is null or ctx->'route' is distinct from p_route then return 'LOST'; end if;
  if p_bytes is null or length(p_bytes)>699052 then raise exception 'Too large' using errcode='22023'; end if;
  media:=decode(p_bytes,'base64');
  mime:=case p_route->>'family' when 'blip-vqa' then 'text/plain' when 'video-understanding' then 'text/plain'
    when 'speech-caption-srt' then 'application/x-subrip' when 'speech-caption-vtt' then 'text/vtt'
    when 'image-filter' then 'image/png' when 'video-frame' then 'image/png'
    when 'video-clip' then 'video/mp4' when 'stable-edit' then 'image/png' when 'stable-diffusion' then 'image/png' when 'text-to-video' then 'video/mp4' else 'audio/wav' end;
  if encode(sha256(media),'hex') is distinct from p_sha or octet_length(media) not between 44 and 524288
    or (mime='image/png' and substring(media from 1 for 8)<>decode('89504e470d0a1a0a','hex'))
    or (mime='video/mp4' and substring(media from 5 for 4)<>convert_to('ftyp','UTF8'))
    or (mime='audio/wav' and (substring(media from 1 for 4)<>convert_to('RIFF','UTF8')
       or substring(media from 9 for 4)<>convert_to('WAVE','UTF8'))) then
    raise exception 'Invalid artifact' using errcode='22023'; end if;
  if mime in ('application/x-subrip','text/vtt') then
    if octet_length(media)>16384 or ctx->'source'->>'token' is null
      or position(E'\n' in convert_from(media,'UTF8'))=0
      or (mime='text/vtt' and split_part(convert_from(media,'UTF8'),E'\n',1)<>'WEBVTT')
      or (mime='application/x-subrip' and split_part(convert_from(media,'UTF8'),E'\n',1)<>'1')
      or position(' --> ' in convert_from(media,'UTF8'))=0 then
      raise exception 'Invalid timed caption artifact' using errcode='22023'; end if;
  end if;
  if mime='text/plain' then
    if octet_length(media)>8192 or ctx->'source'->>'token' is null
      or split_part(convert_from(media,'UTF8'),E'\n',1) is distinct from ('Source '||(ctx->'source'->>'token')) then
      raise exception 'Evidence mismatch' using errcode='22023'; end if;
  end if;
  if ctx->'source'->>'token' is not null then
    perform 1 from storage.objects o where o.bucket_id='thinkframe-media'
      and o.id=(ctx->'source'->>'object')::uuid and o.version=ctx->'source'->>'version'
      and o.owner_id=ctx->>'actor_id' and o.name=ctx->'source'->>'path' for share;
    if not found then return 'LOST'; end if;
  end if;
  result:=private.finish_durable_job_impl(p_id,p_worker,p_fence,'succeeded',
    jsonb_build_object('bytes',octet_length(media),'sha256',p_sha,'mime',mime,'model_digest',p_route->>'digest',
      'seed',ctx->'seed','revision',p_route->>'revision','device',p_route->>'device'),null);
  if result='SUCCEEDED' then
    update private.neural_media set artifact=media where id=p_id and artifact is null;
    if not found then raise exception 'Publication conflict' using errcode='23505'; end if;
  end if;
  return result;
end $$;


create or replace function public.search_private_outputs(p_workspace uuid,p_query text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare available jsonb; terms tsquery;
begin
  if p_query is null or length(btrim(p_query)) not between 1 and 100 or octet_length(p_query)>400 then
    raise exception 'Invalid query' using errcode='22023'; end if;
  available:=public.neural_jobs(p_workspace,'list',null,null,null,null,false,null);
  terms:=plainto_tsquery('pg_catalog.simple',p_query);
  return (select coalesce(jsonb_agg(hit order by ts_rank(doc,terms) desc,seq),'[]') from (
    select v as hit,seq,to_tsvector('pg_catalog.simple',concat_ws(' ',n.source->>'title',
        n.caption_source->>'title',n.route->>'family',n.route->>'model',n.prompt,
        case when n.route->>'family' in ('blip-vqa','video-understanding','speech-caption-srt','speech-caption-vtt')
          then convert_from(n.artifact,'UTF8') end)) as doc
    from jsonb_array_elements(available) with ordinality t(v,seq)
      join private.neural_media n on n.id=(v->>'id')::uuid
    where v->>'state'='succeeded' and n.expires_at>clock_timestamp()
      and encode(sha256(n.artifact),'hex')=v#>>'{receipt,sha256}'
    ) hits where doc @@ terms);
end $$;


revoke all on function private.neural_jobs_impl(uuid,text,uuid,jsonb,text,integer,boolean,text,text),
 private.publish_neural(uuid,uuid,bigint,jsonb,text,text) from public,anon,authenticated,service_role;
commit;
