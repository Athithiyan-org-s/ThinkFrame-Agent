-- A public researcher identifier is attribution only. No provider token is stored.
begin;
create role thinkframe_orcid_broker nologin noinherit nosuperuser nocreatedb
  nocreaterole noreplication nobypassrls;
grant usage on schema private to thinkframe_orcid_broker;

create table private.researcher_identity (
  workspace_id uuid not null references public.workspaces(id) on delete cascade,
  actor_id uuid not null references auth.users(id) on delete cascade,
  revision integer not null default 0 check (revision >= 0),
  pending_hash text check (pending_hash ~ '^[0-9a-f]{64}$'),
  pending_until timestamptz,
  researcher text check (researcher ~ '^[0-9]{4}-[0-9]{4}-[0-9]{4}-[0-9]{3}[0-9X]$'),
  linked_at timestamptz,
  primary key (workspace_id,actor_id),
  check ((pending_hash is null)=(pending_until is null)),
  check ((researcher is null)=(linked_at is null)),
  check (researcher is null or pending_hash is null)
);
alter table private.researcher_identity enable row level security;
alter table private.researcher_identity force row level security;
revoke all on private.researcher_identity from public,anon,authenticated,service_role,thinkframe_orcid_broker;

create function private.orcid_identity(p_workspace uuid,p_actor uuid,p_action text,p_version integer,
  p_hash text,p_researcher text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare r private.researcher_identity%rowtype;
begin
  if not pg_has_role(session_user,'thinkframe_orcid_broker','member')
     or private.job_actor_allowed(p_workspace,p_actor) is not true then
    raise exception 'Forbidden' using errcode='42501';
  end if;
  if p_action='start' then
    insert into private.researcher_identity(workspace_id,actor_id)
      values(p_workspace,p_actor) on conflict do nothing;
  end if;
  select * into r from private.researcher_identity
    where workspace_id=p_workspace and actor_id=p_actor for update;
  if not found and p_action='status' then
    return jsonb_build_object('revision',0);
  end if;
  if r.revision is null or (p_action not in ('status','consume') and p_version is distinct from r.revision) then
    raise exception 'Connection changed' using errcode='P0002';
  end if;
  if p_action='start' and r.researcher is null and p_hash is not null then
    update private.researcher_identity set pending_hash=p_hash,
      pending_until=clock_timestamp()+interval '5 minutes',revision=revision+1
      where workspace_id=p_workspace and actor_id=p_actor returning * into r;
  elsif p_action='consume' and r.pending_hash=p_hash and r.pending_until>clock_timestamp() then
    update private.researcher_identity set pending_hash=null,pending_until=null,revision=revision+1
      where workspace_id=p_workspace and actor_id=p_actor returning * into r;
  elsif p_action='connect' and r.researcher is null and r.pending_hash is null and p_researcher is not null then
    update private.researcher_identity set researcher=p_researcher,linked_at=clock_timestamp(),revision=revision+1
      where workspace_id=p_workspace and actor_id=p_actor returning * into r;
  elsif p_action='disconnect' then
    update private.researcher_identity set researcher=null,linked_at=null,pending_hash=null,
      pending_until=null,revision=revision+1 where workspace_id=p_workspace and actor_id=p_actor returning * into r;
  elsif p_action is distinct from 'status' then
    raise exception 'Invalid connection operation' using errcode='42501';
  end if;
  if p_action in ('connect','disconnect') then
    insert into public.audit_events(actor_user_id,workspace_id,event_type,metadata)
      values(p_actor,p_workspace,'integration.orcid.'||p_action,jsonb_build_object('revision',r.revision));
  end if;
  return jsonb_build_object('revision',r.revision,'researcher',r.researcher,'linked_at',r.linked_at);
end $$;
revoke all on function private.orcid_identity(uuid,uuid,text,integer,text,text)
  from public,anon,authenticated,service_role;
grant execute on function private.orcid_identity(uuid,uuid,text,integer,text,text) to thinkframe_orcid_broker;
commit;
