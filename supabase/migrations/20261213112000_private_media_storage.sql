begin;
insert into storage.buckets(id,name,public,file_size_limit,allowed_mime_types)
values ('thinkframe-media','thinkframe-media',false,33554432,
  array['image/png','image/jpeg','image/webp','video/mp4','video/webm','audio/wav','audio/mpeg']);
create table private.media_slots (
  path text primary key,
  workspace_id uuid not null references public.workspaces(id) on delete cascade,
  actor_id uuid not null references auth.users(id) on delete cascade,
  title text not null check(length(title) between 1 and 120),
  created_at timestamptz not null default clock_timestamp()
);
alter table private.media_slots enable row level security;
alter table private.media_slots force row level security;
revoke all on private.media_slots from public,anon,authenticated,service_role;
create index media_author on private.media_slots(workspace_id,actor_id);

create function private.media_allowed(p_path text,p_upload boolean)
returns boolean language sql stable security definer set search_path='' as $$
  select exists(select from private.media_slots s where s.path=p_path and s.actor_id=auth.uid()
    and private.job_actor_allowed(s.workspace_id,s.actor_id)
    and (not p_upload or s.created_at>now()-interval '10 minutes'))
$$;
revoke all on function private.media_allowed(text,boolean) from public,anon,authenticated,service_role;
grant execute on function private.media_allowed(text,boolean) to authenticated;
create policy thinkframe_media_write on storage.objects for insert to authenticated
  with check(bucket_id='thinkframe-media' and owner_id=auth.uid()::text and private.media_allowed(name,true));
create policy thinkframe_media_read on storage.objects for select to authenticated
  using(bucket_id='thinkframe-media' and owner_id=auth.uid()::text and private.media_allowed(name,false));
create policy thinkframe_media_remove on storage.objects for delete to authenticated
  using(bucket_id='thinkframe-media' and owner_id=auth.uid()::text and private.media_allowed(name,false));

create function private.media_library_impl(p_workspace uuid,p_title text,p_extension text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); target text;
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor) then
    raise exception 'Forbidden' using errcode='42501';
  end if;
  if p_title is not null then
    if p_extension is null or p_extension not in ('png','jpg','webp','mp4','webm','wav','mp3') then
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
create function public.media_library(p_workspace uuid,p_title text,p_extension text)
returns jsonb language sql security invoker set search_path='' as $$
  select private.media_library_impl(p_workspace,p_title,p_extension)
$$;
revoke all on function private.media_library_impl(uuid,text,text),public.media_library(uuid,text,text)
  from public,anon,authenticated,service_role;
grant execute on function private.media_library_impl(uuid,text,text),public.media_library(uuid,text,text) to authenticated;
commit;
