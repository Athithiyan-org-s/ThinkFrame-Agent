begin;
create table private.workspace_library_versions (
  workspace_id uuid not null references public.workspaces(id) on delete cascade,
  actor_id uuid not null references auth.users(id) on delete cascade,
  id uuid not null,
  revision integer not null check (revision between 1 and 100),
  kind text not null check (kind in ('agent','workflow','artifact')),
  title text not null check (length(btrim(title)) between 1 and 100),
  project text not null check (length(btrim(project)) between 1 and 80),
  content jsonb not null check (jsonb_typeof(content)='object' and octet_length(content::text)<=32000),
  published boolean not null default false check (not published or kind in ('agent','workflow')),
  created_at timestamptz not null default clock_timestamp(),
  primary key (workspace_id,actor_id,id,revision)
);
create index library_scope on private.workspace_library_versions(workspace_id,kind,created_at desc);
alter table private.workspace_library_versions enable row level security;
alter table private.workspace_library_versions force row level security;
revoke all on private.workspace_library_versions from public,anon,authenticated,service_role;

-- Only an active author can write. Other members can read explicitly published
-- templates while the publisher retains an administrative role. Never run on import.
create function private.workspace_library_impl(p_workspace uuid,p_command jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  actor uuid:=auth.uid();
  operation text:=p_command->>'operation';
  category text:=p_command->>'kind';
  item uuid:=(p_command->>'id')::uuid;
  expected integer:=(p_command->>'revision')::integer;
  latest integer;
  result jsonb;
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor) then
    raise exception 'Forbidden' using errcode='42501';
  end if;
  if operation in ('browse','history','market') then
    select coalesce(jsonb_agg(to_jsonb(t) order by t.created_at desc),'[]'::jsonb) into result from (
      select v.* from private.workspace_library_versions v
      where v.workspace_id=p_workspace and v.kind=category and (
        (operation='market' and v.published and exists(
          select from public.workspace_members m where m.workspace_id=p_workspace and m.user_id=v.actor_id
            and m.status='active' and m.role in ('owner','admin')))
        or (operation='history' and v.actor_id=actor and v.id=item)
        or (operation='browse' and v.actor_id=actor and not exists(
          select from private.workspace_library_versions n where n.workspace_id=v.workspace_id
            and n.actor_id=actor and n.id=v.id and n.revision>v.revision)))
      order by v.created_at desc,v.id limit 30 offset coalesce((p_command->>'offset')::integer,0)
    ) t;
    return result;
  end if;
  if item is null or expected is null or category is null then
    raise exception 'Missing item' using errcode='22023';
  end if;
  perform pg_advisory_xact_lock(hashtextextended(p_workspace::text||actor::text,23));
  select coalesce(max(revision),0) into latest from private.workspace_library_versions
    where workspace_id=p_workspace and actor_id=actor and id=item;
  if latest<>expected or (latest>0 and not exists(
    select from private.workspace_library_versions where workspace_id=p_workspace and actor_id=actor
      and id=item and revision=latest and kind=category)) then
    raise exception 'Version conflict' using errcode='23505';
  end if;
  if operation='save' then
    if (select count(*) from private.workspace_library_versions
         where workspace_id=p_workspace and actor_id=actor)>=300 then
      raise exception 'Library limit' using errcode='22023';
    end if;
    insert into private.workspace_library_versions as v
      (workspace_id,actor_id,id,revision,kind,title,project,content)
      values (p_workspace,actor,item,latest+1,category,p_command->>'title',
        p_command->>'project',p_command->'content') returning to_jsonb(v) into result;
  elsif operation='delete' and latest>0 then
    delete from private.workspace_library_versions where workspace_id=p_workspace and actor_id=actor and id=item;
    return '[]'::jsonb;
  elsif operation in ('publish','withdraw') and latest>0 and category in ('agent','workflow') then
    if operation='publish' and not exists(select from public.workspace_members
      where workspace_id=p_workspace and user_id=actor and status='active' and role in ('owner','admin')) then
      raise exception 'Forbidden' using errcode='42501';
    end if;
    update private.workspace_library_versions set published=false
      where workspace_id=p_workspace and actor_id=actor and id=item and published;
    update private.workspace_library_versions as v set published=(operation='publish')
      where workspace_id=p_workspace and actor_id=actor and id=item and revision=latest
      returning to_jsonb(v) into result;
  else
    raise exception 'Invalid operation' using errcode='22023';
  end if;
  return jsonb_build_array(result);
end $$;
create function public.workspace_library(p_workspace uuid,p_command jsonb)
returns jsonb language sql security invoker set search_path='' as $$
  select private.workspace_library_impl(p_workspace,p_command)
$$;
revoke all on function public.workspace_library(uuid,jsonb),private.workspace_library_impl(uuid,jsonb)
  from public,anon,authenticated,service_role;
grant execute on function public.workspace_library(uuid,jsonb),private.workspace_library_impl(uuid,jsonb) to authenticated;
commit;
