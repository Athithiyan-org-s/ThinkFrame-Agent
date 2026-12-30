-- Explicit Data API grants, hardened membership triggers, and stale invitation cleanup.
revoke all on public.profiles, public.organizations, public.workspaces, public.workspace_members, public.invitations from anon, public;
grant select, update on public.profiles to authenticated;
grant select, insert, update on public.organizations to authenticated;
grant select, insert, update on public.workspaces to authenticated;
grant select, update, delete on public.workspace_members to authenticated;
grant select, insert, update on public.invitations to authenticated;

create or replace function private.guard_workspace_member_changes()
returns trigger language plpgsql security definer set search_path = ''
as $$
declare actor_role text;
begin
  if (select auth.uid()) is null then
    if tg_op = 'DELETE' then return old; else return new; end if;
  end if;
  if tg_op = 'UPDATE' then
    if new.workspace_id is distinct from old.workspace_id or new.user_id is distinct from old.user_id then
      raise exception 'membership identity is immutable' using errcode = '42501';
    end if;
    if old.role = 'owner' then
      raise exception 'workspace owner membership is protected' using errcode = '42501';
    end if;
    if old.user_id = (select auth.uid()) then
      raise exception 'members cannot modify their own membership' using errcode = '42501';
    end if;
    select wm.role into actor_role from public.workspace_members wm
      where wm.workspace_id = old.workspace_id and wm.user_id = (select auth.uid()) and wm.status = 'active';
    if actor_role is null or actor_role not in ('owner','admin') then
      raise exception 'insufficient membership-management permission' using errcode = '42501';
    end if;
    if actor_role = 'admin' and (old.role = 'admin' or new.role in ('admin','owner')) then
      raise exception 'admins cannot manage or grant admin/owner roles' using errcode = '42501';
    end if;
    if new.role = 'owner' then
      raise exception 'owner role can only be created by workspace initialization' using errcode = '42501';
    end if;
    return new;
  elsif tg_op = 'DELETE' then
    if old.role = 'owner' then
      raise exception 'workspace owner membership is protected' using errcode = '42501';
    end if;
    select wm.role into actor_role from public.workspace_members wm
      where wm.workspace_id = old.workspace_id and wm.user_id = (select auth.uid()) and wm.status = 'active';
    if actor_role is null or actor_role not in ('owner','admin') or old.user_id = (select auth.uid()) then
      raise exception 'insufficient membership-management permission' using errcode = '42501';
    end if;
    if actor_role = 'admin' and old.role = 'admin' then
      raise exception 'admins cannot remove other admins' using errcode = '42501';
    end if;
    return old;
  end if;
  return new;
end;
$$;

create or replace function private.guard_invitation_updates()
returns trigger language plpgsql security definer set search_path = ''
as $$
begin
  if new.workspace_id is distinct from old.workspace_id
    or new.invited_email is distinct from old.invited_email
    or new.role is distinct from old.role
    or new.token_hash is distinct from old.token_hash
    or new.expires_at is distinct from old.expires_at
    or new.invited_by is distinct from old.invited_by then
    raise exception 'invitation fields are immutable' using errcode = '42501';
  end if;
  if old.status <> 'pending' or new.status not in ('revoked','accepted','expired') then
    raise exception 'invalid invitation status transition' using errcode = '42501';
  end if;
  if new.status in ('accepted','expired') and current_user <> 'postgres' then
    raise exception 'invitation state transition must use a trusted database operation' using errcode = '42501';
  end if;
  if new.status = 'revoked' and (select auth.uid()) is not null
    and not private.can_manage_invitation(old.workspace_id, old.role) then
    raise exception 'insufficient invitation-management permission' using errcode = '42501';
  end if;
  return new;
end;
$$;

create or replace function private.expire_existing_pending_invitation()
returns trigger language plpgsql security definer set search_path = ''
as $$
begin
  update public.invitations
  set status = 'expired'
  where workspace_id = new.workspace_id
    and invited_email = new.invited_email
    and status = 'pending'
    and expires_at <= now();
  return new;
end;
$$;

create trigger invitations_expire_before_insert
before insert on public.invitations
for each row execute function private.expire_existing_pending_invitation();

