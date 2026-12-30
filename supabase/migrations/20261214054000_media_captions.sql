-- Source-bound local captions and expanded offline media formats.
-- After 20261214053000_worker_pressure. No hosted data or activation.
begin;

update storage.buckets set allowed_mime_types=array(
  select distinct mime from unnest(coalesce(allowed_mime_types,'{}'::text[])||array[
    'audio/flac','audio/ogg','audio/mp4','video/x-matroska','text/vtt','application/x-subrip'
  ]) as t(mime) order by mime)
where id='thinkframe-media' and not public;

create or replace function private.media_library_impl(p_workspace uuid,p_title text,p_extension text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); target text;
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor) then
    raise exception 'Forbidden' using errcode='42501';
  end if;
  if p_title is not null then
    if p_extension is null or p_extension not in
      ('png','jpg','webp','bmp','mp4','webm','mov','mkv','wav','mp3','aiff','flac','ogg','m4a','srt','vtt') then
      raise exception 'Invalid format' using errcode='22023';
    end if;
    perform pg_advisory_xact_lock(hashtextextended(p_workspace::text||actor::text,33));
    delete from private.media_slots s where workspace_id=p_workspace and actor_id=actor
      and s.created_at<clock_timestamp()-interval '15 minutes'
      and not exists(select from storage.objects o where o.bucket_id='thinkframe-media' and o.name=s.path);
    if (select count(*) from private.media_slots where workspace_id=p_workspace and actor_id=actor)>=20 then
      raise exception 'Media limit reached' using errcode='22023';
    end if;
    target:=p_workspace::text||'/'||actor::text||'/'||gen_random_uuid()::text||'.'||p_extension;
    insert into private.media_slots(path,workspace_id,actor_id,title)
      values(target,p_workspace,actor,btrim(p_title));
  end if;
  return (select coalesce(jsonb_agg(to_jsonb(s) order by s.created_at desc),'[]'::jsonb)
    from private.media_slots s where s.workspace_id=p_workspace and s.actor_id=actor and
    ((target is not null and s.path=target) or (target is null and exists(
      select from storage.objects o where o.bucket_id='thinkframe-media' and o.name=s.path
        and o.owner_id=actor::text))));
end $$;

create or replace function private.vision_sources(w uuid,a uuid)
returns setof jsonb language sql security definer set search_path='' as $$
  select jsonb_build_object('path',s.path,'title',s.title,'mime',o.metadata->>'mimetype',
    'size',(o.metadata->>'size')::integer,'object',o.id,'version',o.version,
    'token',encode(sha256(convert_to(jsonb_build_array(s.path,o.id,o.version,o.metadata->>'size',
        o.metadata->>'mimetype')::text,'UTF8')),'hex'))
  from private.media_slots s join storage.objects o on o.name=s.path and o.owner_id=a::text
    and o.bucket_id='thinkframe-media' and o.version is not null
  where s.workspace_id=w and s.actor_id=a and private.job_actor_allowed(w,a)
    and (((o.metadata->>'mimetype') in ('text/vtt','application/x-subrip')
          and (o.metadata->>'size')::bigint between 1 and 65536)
      or ((o.metadata->>'mimetype') not in ('text/vtt','application/x-subrip')
          and (o.metadata->>'size')::bigint between 44 and 4194304))
    and (split_part(s.path,'.',2),o.metadata->>'mimetype') in
      (('png','image/png'),('jpg','image/jpeg'),('webp','image/webp'),('bmp','image/bmp'),
       ('mp4','video/mp4'),('webm','video/webm'),('mov','video/quicktime'),('mkv','video/x-matroska'),
       ('wav','audio/wav'),('mp3','audio/mpeg'),('aiff','audio/aiff'),('flac','audio/flac'),
       ('ogg','audio/ogg'),('m4a','audio/mp4'),('srt','application/x-subrip'),('vtt','text/vtt'))
  order by s.created_at desc limit 20
$$;

alter table private.neural_media add column caption_source jsonb;
alter table private.neural_media add column caption_sha256 text
  check(caption_sha256 is null or (caption_source is not null and caption_sha256 ~ '^[a-f0-9]{64}$'));

