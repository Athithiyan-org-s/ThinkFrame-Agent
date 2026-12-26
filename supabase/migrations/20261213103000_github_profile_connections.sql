begin;
-- Dedicated application role. Never grant to PostgREST or Gemini workers.
create role thinkframe_github_broker nologin noinherit nosuperuser nocreatedb nocreaterole noreplication nobypassrls;
grant usage on schema private to thinkframe_github_broker;
create table private.github_profile_connections (
  workspace_id uuid not null references public.workspaces(id) on delete cascade,
  actor_id uuid not null references auth.users(id) on delete cascade,
  revision integer not null default 0,
  pending_hash text,
  pending_until timestamptz,
  credential_id uuid unique,
  login text,
  github_id bigint,
  public_repos integer,
  synced_at timestamptz,
  primary key (workspace_id,actor_id),
  check ((pending_hash is null)=(pending_until is null)),
  check ((credential_id is null)=(github_id is null))
);
alter table private.github_profile_connections enable row level security;
alter table private.github_profile_connections force row level security;
revoke all on private.github_profile_connections from public,anon,authenticated,service_role,thinkframe_github_broker;

create function private.github_profile_cleanup() returns trigger
language plpgsql security definer set search_path='' as $$
begin
  if old.credential_id is not null then
    delete from vault.secrets where id=old.credential_id;
  end if;
  return old;
end $$;
revoke all on function private.github_profile_cleanup() from public,anon,authenticated,service_role;
create trigger github_profile_removed after delete on private.github_profile_connections
for each row execute function private.github_profile_cleanup();

create function private.github_profile(p_workspace uuid,p_actor uuid,p_action text,p_version integer,
  p_state text,p_token text,p_profile jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare row_data private.github_profile_connections%rowtype; secret uuid;
begin
  if not pg_catalog.pg_has_role(session_user,'thinkframe_github_broker','member')
     or not private.job_actor_allowed(p_workspace,p_actor) then
    raise exception 'Forbidden' using errcode='42501';
  end if;
  perform pg_advisory_xact_lock(hashtextextended(p_workspace::text||p_actor::text,31));
  if p_action='start' then
    insert into private.github_profile_connections(workspace_id,actor_id)
      values(p_workspace,p_actor) on conflict do nothing;
  end if;
  select * into row_data from private.github_profile_connections
    where workspace_id=p_workspace and actor_id=p_actor for update;
  if p_action='status' and not found then
    return jsonb_build_object('revision',0);
  end if;
  if row_data.revision is null or (p_action not in ('status','consume') and
      p_version is distinct from row_data.revision) then
    raise exception 'Connection changed' using errcode='P0002';
  end if;
  if p_action='start' and row_data.credential_id is null and p_state ~ '^[a-f0-9]{64}$' then
    update private.github_profile_connections set pending_hash=p_state,
      pending_until=clock_timestamp()+interval '5 minutes',revision=revision+1
      where workspace_id=p_workspace and actor_id=p_actor returning * into row_data;
  elsif p_action='consume' and row_data.pending_hash=p_state and row_data.pending_until>clock_timestamp() then
    update private.github_profile_connections set pending_hash=null,pending_until=null,revision=revision+1
      where workspace_id=p_workspace and actor_id=p_actor returning * into row_data;
  elsif p_action='credential' and row_data.credential_id is not null then
    return (select jsonb_build_object('token',decrypted_secret,'github_id',row_data.github_id)
      from vault.decrypted_secrets where id=row_data.credential_id);
  elsif p_action in ('connect','sync') then
    if p_action='connect' and row_data.credential_id is null and length(p_token) between 20 and 255 then
      secret:=vault.create_secret(p_token);
    elsif p_action='sync' and row_data.github_id=(p_profile->>'id')::bigint then
      secret:=row_data.credential_id;
    else
      raise exception 'Invalid grant' using errcode='42501';
    end if;
    update private.github_profile_connections set credential_id=secret,login=p_profile->>'login',
      github_id=(p_profile->>'id')::bigint,public_repos=(p_profile->>'public_repos')::integer,
      synced_at=clock_timestamp(),revision=revision+1
      where workspace_id=p_workspace and actor_id=p_actor returning * into row_data;
  elsif p_action='disconnect' then
    delete from vault.secrets where id=row_data.credential_id;
    update private.github_profile_connections set credential_id=null,login=null,github_id=null,
      public_repos=null,synced_at=null,pending_hash=null,pending_until=null,revision=revision+1
      where workspace_id=p_workspace and actor_id=p_actor returning * into row_data;
  elsif p_action is distinct from 'status' then
    raise exception 'Grant unavailable' using errcode='42501';
  end if;
  return jsonb_build_object('revision',row_data.revision,'login',row_data.login,
    'public_repos',row_data.public_repos,'synced_at',row_data.synced_at);
end $$;
revoke all on function private.github_profile(uuid,uuid,text,integer,text,text,jsonb)
  from public,anon,authenticated,service_role;
grant execute on function private.github_profile(uuid,uuid,text,integer,text,text,jsonb) to thinkframe_github_broker;
commit;
