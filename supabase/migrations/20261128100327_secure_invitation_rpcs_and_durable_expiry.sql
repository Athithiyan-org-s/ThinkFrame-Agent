-- Phase 04 hardening: invoker-facing RPCs, durable expiry, and database resend cooldown.
-- Privileged implementations remain in the non-exposed private schema.

alter table public.invitations add column if not exists last_resent_at timestamptz;
comment on column public.invitations.last_resent_at is
  'Timestamp of the latest token rotation; used for database-enforced resend cooldown.';

create or replace function private.accept_workspace_invitation_impl(invitation_token text)
returns uuid language plpgsql security definer set search_path=''
as $$
declare
  v_user_id uuid := (select auth.uid());
  v_email text;
  v_workspace_id uuid;
  v_role text;
  v_status text;
  v_expires timestamptz;
  v_invited_email text;
  v_token_hash text;
begin
  if v_user_id is null or invitation_token is null
    or length(invitation_token) < 32 or length(invitation_token) > 512 then
    raise exception 'invalid invitation acceptance request' using errcode='22023';
  end if;
  select lower(u.email) into v_email from auth.users u where u.id=v_user_id;
  if v_email is null then raise exception 'authenticated email is required' using errcode='42501'; end if;

  v_token_hash := encode(extensions.digest(convert_to(invitation_token,'UTF8'),'sha256'),'hex');
  select i.workspace_id,i.role,i.status,i.expires_at,i.invited_email
    into v_workspace_id,v_role,v_status,v_expires,v_invited_email
    from public.invitations i where i.token_hash=v_token_hash for update;

  if not found then raise exception 'invitation not found' using errcode='P0002'; end if;
  if v_status <> 'pending' then raise exception 'invitation is no longer pending' using errcode='22023'; end if;
  if v_invited_email <> v_email then
    raise exception 'invitation email does not match authenticated user' using errcode='42501';
  end if;

  -- Returning NULL commits the expired transition and audit trigger; do not raise here.
  if v_expires <= now() then
    update public.invitations set status='expired' where token_hash=v_token_hash;
    return null;
  end if;

  insert into public.workspace_members(workspace_id,user_id,role,status,joined_at)
  values(v_workspace_id,v_user_id,v_role,'active',now());
  update public.invitations set status='accepted',accepted_at=now() where token_hash=v_token_hash;
  return v_workspace_id;
end;
$$;

create or replace function public.accept_workspace_invitation(invitation_token text)
returns uuid language sql security invoker set search_path=''
as $$ select private.accept_workspace_invitation_impl(invitation_token); $$;

create or replace function private.reject_workspace_invitation_impl(invitation_token text)
returns uuid language plpgsql security definer set search_path=''
as $$
declare
  v_user_id uuid := (select auth.uid());
  v_email text;
  v_workspace_id uuid;
  v_status text;
  v_expires timestamptz;
  v_invited_email text;
  v_token_hash text;
begin
  if v_user_id is null or invitation_token is null
    or length(invitation_token) < 32 or length(invitation_token) > 512 then
    raise exception 'invalid invitation rejection request' using errcode='22023';
  end if;
  select lower(u.email) into v_email from auth.users u where u.id=v_user_id;
  if v_email is null then raise exception 'authenticated email is required' using errcode='42501'; end if;

  v_token_hash := encode(extensions.digest(convert_to(invitation_token,'UTF8'),'sha256'),'hex');
  select i.workspace_id,i.status,i.expires_at,i.invited_email
    into v_workspace_id,v_status,v_expires,v_invited_email
    from public.invitations i where i.token_hash=v_token_hash for update;

  if not found or v_status <> 'pending' then
    raise exception 'invitation cannot be rejected' using errcode='42501';
  end if;
  if v_invited_email <> v_email then
    raise exception 'invitation email does not match authenticated user' using errcode='42501';
  end if;
  if v_expires <= now() then
    update public.invitations set status='expired' where token_hash=v_token_hash;
    return null;
  end if;

  update public.invitations set status='rejected' where token_hash=v_token_hash;
  return v_workspace_id;
end;
$$;

create or replace function public.reject_workspace_invitation(invitation_token text)
returns uuid language sql security invoker set search_path=''
as $$ select private.reject_workspace_invitation_impl(invitation_token); $$;

create or replace function private.resend_workspace_invitation_impl(
  p_invitation_id uuid,p_token_hash text,p_expires_at timestamptz
)
returns boolean language plpgsql security definer set search_path=''
as $$
declare
  v_workspace_id uuid;
  v_role text;
  v_status text;
  v_expires timestamptz;
  v_last_resent_at timestamptz;
  v_old_token_hash text;