create function private.neural_jobs_impl(p_workspace uuid,p_action text,p_id uuid,p_route jsonb,
  p_prompt text,p_seed integer,p_consent boolean,p_source text,p_caption_source text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare src jsonb; captions jsonb; actor uuid:=auth.uid(); j private.durable_jobs%rowtype;
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor)
    or p_action is null or p_action not in ('submit','list','read','erase','cancel')
    or (p_id is null)<>(p_action='list') or p_consent is distinct from (p_action in ('submit','erase')) then
    raise exception 'Forbidden' using errcode='42501'; end if;
  if p_action='submit' then
    if p_route->>'family' in ('blip-vqa','stable-edit','image-filter','audio-filter','video-frame','video-clip','video-understanding') then
      select x into src from private.vision_sources(p_workspace,actor) x where x->>'token'=p_source;
      if not found then raise exception 'Unavailable source' using errcode='42501'; end if;
      if (case p_route->>'family'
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
         'audio-filter','video-frame','video-clip','video-understanding')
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

create or replace function public.neural_jobs(p_workspace uuid,p_action text,p_id uuid,p_route jsonb,
  p_prompt text,p_seed integer,p_consent boolean,p_source text)
returns jsonb language sql security definer set search_path='' as $$
  select private.neural_jobs_impl(p_workspace,p_action,p_id,p_route,p_prompt,p_seed,p_consent,p_source,null)
$$;
create function public.neural_jobs(p_workspace uuid,p_action text,p_id uuid,p_route jsonb,
  p_prompt text,p_seed integer,p_consent boolean,p_source text,p_caption_source text)
returns jsonb language sql security definer set search_path='' as $$
  select private.neural_jobs_impl(p_workspace,p_action,p_id,p_route,p_prompt,p_seed,p_consent,p_source,p_caption_source)
$$;

create or replace function public.neural_context(p_id uuid,p_worker uuid,p_fence bigint)
returns jsonb language sql security definer set search_path='' as $$
  select jsonb_build_object('workspace_id',q.workspace_id,'actor_id',q.actor_id,'id',q.id,
    'route',n.route,'prompt',n.prompt,'seed',n.seed,'source',n.source,'caption_source',n.caption_source)
  from private.durable_jobs q join private.neural_media n on n.id=q.id
  where q.id=p_id and q.worker_id=p_worker and q.fence=p_fence and q.state='running' and q.kind='neural_media'
    and q.lease_until>clock_timestamp() and q.deadline>clock_timestamp() and q.cancel_requested_at is null
    and (n.source is null or exists(select from private.vision_sources(q.workspace_id,q.actor_id) x
      where x=n.source))
    and (n.caption_source is null or exists(select from private.vision_sources(q.workspace_id,q.actor_id) x
      where x=n.caption_source))
    and n.expires_at>clock_timestamp() and private.job_actor_allowed(q.workspace_id,q.actor_id) for update of q
$$;

create or replace function private.publish_neural(p_id uuid,p_worker uuid,p_fence bigint,p_route jsonb,p_bytes text,p_sha text)
returns text language plpgsql security definer set search_path='' as $$
declare ctx jsonb; media bytea; mime text; result text;
begin
  ctx:=public.neural_context(p_id,p_worker,p_fence);
  if ctx is null or ctx->'route' is distinct from p_route then return 'LOST'; end if;
  if p_bytes is null or length(p_bytes)>699052 then raise exception 'Too large' using errcode='22023'; end if;
  media:=decode(p_bytes,'base64');
  mime:=case p_route->>'family' when 'blip-vqa' then 'text/plain' when 'video-understanding' then 'text/plain'
    when 'image-filter' then 'image/png' when 'video-frame' then 'image/png'
    when 'video-clip' then 'video/mp4' when 'stable-edit' then 'image/png' when 'stable-diffusion' then 'image/png' when 'text-to-video' then 'video/mp4' else 'audio/wav' end;
  if encode(sha256(media),'hex') is distinct from p_sha or octet_length(media) not between 44 and 524288
    or (mime='image/png' and substring(media from 1 for 8)<>decode('89504e470d0a1a0a','hex'))
    or (mime='video/mp4' and substring(media from 5 for 4)<>convert_to('ftyp','UTF8'))
    or (mime='audio/wav' and (substring(media from 1 for 4)<>convert_to('RIFF','UTF8')
       or substring(media from 9 for 4)<>convert_to('WAVE','UTF8'))) then
    raise exception 'Invalid artifact' using errcode='22023'; end if;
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

create function public.publish_neural(p_id uuid,p_worker uuid,p_fence bigint,p_route jsonb,
  p_bytes text,p_sha text,p_input text,p_caption_input text)