-- Token acceptance uses the current database email, not mutable JWT user_metadata.
create or replace function public.accept_workspace_invitation(invitation_token text)
returns uuid language plpgsql security definer set search_path = ''
as $$
declare
  v_user_id uuid := (select auth.uid());
  v_email text;
  v_workspace_id uuid;
  v_role text;
  v_status text;
  v_expires timestamptz;
  v_token_hash text;
begin
  if v_user_id is null or invitation_token is null or length(invitation_token) < 32 or length(invitation_token) > 512 then
    raise exception 'invalid invitation acceptance request' using errcode = '22023';
  end if;
  select lower(u.email) into v_email from auth.users u where u.id = v_user_id;
  if v_email is null then
    raise exception 'authenticated email is required' using errcode = '42501';
  end if;
  v_token_hash := encode(extensions.digest(convert_to(invitation_token, 'UTF8'), 'sha256'), 'hex');

  select i.workspace_id, i.role, i.status, i.expires_at
    into v_workspace_id, v_role, v_status, v_expires
    from public.invitations i
    where i.token_hash = v_token_hash
    for update;
  if not found then raise exception 'invitation not found' using errcode = 'P0002'; end if;
  if v_status <> 'pending' then raise exception 'invitation is no longer pending' using errcode = '22023'; end if;
  if v_expires <= now() then
    update public.invitations set status = 'expired' where token_hash = v_token_hash;
    raise exception 'invitation expired' using errcode = '22023';
  end if;
  if not exists (select 1 from public.invitations i where i.token_hash = v_token_hash and i.invited_email = v_email) then
    raise exception 'invitation email does not match authenticated user' using errcode = '42501';
  end if;

  insert into public.workspace_members(workspace_id,user_id,role,status,joined_at)
  values (v_workspace_id,v_user_id,v_role,'active',now());
  update public.invitations set status = 'accepted', accepted_at = now() where token_hash = v_token_hash;
  return v_workspace_id;
end;
$$;
revoke all on function public.accept_workspace_invitation(text) from public, anon;
grant execute on function public.accept_workspace_invitation(text) to authenticated;

-- Storage ownership metadata must agree with the path identity.
drop policy if exists workspace_files_insert_member_own_folder on storage.objects;
create policy workspace_files_insert_member_own_folder on storage.objects for insert to authenticated
with check (
  bucket_id = 'workspace-files'
  and array_length(storage.foldername(name),1) >= 2
  and (storage.foldername(name))[2] = (select auth.uid())::text
  and owner_id = (select auth.uid())::text
  and (select private.is_workspace_member((storage.foldername(name))[1]::uuid))
);

drop policy if exists workspace_files_update_owner_or_admin on storage.objects;
create policy workspace_files_update_owner_or_admin on storage.objects for update to authenticated
using (
  bucket_id = 'workspace-files'
  and array_length(storage.foldername(name),1) >= 2
  and (select private.is_workspace_member((storage.foldername(name))[1]::uuid))
  and ((storage.foldername(name))[2] = (select auth.uid())::text
    or (select private.can_manage_workspace((storage.foldername(name))[1]::uuid)))
)
with check (
  bucket_id = 'workspace-files'
  and array_length(storage.foldername(name),1) >= 2
  and owner_id = (select auth.uid())::text
  and (select private.is_workspace_member((storage.foldername(name))[1]::uuid))
  and ((storage.foldername(name))[2] = (select auth.uid())::text
    or (select private.can_manage_workspace((storage.foldername(name))[1]::uuid)))
);

-- Remove default PUBLIC execution on internal helper/trigger functions.
revoke all on all functions in schema private from public, anon;
grant execute on function private.is_workspace_member(uuid) to authenticated;
grant execute on function private.has_workspace_role(uuid,text[]) to authenticated;
grant execute on function private.is_organization_member(uuid) to authenticated;
grant execute on function private.can_create_workspace(uuid,text,uuid) to authenticated;
grant execute on function private.can_manage_workspace(uuid) to authenticated;
grant execute on function private.can_manage_member(uuid,uuid) to authenticated;
grant execute on function private.can_grant_workspace_role(uuid,text,uuid) to authenticated;
grant execute on function private.can_invite_role(uuid,text) to authenticated;
grant execute on function private.can_manage_invitation(uuid,text) to authenticated;
