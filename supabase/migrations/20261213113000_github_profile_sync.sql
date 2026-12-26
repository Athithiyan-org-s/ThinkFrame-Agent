begin;
create role thinkframe_profile_sync nologin noinherit nosuperuser nocreatedb nocreaterole noreplication nobypassrls;
grant usage on schema private to thinkframe_profile_sync;
alter table private.github_profile_connections
  add column auto_sync boolean not null default false,
  add column due_at timestamptz,
  add column failures integer not null default 0 check (failures between 0 and 3),
  add column lease uuid,
  add column lease_until timestamptz;
create index github_profile_due on private.github_profile_connections(due_at) where auto_sync;
create index github_profile_owner on private.github_profile_connections(github_id) where auto_sync;

-- Every credential change invalidates outstanding leases and prior consent.
create function private.github_clear_sync() returns trigger
language plpgsql security invoker set search_path='' as $$
begin
  if new.credential_id is distinct from old.credential_id then
    new.auto_sync:=false;
    new.due_at:=null;
    new.lease:=null;
    new.lease_until:=null;
    new.failures:=0;
  end if;
  return new;
end $$;
revoke all on function private.github_clear_sync() from public,anon,authenticated,service_role;
create trigger reset_github_sync before update on private.github_profile_connections
  for each row execute function private.github_clear_sync();

create function private.github_schedule(p_workspace uuid,p_actor uuid,p_version integer,p_enabled boolean)
returns jsonb language plpgsql security definer set search_path='' as $$
declare c private.github_profile_connections%rowtype;
begin
  if not pg_catalog.pg_has_role(session_user,'thinkframe_github_broker','member')
     or not private.job_actor_allowed(p_workspace,p_actor) then
    raise exception 'Forbidden' using errcode='42501';
  end if;
  if p_enabled is not null then
    update private.github_profile_connections set auto_sync=p_enabled,
        due_at=case when p_enabled then clock_timestamp()+interval '1 hour' end,
        failures=0,lease=null,lease_until=null,revision=revision+1
      where actor_id=p_actor and workspace_id=p_workspace and credential_id is not null
        and revision=p_version returning * into c;
    if not found then raise exception 'Changed' using errcode='P0002'; end if;
  else
    select * into c from private.github_profile_connections
      where actor_id=p_actor and workspace_id=p_workspace;
  end if;
  return jsonb_build_object('auto_sync',coalesce(c.auto_sync,false),'failures',coalesce(c.failures,0));
end $$;
revoke all on function private.github_schedule(uuid,uuid,integer,boolean) from public,anon,authenticated,service_role;
grant execute on function private.github_schedule(uuid,uuid,integer,boolean) to thinkframe_github_broker;

create function private.claim_github_profile() returns jsonb
language plpgsql security definer set search_path='' as $$
declare c private.github_profile_connections%rowtype;
begin
  if not pg_catalog.pg_has_role(session_user,'thinkframe_profile_sync','member') then
    raise exception 'Forbidden' using errcode='42501';
  end if;
  select * into c from private.github_profile_connections
    where auto_sync and due_at<=clock_timestamp() and credential_id is not null
      and (lease_until is null or lease_until<=clock_timestamp())
      and private.job_actor_allowed(workspace_id,actor_id)
    order by due_at limit 1 for update skip locked;
  if not found then return null; end if;
  update private.github_profile_connections set lease=gen_random_uuid(),
    lease_until=clock_timestamp()+interval '45 seconds',due_at=clock_timestamp()+interval '1 hour'
    where actor_id=c.actor_id and workspace_id=c.workspace_id returning * into c;
  return (select jsonb_build_object('lease',c.lease,'id',c.github_id,'revision',c.revision,
    'token',decrypted_secret) from vault.decrypted_secrets where id=c.credential_id);
end $$;
create function private.finish_github_profile(p_lease uuid,p_revision integer,p_profile jsonb)
returns boolean language plpgsql security definer set search_path='' as $$
begin
  if not pg_catalog.pg_has_role(session_user,'thinkframe_profile_sync','member') then
    raise exception 'Forbidden' using errcode='42501';
  end if;
  update private.github_profile_connections set
    login=coalesce(p_profile->>'login',login),
    public_repos=coalesce((p_profile->>'public_repos')::int,public_repos),
    synced_at=case when p_profile is not null then clock_timestamp() else synced_at end,
    failures=case when p_profile is null then failures+1 else 0 end,
    auto_sync=(p_profile is not null or failures<2),lease=null,lease_until=null,
    revision=revision+1
    where auto_sync and revision=p_revision and lease=p_lease and lease_until>clock_timestamp()
      and private.job_actor_allowed(workspace_id,actor_id)
      and (p_profile is null or github_id=(p_profile->>'id')::bigint);
  return found;
end $$;
revoke all on function private.claim_github_profile(),private.finish_github_profile(uuid,integer,jsonb)
  from public,anon,authenticated,service_role;
grant execute on function private.claim_github_profile(),private.finish_github_profile(uuid,integer,jsonb)
  to thinkframe_profile_sync;

-- A signed push can only advance an opted-in public profile read. It cannot
-- execute a workflow, inject prompt content or change a connection.
create table private.github_push_digests (
  digest text primary key check(digest ~ '^[0-9a-f]{64}$'),
  expires_at timestamptz not null default clock_timestamp()+interval '1 day'
);
alter table private.github_push_digests enable row level security;
alter table private.github_push_digests force row level security;
revoke all on private.github_push_digests from public,anon,authenticated,service_role;
create function private.github_wake(p_github_id bigint,p_digest text) returns void
language plpgsql security definer set search_path='' as $$
begin
  if not pg_catalog.pg_has_role(session_user,'thinkframe_github_broker','member') then
    raise exception 'Forbidden' using errcode='42501';
  end if;
  delete from private.github_push_digests where expires_at<=clock_timestamp();
  insert into private.github_push_digests(digest) values(p_digest) on conflict do nothing;
  if not found then return; end if;
  update private.github_profile_connections set due_at=clock_timestamp()
    where github_id=p_github_id and auto_sync and lease is null and failures=0
      and synced_at<clock_timestamp()-interval '15 minutes'
      and private.job_actor_allowed(workspace_id,actor_id);
end $$;
revoke all on function private.github_wake(bigint,text) from public,anon,authenticated,service_role;
grant execute on function private.github_wake(bigint,text) to thinkframe_github_broker;
commit;
