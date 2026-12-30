begin;
-- Only Core can generate the raw value, hash it and return it once.
revoke execute on function public.admin_rotate_api_key(uuid,text,text,text,text[],timestamptz)
  from public,anon,authenticated;
create function private.restrict_admin_key_rotation()
returns trigger language plpgsql security definer set search_path='' as $$
declare prior private.admin_api_keys%rowtype;
begin
  if new.rotated_from_id is null then
    if new.scopes is distinct from array['admin.read']::text[] then
      raise exception 'Unsupported administrative key scope' using errcode='42501';
    end if;
  else
    select * into strict prior from private.admin_api_keys where id=new.rotated_from_id;
    if prior.expires_at <= now() or prior.revoked_at is null
        or (new.organization_id,new.workspace_id,new.scopes) is distinct from
           (prior.organization_id,prior.workspace_id,prior.scopes) then
      raise exception 'Rotation must preserve authority' using errcode='42501';
    end if;
    new.expires_at:=least(new.expires_at,prior.expires_at);
  end if;
  new.expires_at:=least(new.expires_at,now()+interval '90 days');
  return new;
end
$$;
revoke all on function private.restrict_admin_key_rotation() from public,anon,authenticated,service_role;
create trigger restrict_admin_key_rotation before insert on private.admin_api_keys
  for each row execute function private.restrict_admin_key_rotation();
commit;
