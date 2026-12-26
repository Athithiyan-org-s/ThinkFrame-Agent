-- Additional private formats; preserve original owner, object version, quota,
-- cancellation and transcript retention. No bucket exposure or hosted adapter.
begin;
update storage.buckets set allowed_mime_types=array(
  select distinct mime from unnest(allowed_mime_types||array['image/bmp','audio/aiff','video/quicktime']) as t(mime)
  order by mime)
  where id='thinkframe-media' and not public;
create or replace function private.media_library_impl(p_workspace uuid,p_title text,p_extension text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); target text;
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor) then
    raise exception 'Forbidden' using errcode='42501';
  end if;
  if p_title is not null then
    if p_extension is null or p_extension not in ('png','jpg','webp','bmp','mp4','webm','mov','wav','mp3','aiff') then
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

create or replace function private.speech_jobs_impl(p_workspace uuid,p_action text,p_id uuid,p_path text,p_model text,p_consent boolean)
returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); o record; job private.durable_jobs%rowtype;
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor) or p_action is null
    or p_action not in ('list','submit','cancel','erase') or (p_action<>'list' and p_id is null) then
    raise exception 'Forbidden' using errcode='42501';
  end if;
  if p_action='submit' then
    if p_consent is distinct from true or p_model is null or p_model !~ '^[a-f0-9]{64}$'
      or p_path is null or p_path !~ '[.](wav|aiff)$' then raise exception 'Invalid speech request' using errcode='22023'; end if;
    perform pg_advisory_xact_lock(hashtextextended(p_workspace::text||actor::text,313));
    select b.id,b.version into o from storage.objects b join private.media_slots s on s.path=b.name
      where s.workspace_id=p_workspace and s.actor_id=actor and b.owner_id=actor::text
      and b.bucket_id='thinkframe-media' and s.path=p_path and b.version is not null
      and b.metadata->>'mimetype'=case when p_path like '%.aiff' then 'audio/aiff' else 'audio/wav' end and (b.metadata->>'size')::bigint between 44 and 4194304;
    if not found then raise exception 'Audio unavailable' using errcode='42501'; end if;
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
      -- Preserve the admission until expiry. Erasure does not refund capacity.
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

commit;