begin
  if (select auth.uid()) is null or p_token_hash is null
    or p_token_hash !~ '^[a-f0-9]{64}$'
    or p_expires_at is null or p_expires_at <= now()
    or p_expires_at > now()+interval '30 days' then
    raise exception 'invalid invitation resend request' using errcode='22023';
  end if;

  select i.workspace_id,i.role,i.status,i.expires_at,i.last_resent_at,i.token_hash
    into v_workspace_id,v_role,v_status,v_expires,v_last_resent_at,v_old_token_hash
    from public.invitations i where i.id=p_invitation_id for update;

  if not found or v_status <> 'pending' or v_expires <= now()
    or not private.can_manage_invitation(v_workspace_id,v_role) then
    raise exception 'invitation cannot be resent' using errcode='42501';
  end if;

  if v_last_resent_at is not null and v_last_resent_at > now()-interval '60 seconds' then
    raise exception 'invitation resend cooldown active' using errcode='P0001';
  end if;
  if p_token_hash = v_old_token_hash then
    raise exception 'resend must rotate the invitation token' using errcode='22023';
  end if;

  update public.invitations
  set token_hash=p_token_hash,expires_at=p_expires_at,last_resent_at=now()
  where id=p_invitation_id;
  return true;
end;
$$;

create or replace function public.resend_workspace_invitation(
  p_invitation_id uuid,p_token_hash text,p_expires_at timestamptz
)
returns boolean language sql security invoker set search_path=''
as $$ select private.resend_workspace_invitation_impl(p_invitation_id,p_token_hash,p_expires_at); $$;

create or replace function private.create_organization_workspace_impl(
  p_organization_name text,p_slug text,p_workspace_name text
)
returns uuid language plpgsql security definer set search_path=''
as $$
declare
  v_user_id uuid := (select auth.uid());
  v_organization_id uuid;
  v_workspace_id uuid;
begin
  if v_user_id is null then raise exception 'authentication required' using errcode='42501'; end if;
  if p_organization_name is null or length(trim(p_organization_name)) not between 1 and 160
    or p_workspace_name is null or length(trim(p_workspace_name)) not between 1 and 160
    or p_slug is null or p_slug !~ '^[a-z0-9]+(-[a-z0-9]+)*$'
    or length(p_slug) not between 2 and 80 then
    raise exception 'invalid organization/workspace details' using errcode='22023';
  end if;

  insert into public.organizations(name,slug,created_by)
  values(trim(p_organization_name),p_slug,v_user_id) returning id into v_organization_id;
  insert into public.workspaces(organization_id,name,kind,created_by)
  values(v_organization_id,trim(p_workspace_name),'organization',v_user_id)
  returning id into v_workspace_id;
  return v_workspace_id;
end;
$$;

create or replace function public.create_organization_workspace(
  p_organization_name text,p_slug text,p_workspace_name text
)
returns uuid language sql security invoker set search_path=''
as $$
  select private.create_organization_workspace_impl(p_organization_name,p_slug,p_workspace_name);
$$;

-- Public wrappers are the only exposed API surface. Private implementations verify auth.uid()
-- and keep the elevated operations in a schema not listed in supabase/config.toml [api].schemas.
revoke all on function private.accept_workspace_invitation_impl(text) from public,anon,authenticated;
revoke all on function private.reject_workspace_invitation_impl(text) from public,anon,authenticated;
revoke all on function private.resend_workspace_invitation_impl(uuid,text,timestamptz) from public,anon,authenticated;
revoke all on function private.create_organization_workspace_impl(text,text,text) from public,anon,authenticated;
grant execute on function private.accept_workspace_invitation_impl(text) to authenticated;
grant execute on function private.reject_workspace_invitation_impl(text) to authenticated;
grant execute on function private.resend_workspace_invitation_impl(uuid,text,timestamptz) to authenticated;
grant execute on function private.create_organization_workspace_impl(text,text,text) to authenticated;

revoke all on function public.accept_workspace_invitation(text) from public,anon,authenticated;
revoke all on function public.reject_workspace_invitation(text) from public,anon,authenticated;
revoke all on function public.resend_workspace_invitation(uuid,text,timestamptz) from public,anon,authenticated;
revoke all on function public.create_organization_workspace(text,text,text) from public,anon,authenticated;
grant execute on function public.accept_workspace_invitation(text) to authenticated;
grant execute on function public.reject_workspace_invitation(text) to authenticated;
grant execute on function public.resend_workspace_invitation(uuid,text,timestamptz) to authenticated;
grant execute on function public.create_organization_workspace(text,text,text) to authenticated;