returns text language plpgsql security definer set search_path='' as $$
declare ctx jsonb; status text;
begin
  ctx:=public.neural_context(p_id,p_worker,p_fence);
  if ctx is null or ctx->'route' is distinct from p_route then return 'LOST'; end if;
  if (ctx->'source'->>'token' is null)<>(p_input is null)
      or (p_input is not null and p_input !~ '^[a-f0-9]{64}$')
      or (ctx->'caption_source'->>'token' is null)<>(p_caption_input is null)
      or (p_caption_input is not null and p_caption_input !~ '^[a-f0-9]{64}$') then
    raise exception 'Source digest required' using errcode='22023';
  end if;
  if p_caption_input is not null then
    perform 1 from storage.objects o where o.bucket_id='thinkframe-media'
      and o.id=(ctx->'caption_source'->>'object')::uuid
      and o.version=ctx->'caption_source'->>'version'
      and o.owner_id=ctx->>'actor_id' and o.name=ctx->'caption_source'->>'path' for share;
    if not found then return 'LOST'; end if;
  end if;
  if p_route->>'family' in ('blip-vqa','video-understanding') then
    if p_bytes is null or length(p_bytes)>10924
      or split_part(convert_from(decode(p_bytes,'base64'),'UTF8'),E'\n',2)
        is distinct from ('SHA-256 '||p_input) then
      raise exception 'Source evidence mismatch' using errcode='22023'; end if;
    if p_caption_input is not null and position(('Sidecar captions '||(ctx->'caption_source'->>'token')||
      ' · SHA-256 '||p_caption_input) in convert_from(decode(p_bytes,'base64'),'UTF8'))=0 then
      raise exception 'Caption evidence mismatch' using errcode='22023'; end if;
  end if;
  status:=private.publish_neural(p_id,p_worker,p_fence,p_route,p_bytes,p_sha);
  if status='SUCCEEDED' then
    update private.neural_media set source_sha256=p_input,caption_sha256=p_caption_input
      where id=p_id and source is not distinct from nullif(ctx->'source','null'::jsonb)
        and caption_source is not distinct from nullif(ctx->'caption_source','null'::jsonb);
    if not found then raise exception 'Source changed' using errcode='23505'; end if;
  end if;
  return status;
end $$;
create or replace function public.publish_neural(p_id uuid,p_worker uuid,p_fence bigint,p_route jsonb,
  p_bytes text,p_sha text,p_input text default null)
returns text language sql security definer set search_path='' as $$
  select public.publish_neural(p_id,p_worker,p_fence,p_route,p_bytes,p_sha,p_input,null)
$$;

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
        case when n.route->>'family' in ('blip-vqa','video-understanding')
          then convert_from(n.artifact,'UTF8') end)) as doc
    from jsonb_array_elements(available) with ordinality t(v,seq)
      join private.neural_media n on n.id=(v->>'id')::uuid
    where v->>'state'='succeeded' and n.expires_at>clock_timestamp()
      and encode(sha256(n.artifact),'hex')=v#>>'{receipt,sha256}'
    ) hits where doc @@ terms);
end $$;

