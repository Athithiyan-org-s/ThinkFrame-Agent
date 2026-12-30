-- After neural_media, compute capacity and repaired storage formats.
begin;
alter table private.neural_media add column source jsonb;

-- Only current versions in the caller's private library can be selected.
create function private.vision_sources(w uuid,a uuid)
returns setof jsonb language sql security definer set search_path='' as $$
  select jsonb_build_object('path',s.path,'title',s.title,'mime',o.metadata->>'mimetype',
    'size',(o.metadata->>'size')::integer,'object',o.id,'version',o.version,
    'token',encode(sha256(convert_to(jsonb_build_array(s.path,o.id,o.version,o.metadata->>'size',
        o.metadata->>'mimetype')::text,'UTF8')),'hex'))
  from private.media_slots s join storage.objects o on o.name=s.path and o.owner_id=a::text
    and o.bucket_id='thinkframe-media' and o.version is not null
  where s.workspace_id=w and s.actor_id=a and private.job_actor_allowed(w,a)
    and (o.metadata->>'size')::bigint between 44 and 4194304
    and (split_part(s.path,'.',2),o.metadata->>'mimetype') in
      (('png','image/png'),('jpg','image/jpeg'),('webp','image/webp'),('bmp','image/bmp'),('mp4','video/mp4'))
  order by s.created_at desc limit 20
$$;
create function public.vision_library(p_workspace uuid)
returns jsonb language sql security definer set search_path='' as $$
  select coalesce(jsonb_agg(jsonb_build_object('title',x->>'title','mime',x->>'mime','size',x->'size',
      'token',x->>'token','object',x->>'object')),'[]'::jsonb)
    from private.vision_sources(p_workspace,auth.uid()) x
$$;
revoke all on function private.vision_sources(uuid,uuid),public.vision_library(uuid),
  public.neural_jobs(uuid,text,uuid,jsonb,text,integer,boolean) from public,anon,authenticated,service_role;
grant execute on function public.vision_library(uuid) to authenticated;
create function public.neural_jobs(p_workspace uuid,p_action text,p_id uuid,p_route jsonb,
  p_prompt text,p_seed integer,p_consent boolean,p_source text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare src jsonb; actor uuid:=auth.uid(); j private.durable_jobs%rowtype;
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor)
    or p_action is null or p_action not in ('submit','list','read','erase','cancel')
    or (p_id is null)<>(p_action='list') or p_consent is distinct from (p_action in ('submit','erase')) then
    raise exception 'Forbidden' using errcode='42501'; end if;
  if p_action='submit' then
    if p_route->>'family'='blip-vqa' then
      select x into src from private.vision_sources(p_workspace,actor) x where x->>'token'=p_source;
      if not found then raise exception 'Unavailable source' using errcode='42501'; end if;
    elsif p_source is not null then raise exception 'Unexpected source' using errcode='22023'; end if;
    if jsonb_typeof(p_route) is distinct from 'object'
      or p_route->>'workspace' is distinct from p_workspace::text
      or coalesce(p_route->>'family','') not in ('vits','musicgen','stable-diffusion','text-to-video','blip-vqa')
      or coalesce(p_route->>'digest','') !~ '^[a-f0-9]{64}$'
      or coalesce(p_route->>'device','') !~ '^(cpu|GPU-[a-f0-9-]{36})$'
      or (p_route-array['workspace','family','digest','device','model','revision','memory_mib'])<>'{}'::jsonb then
      raise exception 'Invalid deployment' using errcode='22023'; end if;
    perform pg_advisory_xact_lock(hashtextextended(p_id::text,0));
    perform pg_advisory_xact_lock(hashtextextended(p_workspace::text,36));
    select * into j from private.durable_jobs where id=p_id;
    if found then
      if (j.actor_id,j.workspace_id,j.kind) is distinct from (actor,p_workspace,'neural_media')
        or not exists(select from private.neural_media where id=p_id and route=p_route
          and source is not distinct from src and seed=p_seed and prompt=p_prompt and expires_at>clock_timestamp()) then
        raise exception 'Job conflict' using errcode='23505'; end if;
    else
      if (select count(*) from private.durable_jobs where workspace_id=p_workspace and kind='neural_media'
          and actor_id=actor and created_at>clock_timestamp()-interval '24 hours')>=20
        or exists(select from private.durable_jobs where workspace_id=p_workspace and actor_id=actor
          and kind='neural_media' and state in ('queued','running'))
        or (select count(*) from private.durable_jobs where workspace_id=p_workspace
          and kind='neural_media' and state in ('queued','running'))>=4 then
        raise exception 'Capacity reached' using errcode='22023'; end if;
      perform private.enqueue_durable_job_impl(p_id,p_workspace,actor,'neural_media',p_id,clock_timestamp()+interval '5 minutes',2);
      insert into private.neural_media(id,route,prompt,seed,source) values(p_id,p_route,p_prompt,p_seed,src);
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
      'error',q.error_code,'receipt',q.result,'data',case when p_action='read' and q.state='succeeded'
        then replace(encode(n.artifact,'base64'),E'\n','') end) order by q.created_at desc),'[]'::jsonb)
    from private.neural_media n join private.durable_jobs q on q.id=n.id
    where q.workspace_id=p_workspace and q.actor_id=actor and q.kind='neural_media' and n.expires_at>clock_timestamp()
      and (n.source is null or q.state<>'succeeded' or exists(
        select from private.vision_sources(p_workspace,actor) x where x=n.source))
      and (p_action not in ('read','submit') or q.id=p_id));
end $$;


revoke all on function public.neural_jobs(uuid,text,uuid,jsonb,text,integer,boolean,text) from public,anon,authenticated,service_role;
grant execute on function public.neural_jobs(uuid,text,uuid,jsonb,text,integer,boolean,text) to authenticated;
create or replace function public.neural_context(p_id uuid,p_worker uuid,p_fence bigint)
returns jsonb language sql security definer set search_path='' as $$
  select jsonb_build_object('workspace_id',q.workspace_id,'actor_id',q.actor_id,'id',q.id,
    'route',n.route,'prompt',n.prompt,'seed',n.seed,'source',n.source)
  from private.durable_jobs q join private.neural_media n on n.id=q.id
  where q.id=p_id and q.worker_id=p_worker and q.fence=p_fence and q.state='running' and q.kind='neural_media'
    and q.lease_until>clock_timestamp() and q.deadline>clock_timestamp() and q.cancel_requested_at is null
    and (n.source is null or exists(select from private.vision_sources(q.workspace_id,q.actor_id) x
      where x=n.source)) and n.expires_at>clock_timestamp() and private.job_actor_allowed(q.workspace_id,q.actor_id) for update of q
$$;
create or replace function public.publish_neural(p_id uuid,p_worker uuid,p_fence bigint,p_route jsonb,p_bytes text,p_sha text)
returns text language plpgsql security definer set search_path='' as $$
declare ctx jsonb; media bytea; mime text; result text;
begin
  ctx:=public.neural_context(p_id,p_worker,p_fence);
  if ctx is null or ctx->'route' is distinct from p_route then return 'LOST'; end if;
  if p_bytes is null or length(p_bytes)>699052 then raise exception 'Too large' using errcode='22023'; end if;
  media:=decode(p_bytes,'base64');
  mime:=case p_route->>'family' when 'blip-vqa' then 'text/plain' when 'stable-diffusion' then 'image/png' when 'text-to-video' then 'video/mp4' else 'audio/wav' end;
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
commit;
