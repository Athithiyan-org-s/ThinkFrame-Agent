-- Phase 04 invitation lifecycle: secure resend token rotation and invitee rejection.
alter table public.invitations drop constraint invitations_status_check;
alter table public.invitations add constraint invitations_status_check check (status in ('pending','accepted','expired','revoked','rejected'));

create or replace function private.guard_invitation_updates()
returns trigger language plpgsql security definer set search_path = ''
as $$
begin
  if new.workspace_id is distinct from old.workspace_id
    or new.invited_email is distinct from old.invited_email
    or new.role is distinct from old.role
    or new.invited_by is distinct from old.invited_by then
    raise exception 'invitation identity fields are immutable' using errcode = '42501';
  end if;
  if (new.token_hash is distinct from old.token_hash or new.expires_at is distinct from old.expires_at)
    and current_user <> 'postgres' then
    raise exception 'invitation token rotation must use the secure RPC' using errcode = '42501';
  end if;
  if old.status <> 'pending' or new.status not in ('revoked','accepted','expired','rejected') then
    raise exception 'invalid invitation status transition' using errcode = '42501';
  end if;
  if new.status in ('accepted','expired','rejected') and current_user <> 'postgres' then
    raise exception 'invitation state transition must use a secure RPC' using errcode = '42501';
  end if;
  if new.status = 'revoked' and (select auth.uid()) is not null
    and not private.can_manage_invitation(old.workspace_id, old.role) then
    raise exception 'insufficient invitation-management permission' using errcode = '42501';
  end if;
  return new;
end;
$$;

create or replace function private.audit_invitation_change()
returns trigger language plpgsql security definer set search_path = ''
as $$
begin
  insert into public.audit_events(actor_user_id,workspace_id,event_type,metadata)
  values(
    (select auth.uid()),
    coalesce(new.workspace_id,old.workspace_id),
    case
      when tg_op='INSERT' then 'workspace.invitation.created'
      when tg_op='UPDATE' and old.token_hash is distinct from new.token_hash then 'workspace.invitation.resent'
      else 'workspace.invitation.'||new.status
    end,
    jsonb_build_object('invitation_id',coalesce(new.id,old.id),'email',coalesce(new.invited_email,old.invited_email),'role',coalesce(new.role,old.role))
  );
  return coalesce(new,old);
end;
$$;
revoke all on function private.audit_invitation_change() from public,anon,authenticated;

create or replace function public.resend_workspace_invitation(p_invitation_id uuid,p_token_hash text,p_expires_at timestamptz)
returns boolean language plpgsql security definer set search_path = ''
as $$
declare v_workspace uuid; v_role text; v_status text; v_expiry timestamptz;
begin
  if (select auth.uid()) is null or p_token_hash !~ '^[a-f0-9]{64}$'
    or p_expires_at <= now() or p_expires_at > now()+interval '30 days' then
    raise exception 'invalid invitation resend request' using errcode='22023';
  end if;
  select workspace_id,role,status,expires_at into v_workspace,v_role,v_status,v_expiry
  from public.invitations where id=p_invitation_id for update;
  if not found or v_status<>'pending' or v_expiry<=now()
    or not private.can_manage_invitation(v_workspace,v_role) then
    raise exception 'invitation cannot be resent' using errcode='42501';
  end if;
  update public.invitations set token_hash=p_token_hash,expires_at=p_expires_at where id=p_invitation_id;
  return true;
end;
$$;
revoke all on function public.resend_workspace_invitation(uuid,text,timestamptz) from public,anon;
grant execute on function public.resend_workspace_invitation(uuid,text,timestamptz) to authenticated;

create or replace function public.reject_workspace_invitation(invitation_token text)
returns uuid language plpgsql security definer set search_path = ''
as $$
declare v_user uuid:=(select auth.uid()); v_email text:=lower((select auth.jwt()->>'email')); v_workspace uuid; v_status text; v_expiry timestamptz; v_invited_email text;
begin
  if v_user is null or v_email is null or invitation_token is null or length(invitation_token)<32 then
    raise exception 'invalid invitation rejection request' using errcode='22023';
  end if;
  select workspace_id,status,expires_at,invited_email into v_workspace,v_status,v_expiry,v_invited_email
  from public.invitations
  where token_hash=encode(extensions.digest(convert_to(invitation_token,'UTF8'),'sha256'),'hex')
  for update;
  if not found or v_status<>'pending' or v_expiry<=now() or v_invited_email<>v_email then
    raise exception 'invitation cannot be rejected' using errcode='42501';
  end if;
  update public.invitations set status='rejected'
  where token_hash=encode(extensions.digest(convert_to(invitation_token,'UTF8'),'hex'),'hex');
  return v_workspace;
end;
$$;
revoke all on function public.reject_workspace_invitation(text) from public,anon;
grant execute on function public.reject_workspace_invitation(text) to authenticated;
