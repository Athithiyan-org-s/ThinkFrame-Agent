-- One-use, caller-bound continuation grants for public ORCID works pages.
-- The HMAC payload is verified in Python; this table prevents cursor replay.
begin;

create table private.orcid_work_cursors (
  cursor_hash text primary key check (cursor_hash ~ '^[0-9a-f]{64}$'),
  workspace_id uuid not null,
  actor_id uuid not null,
  identity_revision integer not null check (identity_revision >= 0),
  expires_at timestamptz not null,
  consumed_at timestamptz,
  created_at timestamptz not null default clock_timestamp(),
  foreign key (workspace_id,actor_id)
    references private.researcher_identity(workspace_id,actor_id) on delete cascade,
  check (consumed_at is null or consumed_at <= expires_at)
);
create index orcid_work_cursors_expiry_idx
  on private.orcid_work_cursors(expires_at);

alter table private.orcid_work_cursors enable row level security;
alter table private.orcid_work_cursors force row level security;
revoke all on private.orcid_work_cursors from public,anon,authenticated,service_role,thinkframe_orcid_broker;

create function private.orcid_work_cursor(
  p_workspace uuid,p_actor uuid,p_action text,p_revision integer,p_hash text,p_expires_at timestamptz
) returns boolean
language plpgsql security definer set search_path='' as $$
begin
  if not pg_has_role(session_user,'thinkframe_orcid_broker','member')
     or private.job_actor_allowed(p_workspace,p_actor) is not true then
    raise exception 'Forbidden' using errcode='42501';
  end if;
  if p_revision is null or p_revision<0 or p_hash is null
     or p_hash !~ '^[0-9a-f]{64}$' or p_expires_at is null then
    raise exception 'Invalid continuation' using errcode='22023';
  end if;

  if p_action='issue' then
    if p_expires_at<=clock_timestamp()
       or p_expires_at>clock_timestamp()+interval '15 minutes' then
      raise exception 'Invalid continuation expiry' using errcode='22023';
    end if;
    delete from private.orcid_work_cursors
      where expires_at<clock_timestamp()-interval '1 day';
    insert into private.orcid_work_cursors(
      cursor_hash,workspace_id,actor_id,identity_revision,expires_at
    ) values(p_hash,p_workspace,p_actor,p_revision,p_expires_at)
      on conflict(cursor_hash) do nothing;
    return found;
  elsif p_action='consume' then
    update private.orcid_work_cursors set consumed_at=clock_timestamp()
      where cursor_hash=p_hash and workspace_id=p_workspace and actor_id=p_actor
        and identity_revision=p_revision and expires_at=p_expires_at
        and expires_at>clock_timestamp() and consumed_at is null;
    return found;
  end if;
  raise exception 'Invalid continuation action' using errcode='22023';
end $$;

revoke all on function private.orcid_work_cursor(uuid,uuid,text,integer,text,timestamptz)
  from public,anon,authenticated,service_role;
grant execute on function private.orcid_work_cursor(uuid,uuid,text,integer,text,timestamptz)
  to thinkframe_orcid_broker;
commit;
