-- Allow token/expiry rotation only inside the authorized SECURITY DEFINER resend RPC.
create or replace function private.guard_invitation_updates()
returns trigger language plpgsql security definer set search_path=''
as $$
begin
  if new.workspace_id is distinct from old.workspace_id
    or new.invited_email is distinct from old.invited_email
    or new.role is distinct from old.role
    or new.invited_by is distinct from old.invited_by then
    raise exception 'invitation identity fields are immutable' using errcode='42501';
  end if;
  if old.status <> 'pending' then
    raise exception 'only pending invitations can change' using errcode='42501';
  end if;
  if new.status='pending' then
    if current_user <> 'postgres'
      or new.token_hash is not distinct from old.token_hash
      or new.expires_at is not distinct from old.expires_at
      or new.token_hash !~ '^[a-f0-9]{64}$'
      or new.expires_at <= now()
      or new.expires_at > now()+interval '30 days' then
      raise exception 'invitation token rotation must use secure resend RPC' using errcode='42501';
    end if;
    return new;
  end if;
  if new.status not in ('revoked','accepted','expired','rejected') then
    raise exception 'invalid invitation status transition' using errcode='42501';
  end if;
  if new.status in ('accepted','expired','rejected') and current_user <> 'postgres' then
    raise exception 'invitation state transition must use a secure RPC' using errcode='42501';
  end if;
  if new.status = 'revoked' and (select auth.uid()) is not null
    and not private.can_manage_invitation(old.workspace_id, old.role) then
    raise exception 'insufficient invitation-management permission' using errcode='42501';
  end if;
  return new;
end;
$$;