create or replace function private.speech_jobs_impl(p_workspace uuid,p_action text,p_id uuid,p_path text,p_model text,p_consent boolean)
returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); o record; job private.durable_jobs%rowtype; expected_mime text;
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor) or p_action is null
    or p_action not in ('list','submit','cancel','erase') or (p_action<>'list' and p_id is null) then
    raise exception 'Forbidden' using errcode='42501';
  end if;
  if p_action='submit' then
    expected_mime:=case
      when p_path like '%.wav' then 'audio/wav'
      when p_path like '%.aiff' then 'audio/aiff'
      when p_path like '%.mp3' then 'audio/mpeg'
      when p_path like '%.flac' then 'audio/flac'
      when p_path like '%.ogg' then 'audio/ogg'
      when p_path like '%.m4a' then 'audio/mp4'
      when p_path like '%.mp4' then 'video/mp4'
      when p_path like '%.mov' then 'video/quicktime'
      when p_path like '%.webm' then 'video/webm'
      when p_path like '%.mkv' then 'video/x-matroska'
      else null end;
    if p_consent is distinct from true or p_model is null or p_model !~ '^[a-f0-9]{64}$'
      or p_path is null or p_path !~ '[.](wav|aiff|mp3|flac|ogg|m4a|mp4|mov|webm|mkv)$'
      or expected_mime is null then
      raise exception 'Invalid speech request' using errcode='22023'; end if;
    perform pg_advisory_xact_lock(hashtextextended(p_workspace::text||actor::text,313));
    select b.id,b.version into o from storage.objects b join private.media_slots s on s.path=b.name
      where s.workspace_id=p_workspace and s.actor_id=actor and b.owner_id=actor::text
      and b.bucket_id='thinkframe-media' and s.path=p_path and b.version is not null
      and b.metadata->>'mimetype'=expected_mime and (b.metadata->>'size')::bigint between 44 and 4194304;
    if not found then raise exception 'Media unavailable' using errcode='42501'; end if;
    if exists(select from private.durable_jobs where id=p_id) then
      if not exists(select from private.speech_jobs a join private.durable_jobs j using(id)
        where j.id=p_id and j.actor_id=actor and j.workspace_id=p_workspace and a.model=p_model
          and a.object_id=o.id and a.version=o.version and a.path=p_path and a.expires_at>clock_timestamp()) then
        raise exception 'Speech conflict' using errcode='23505';
      end if;
    else
      if (select count(*) from private.durable_jobs where actor_id=actor and workspace_id=p_workspace
          and kind='local_speech' and created_at>clock_timestamp()-interval '24 hours')>=20
        or exists(select from private.durable_jobs where actor_id=actor and workspace_id=p_workspace
          and kind='local_speech' and state in ('queued','running')) then
        raise exception 'Capacity reached' using errcode='22023';
      end if;
      perform private.enqueue_durable_job_impl(p_id,p_workspace,actor,'local_speech',p_id,
        clock_timestamp()+interval '3 minutes',2);
      insert into private.speech_jobs(id,path,object_id,version,model) values(p_id,p_path,o.id,o.version,p_model);
    end if;
  elsif p_action in ('cancel','erase') then
    select * into job from private.durable_jobs where id=p_id and kind='local_speech'
      and actor_id=actor and workspace_id=p_workspace for update;
    if not found then raise exception 'Forbidden' using errcode='42501'; end if;
    if p_action='cancel' then
      perform private.cancel_durable_job_impl(p_id,p_workspace);
    elsif p_consent is true and job.state not in ('queued','running') then
      delete from private.speech_jobs where id=p_id;
      update private.durable_jobs set result=null where id=p_id;
    else
      raise exception 'Cannot erase' using errcode='42501';
    end if;
  end if;
  return (select coalesce(jsonb_agg(jsonb_build_object('id',j.id,'actor_id',actor,'workspace_id',p_workspace,
      'path',a.path,'state',j.state,'expires_at',a.expires_at,'model',a.model,
      'text',case when j.state='succeeded' and private.speech_source(j.id) then j.result->>'text' end)
      order by j.created_at desc),'[]'::jsonb)
    from private.durable_jobs j join private.speech_jobs a using(id)
    where j.workspace_id=p_workspace and j.actor_id=actor and j.kind='local_speech' and a.expires_at>clock_timestamp());
end $$;

revoke all on function private.vision_sources(uuid,uuid),
  private.neural_jobs_impl(uuid,text,uuid,jsonb,text,integer,boolean,text,text),
  private.publish_neural(uuid,uuid,bigint,jsonb,text,text),
  public.neural_jobs(uuid,text,uuid,jsonb,text,integer,boolean,text),
  public.neural_jobs(uuid,text,uuid,jsonb,text,integer,boolean,text,text),
  public.publish_neural(uuid,uuid,bigint,jsonb,text,text,text),
  public.publish_neural(uuid,uuid,bigint,jsonb,text,text,text,text),
  public.neural_context(uuid,uuid,bigint),public.search_private_outputs(uuid,text)
  from public,anon,authenticated,service_role;
grant execute on function public.vision_library(uuid),public.neural_jobs(uuid,text,uuid,jsonb,text,integer,boolean,text),
  public.neural_jobs(uuid,text,uuid,jsonb,text,integer,boolean,text,text),public.search_private_outputs(uuid,text)
  to authenticated;
grant execute on function public.neural_context(uuid,uuid,bigint),
  public.publish_neural(uuid,uuid,bigint,jsonb,text,text,text),
  public.publish_neural(uuid,uuid,bigint,jsonb,text,text,text,text)
  to service_role;
commit;
