-- Identity and workspace foundation. All tenant access is enforced by PostgreSQL RLS.
create schema if not exists private;
revoke all on schema private from public, anon;
grant usage on schema private to authenticated;

create extension if not exists pgcrypto with schema extensions;

create table public.profiles (
  user_id uuid primary key references auth.users(id) on delete cascade,
  display_name text check (display_name is null or length(display_name) <= 120),
  avatar_path text,
  preferences jsonb not null default '{}'::jsonb check (jsonb_typeof(preferences) = 'object'),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table public.organizations (
  id uuid primary key default gen_random_uuid(),
  name text not null check (length(trim(name)) between 1 and 160),
  slug text not null unique check (slug ~ '^[a-z0-9]+(-[a-z0-9]+)*$' and length(slug) between 2 and 80),
  created_by uuid not null references auth.users(id) on delete cascade,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table public.workspaces (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid references public.organizations(id) on delete cascade,
  name text not null check (length(trim(name)) between 1 and 160),
  kind text not null check (kind in ('personal', 'organization')),
  created_by uuid not null references auth.users(id) on delete cascade,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint workspaces_kind_org_consistency check (
    (kind = 'personal' and organization_id is null)
    or (kind = 'organization' and organization_id is not null)
  )
);

create unique index workspaces_one_org_workspace on public.workspaces(organization_id) where kind = 'organization';
create index workspaces_created_by_idx on public.workspaces(created_by);
create index workspaces_org_idx on public.workspaces(organization_id);

create table public.workspace_members (
  id uuid primary key default gen_random_uuid(),
  workspace_id uuid not null references public.workspaces(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  role text not null check (role in ('owner', 'admin', 'manager', 'member', 'viewer')),
  status text not null default 'active' check (status in ('active', 'pending', 'suspended', 'revoked')),
  joined_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint workspace_members_unique unique (workspace_id, user_id),
  constraint workspace_members_active_joined check (status <> 'active' or joined_at is not null)
);
create index workspace_members_user_status_idx on public.workspace_members(user_id, status);
create index workspace_members_workspace_role_status_idx on public.workspace_members(workspace_id, role, status);

create table public.invitations (
  id uuid primary key default gen_random_uuid(),
  workspace_id uuid not null references public.workspaces(id) on delete cascade,
  invited_email text not null check (invited_email = lower(trim(invited_email)) and invited_email ~* '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$'),
  role text not null check (role in ('admin', 'manager', 'member', 'viewer')),
  token_hash text not null unique check (token_hash ~ '^[a-f0-9]{64}$'),
  expires_at timestamptz not null,
  status text not null default 'pending' check (status in ('pending', 'accepted', 'expired', 'revoked')),
  invited_by uuid not null references auth.users(id) on delete cascade,
  accepted_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint invitations_expiry_after_creation check (expires_at > created_at),
  constraint invitations_accepted_timestamp check (status <> 'accepted' or accepted_at is not null)
);
create index invitations_workspace_status_expiry_idx on public.invitations(workspace_id, status, expires_at);
create index invitations_email_idx on public.invitations(invited_email);
create unique index invitations_one_pending_email_workspace on public.invitations(workspace_id, invited_email) where status = 'pending';

-- Authorization helpers are not exposed through the Data API. They use SECURITY DEFINER
-- only to avoid recursive membership RLS evaluation; search_path is pinned and objects qualified.
create or replace function private.is_workspace_member(p_workspace_id uuid)
returns boolean language sql stable security definer set search_path = ''
as $$
  select exists (
    select 1 from public.workspace_members wm
    where wm.workspace_id = p_workspace_id
      and wm.user_id = (select auth.uid())
      and wm.status = 'active'
  );
$$;

create or replace function private.has_workspace_role(p_workspace_id uuid, p_roles text[])
returns boolean language sql stable security definer set search_path = ''
as $$
  select exists (
    select 1 from public.workspace_members wm
    where wm.workspace_id = p_workspace_id
      and wm.user_id = (select auth.uid())
      and wm.status = 'active'
      and wm.role = any(p_roles)
  );
$$;

create or replace function private.is_organization_member(p_organization_id uuid)
returns boolean language sql stable security definer set search_path = ''
as $$
  select exists (
    select 1
    from public.workspaces w
    join public.workspace_members wm on wm.workspace_id = w.id
    where w.organization_id = p_organization_id
      and w.kind = 'organization'
      and wm.user_id = (select auth.uid())
      and wm.status = 'active'
  );
$$;

create or replace function private.can_create_workspace(p_organization_id uuid, p_kind text, p_creator uuid)
returns boolean language sql stable security definer set search_path = ''
as $$
  select case
    when p_kind = 'personal' and p_organization_id is null then p_creator = (select auth.uid())
    when p_kind = 'organization' and p_organization_id is not null then exists (
      select 1 from public.organizations o
      where o.id = p_organization_id and o.created_by = (select auth.uid())
        and p_creator = (select auth.uid())
        and not exists (select 1 from public.workspaces w where w.organization_id = o.id and w.kind = 'organization')
    )
    else false
  end;
$$;

create or replace function private.can_manage_workspace(p_workspace_id uuid)
returns boolean language sql stable security definer set search_path = ''
as $$
  select private.has_workspace_role(p_workspace_id, array['owner','admin']::text[]);
$$;

create or replace function private.can_manage_member(p_workspace_id uuid, p_target_user_id uuid)
returns boolean language sql stable security definer set search_path = ''
as $$
  select
    p_target_user_id <> (select auth.uid())
    and exists (
      select 1 from public.workspace_members target
      where target.workspace_id = p_workspace_id and target.user_id = p_target_user_id
        and target.status <> 'revoked'
        and target.role <> 'owner'
    )
    and private.has_workspace_role(p_workspace_id, array['owner','admin']::text[])
    and (
      private.has_workspace_role(p_workspace_id, array['owner']::text[])
      or not exists (
        select 1 from public.workspace_members target
        where target.workspace_id = p_workspace_id and target.user_id = p_target_user_id
          and target.role = 'admin'
      )
    );
$$;

create or replace function private.can_grant_workspace_role(p_workspace_id uuid, p_role text, p_target_user_id uuid)
returns boolean language sql stable security definer set search_path = ''
as $$
  select p_target_user_id <> (select auth.uid())
    and p_role in ('admin','manager','member','viewer')
    and (
      private.has_workspace_role(p_workspace_id, array['owner']::text[])
      or (p_role in ('manager','member','viewer') and private.has_workspace_role(p_workspace_id, array['admin']::text[]))
    );
$$;

create or replace function private.can_invite_role(p_workspace_id uuid, p_role text)
returns boolean language sql stable security definer set search_path = ''
as $$
  select p_role in ('admin','manager','member','viewer')
    and (
      private.has_workspace_role(p_workspace_id, array['owner']::text[])
      or (p_role in ('manager','member','viewer') and private.has_workspace_role(p_workspace_id, array['admin']::text[]))
      or (p_role in ('member','viewer') and private.has_workspace_role(p_workspace_id, array['manager']::text[]))
    );
$$;

create or replace function private.can_manage_invitation(p_workspace_id uuid, p_role text)
returns boolean language sql stable security definer set search_path = ''
as $$
  select private.can_invite_role(p_workspace_id, p_role);
$$;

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

create or replace function private.set_updated_at()
returns trigger language plpgsql set search_path = ''
as $$
begin
  new.updated_at = now();
  return new;
end;
$$;

create or replace function private.create_profile_for_auth_user()
returns trigger language plpgsql security definer set search_path = ''
as $$
begin
  insert into public.profiles(user_id, display_name)
  values (new.id, nullif(new.raw_user_meta_data->>'display_name',''))
  on conflict (user_id) do nothing;
  return new;
end;
$$;

create trigger auth_user_profile_created
after insert on auth.users
for each row execute function private.create_profile_for_auth_user();

create or replace function private.create_workspace_owner_membership()
returns trigger language plpgsql security definer set search_path = ''
as $$
begin
  insert into public.workspace_members(workspace_id, user_id, role, status, joined_at)
  values (new.id, new.created_by, 'owner', 'active', now())
  on conflict (workspace_id, user_id) do nothing;
  return new;
end;
$$;

create trigger workspace_owner_membership_created
after insert on public.workspaces
for each row execute function private.create_workspace_owner_membership();

create or replace function private.guard_tenant_ownership()
returns trigger language plpgsql set search_path = ''
as $$
begin
  if new.created_by is distinct from old.created_by then
    raise exception 'created_by is immutable' using errcode = '42501';
  end if;
  if tg_table_name = 'workspaces' then
    if new.organization_id is distinct from old.organization_id or new.kind is distinct from old.kind then
      raise exception 'workspace tenant/type is immutable' using errcode = '42501';
    end if;
  end if;
  return new;
end;
$$;

create trigger organizations_ownership_immutable
before update on public.organizations
for each row execute function private.guard_tenant_ownership();
create trigger workspaces_ownership_immutable
before update on public.workspaces
for each row execute function private.guard_tenant_ownership();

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
    if actor_role not in ('owner','admin') then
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
    if actor_role not in ('owner','admin') or old.user_id = (select auth.uid()) then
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

create trigger workspace_member_changes_guard
before update or delete on public.workspace_members
for each row execute function private.guard_workspace_member_changes();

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
  if old.status <> 'pending' or new.status not in ('revoked','accepted') then
    raise exception 'invalid invitation status transition' using errcode = '42501';
  end if;
  if new.status = 'accepted' and current_user <> 'postgres' then
    raise exception 'invitation acceptance must use the secure RPC' using errcode = '42501';
  end if;
  if new.status = 'revoked' and (select auth.uid()) is not null
    and not private.can_manage_invitation(old.workspace_id, old.role) then
    raise exception 'insufficient invitation-management permission' using errcode = '42501';
  end if;
  return new;
end;
$$;

create trigger invitation_update_guard
before update on public.invitations
for each row execute function private.guard_invitation_updates();

create or replace function public.accept_workspace_invitation(invitation_token text)
returns uuid language plpgsql security definer set search_path = ''
as $$
declare
  v_user_id uuid := (select auth.uid());
  v_email text := lower((select auth.jwt()->>'email'));
  v_workspace_id uuid;
  v_role text;
  v_status text;
  v_expires timestamptz;
  v_token_hash text := encode(extensions.digest(convert_to(invitation_token, 'UTF8'), 'sha256'), 'hex');
begin
  if v_user_id is null or v_email is null or invitation_token is null or length(invitation_token) < 32 then
    raise exception 'invalid invitation acceptance request' using errcode = '22023';
  end if;

  select i.workspace_id, i.role, i.status, i.expires_at
    into v_workspace_id, v_role, v_status, v_expires
    from public.invitations i
    where i.token_hash = v_token_hash
    for update;

  if not found then
    raise exception 'invitation not found' using errcode = 'P0002';
  end if;
  if v_status <> 'pending' then
    raise exception 'invitation is no longer pending' using errcode = '22023';
  end if;
  if v_expires <= now() then
    update public.invitations set status = 'expired' where token_hash = v_token_hash;
    raise exception 'invitation expired' using errcode = '22023';
  end if;
  if not exists (
    select 1 from public.invitations i
    where i.token_hash = v_token_hash and i.invited_email = v_email
  ) then
    raise exception 'invitation email does not match authenticated user' using errcode = '42501';
  end if;

  insert into public.workspace_members(workspace_id,user_id,role,status,joined_at)
  values (v_workspace_id,v_user_id,v_role,'active',now());

  update public.invitations set status = 'accepted', accepted_at = now()
  where token_hash = v_token_hash;

  return v_workspace_id;
end;
$$;

revoke all on function public.accept_workspace_invitation(text) from public, anon;
grant execute on function public.accept_workspace_invitation(text) to authenticated;

create trigger profiles_updated_at before update on public.profiles for each row execute function private.set_updated_at();
create trigger organizations_updated_at before update on public.organizations for each row execute function private.set_updated_at();
create trigger workspaces_updated_at before update on public.workspaces for each row execute function private.set_updated_at();
create trigger workspace_members_updated_at before update on public.workspace_members for each row execute function private.set_updated_at();
create trigger invitations_updated_at before update on public.invitations for each row execute function private.set_updated_at();

alter table public.profiles enable row level security;
alter table public.profiles force row level security;
alter table public.organizations enable row level security;
alter table public.organizations force row level security;
alter table public.workspaces enable row level security;
alter table public.workspaces force row level security;
alter table public.workspace_members enable row level security;
alter table public.workspace_members force row level security;
alter table public.invitations enable row level security;
alter table public.invitations force row level security;

grant select, update on public.profiles to authenticated;
grant select, insert, update on public.organizations to authenticated;
grant select, insert, update on public.workspaces to authenticated;
grant select, update, delete on public.workspace_members to authenticated;
grant select, insert, update on public.invitations to authenticated;

create policy profiles_select_self on public.profiles for select to authenticated using ((select auth.uid()) = user_id);
create policy profiles_update_self on public.profiles for update to authenticated using ((select auth.uid()) = user_id) with check ((select auth.uid()) = user_id);

create policy organizations_select_member on public.organizations for select to authenticated
using (created_by = (select auth.uid()) or (select private.is_organization_member(id)));
create policy organizations_insert_creator on public.organizations for insert to authenticated
with check (created_by = (select auth.uid()));
create policy organizations_update_admin on public.organizations for update to authenticated
using (created_by = (select auth.uid()) or exists (
  select 1 from public.workspaces w where w.organization_id = id and private.can_manage_workspace(w.id)
))
with check (created_by = (select auth.uid()) or exists (
  select 1 from public.workspaces w where w.organization_id = id and private.can_manage_workspace(w.id)
));

create policy workspaces_select_member on public.workspaces for select to authenticated
using ((select private.is_workspace_member(id)));
create policy workspaces_insert_creator on public.workspaces for insert to authenticated
with check ((select private.can_create_workspace(organization_id, kind, created_by)));
create policy workspaces_update_admin on public.workspaces for update to authenticated
using ((select private.can_manage_workspace(id)))
with check ((select private.can_manage_workspace(id)));

create policy workspace_members_select_self_or_admin on public.workspace_members for select to authenticated
using (user_id = (select auth.uid()) or (select private.can_manage_workspace(workspace_id)));
create policy workspace_members_update_admin on public.workspace_members for update to authenticated
using ((select private.can_manage_member(workspace_id,user_id)))
with check ((select private.can_grant_workspace_role(workspace_id,role,user_id)));
create policy workspace_members_delete_admin on public.workspace_members for delete to authenticated
using ((select private.can_manage_member(workspace_id,user_id)));

create policy invitations_select_managers on public.invitations for select to authenticated
using ((select private.can_manage_invitation(workspace_id,role)));
create policy invitations_insert_authorized on public.invitations for insert to authenticated
with check (invited_by = (select auth.uid()) and (select private.can_invite_role(workspace_id,role)));
create policy invitations_update_revoke on public.invitations for update to authenticated
using (status = 'pending' and (select private.can_manage_invitation(workspace_id,role)))
with check (status = 'revoked' and (select private.can_manage_invitation(workspace_id,role)));

-- Private, tenant-scoped workspace files. No public bucket or public URL access.
insert into storage.buckets(id,name,public,file_size_limit,allowed_mime_types)
values ('workspace-files','workspace-files',false,26214400,
  array['application/pdf','text/plain','text/csv','application/json','image/png','image/jpeg','image/webp'])
on conflict (id) do update set public = false, file_size_limit = 26214400,
  allowed_mime_types = excluded.allowed_mime_types;

create policy workspace_files_select_member on storage.objects for select to authenticated
using (
  bucket_id = 'workspace-files'
  and array_length(storage.foldername(name),1) >= 2
  and (select private.is_workspace_member((storage.foldername(name))[1]::uuid))
);
create policy workspace_files_insert_member_own_folder on storage.objects for insert to authenticated
with check (
  bucket_id = 'workspace-files'
  and array_length(storage.foldername(name),1) >= 2
  and (storage.foldername(name))[2] = (select auth.uid())::text
  and (select private.is_workspace_member((storage.foldername(name))[1]::uuid))
);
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
  and (select private.is_workspace_member((storage.foldername(name))[1]::uuid))
  and ((storage.foldername(name))[2] = (select auth.uid())::text
    or (select private.can_manage_workspace((storage.foldername(name))[1]::uuid)))
);
create policy workspace_files_delete_owner_or_admin on storage.objects for delete to authenticated
using (
  bucket_id = 'workspace-files'
  and array_length(storage.foldername(name),1) >= 2
  and (select private.is_workspace_member((storage.foldername(name))[1]::uuid))
  and ((storage.foldername(name))[2] = (select auth.uid())::text
    or (select private.can_manage_workspace((storage.foldername(name))[1]::uuid)))
);
