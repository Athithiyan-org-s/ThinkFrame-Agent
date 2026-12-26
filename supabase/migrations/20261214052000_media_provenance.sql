-- Extend 51000. Keep private input digests out of generic durable job projections.
begin;
alter table private.neural_media add column source_sha256 text
  check(source_sha256 is null or (source is not null and source_sha256 ~ '^[a-f0-9]{64}$'));
alter function public.publish_neural(uuid,uuid,bigint,jsonb,text,text) set schema private;
revoke all on function private.publish_neural(uuid,uuid,bigint,jsonb,text,text)
 from public,anon,authenticated,service_role;
create function public.publish_neural(p_id uuid,p_worker uuid,p_fence bigint,p_route jsonb,
  p_bytes text,p_sha text,p_input text default null)
returns text language plpgsql security definer set search_path='' as $$
declare ctx jsonb; status text;
begin
  ctx:=public.neural_context(p_id,p_worker,p_fence);
  if ctx is null or ctx->'route' is distinct from p_route then return 'LOST'; end if;
  if (ctx->'source'->>'token' is null)<>(p_input is null) or p_input !~ '^[a-f0-9]{64}$' then
    raise exception 'Source digest required' using errcode='22023';
  end if;
  status:=private.publish_neural(p_id,p_worker,p_fence,p_route,p_bytes,p_sha);
  if status='SUCCEEDED' and p_input is not null then
    update private.neural_media set source_sha256=p_input where id=p_id and source=ctx->'source';
    if not found then raise exception 'Source changed' using errcode='23505'; end if;
  end if;
  return status;
end $$;
revoke all on function public.publish_neural(uuid,uuid,bigint,jsonb,text,text,text) from public,anon,authenticated,service_role;
grant execute on function public.publish_neural(uuid,uuid,bigint,jsonb,text,text,text) to service_role;
create or replace function public.neural_jobs(p_workspace uuid,p_action text,p_id uuid,p_route jsonb,
  p_prompt text,p_seed integer,p_consent boolean,p_source text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare src jsonb; actor uuid:=auth.uid(); j private.durable_jobs%rowtype;
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor)
    or p_action is null or p_action not in ('submit','list','read','erase','cancel')
    or (p_id is null)<>(p_action='list') or p_consent is distinct from (p_action in ('submit','erase')) then
    raise exception 'Forbidden' using errcode='42501'; end if;
  if p_action='submit' then
    if p_route->>'family' in ('blip-vqa','stable-edit','image-filter','audio-filter','video-frame','video-clip') then
      select x into src from private.vision_sources(p_workspace,actor) x where x->>'token'=p_source;
      if not found then raise exception 'Unavailable source' using errcode='42501'; end if;
    elsif p_source is not null then raise exception 'Unexpected source' using errcode='22023'; end if;
    if jsonb_typeof(p_route) is distinct from 'object'
      or p_route->>'workspace' is distinct from p_workspace::text
      or coalesce(p_route->>'family','') not in ('vits','musicgen','stable-diffusion','text-to-video','blip-vqa','stable-edit','image-filter','audio-filter','video-frame','video-clip')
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
      'error',q.error_code,'receipt',case when q.result is null then null else
         q.result||jsonb_build_object('source_token',n.source->>'token','source_sha256',n.source_sha256,
         'operation',case when n.route->>'model'='thinkframe-codec' then n.prompt else n.route->>'family' end) end,'data',case when p_action='read' and q.state='succeeded'
        then replace(encode(n.artifact,'base64'),E'\n','') end) order by q.created_at desc),'[]'::jsonb)
    from private.neural_media n join private.durable_jobs q on q.id=n.id
    where q.workspace_id=p_workspace and q.actor_id=actor and q.kind='neural_media' and n.expires_at>clock_timestamp()
      and (n.source is null or q.state<>'succeeded' or exists(
        select from private.vision_sources(p_workspace,actor) x where x=n.source))
      and (p_action not in ('read','submit') or q.id=p_id));
end $$;



-- Search the current authorized projections without retaining a second copy.
create function public.search_private_outputs(p_workspace uuid,p_query text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare available jsonb; terms tsquery;
begin
  if p_query is null or length(btrim(p_query)) not between 1 and 100 or octet_length(p_query)>400 then
    raise exception 'Invalid query' using errcode='22023'; end if;
  available:=public.neural_jobs(p_workspace,'list',null,null,null,null,false,null);
  terms:=plainto_tsquery('pg_catalog.simple',p_query);
  return (select coalesce(jsonb_agg(hit order by ts_rank(doc,terms) desc,seq),'[]') from (
    select v as hit,seq,to_tsvector('pg_catalog.simple',concat_ws(' ',n.source->>'title',
        n.route->>'family',n.route->>'model',n.prompt,case when n.route->>'family'='blip-vqa'
          then convert_from(n.artifact,'UTF8') end)) as doc
    from jsonb_array_elements(available) with ordinality t(v,seq)
      join private.neural_media n on n.id=(v->>'id')::uuid
    where v->>'state'='succeeded' and n.expires_at>clock_timestamp()
      and encode(sha256(n.artifact),'hex')=v#>>'{receipt,sha256}'
    ) hits where doc @@ terms);
end $$;
revoke all on function public.search_private_outputs(uuid,text) from public,anon,authenticated,service_role;
grant execute on function public.search_private_outputs(uuid,text) to authenticated;
commit;
