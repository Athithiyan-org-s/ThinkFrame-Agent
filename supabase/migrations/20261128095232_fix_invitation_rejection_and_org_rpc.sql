-- Correct invitation rejection hashing and restore the RLS-compatible organization provisioning RPC.
create or replace function public.create_organization_workspace(p_organization_name text,p_slug text,p_workspace_name text)
returns uuid language plpgsql security definer set search_path=''
as $$
declare v_user uuid:=(select auth.uid()); v_org uuid; v_workspace uuid;
begin
  if v_user is null then raise exception 'authentication required' using errcode='42501'; end if;
  if length(trim(p_organization_name)) not between 1 and 160
    or length(trim(p_workspace_name)) not between 1 and 160
    or p_slug !~ '^[a-z0-9]+(-[a-z0-9]+)*$'
    or length(p_slug) not between 2 and 80 then
    raise exception 'invalid organization/workspace details' using errcode='22023';
  end if;
  insert into public.organizations(name,slug,created_by) values(trim(p_organization_name),p_slug,v_user) returning id into v_org;
  insert into public.workspaces(organization_id,name,kind,created_by) values(v_org,trim(p_workspace_name),'organization',v_user) returning id into v_workspace;
  return v_workspace;
end;
$$;
revoke all on function public.create_organization_workspace(text,text,text) from public,anon;
grant execute on function public.create_organization_workspace(text,text,text) to authenticated;

create or replace function public.reject_workspace_invitation(invitation_token text)
returns uuid language plpgsql security definer set search_path=''
as $$
declare
  v_user uuid:=(select auth.uid());
  v_email text:=lower((select auth.jwt()->>'email'));
  v_workspace uuid;
  v_status text;
  v_expiry timestamptz;
  v_invited_email text;
  v_token_hash text:=encode(extensions.digest(convert_to(invitation_token,'UTF8'),'sha256'),'hex');
begin
  if v_user is null or v_email is null or invitation_token is null or length(invitation_token)<32 then
    raise exception 'invalid invitation rejection request' using errcode='22023';
  end if;
  select workspace_id,status,expires_at,invited_email into v_workspace,v_status,v_expiry,v_invited_email
  from public.invitations where token_hash=v_token_hash for update;
  if not found or v_status<>'pending' or v_expiry<=now() or v_invited_email<>v_email then
    raise exception 'invitation cannot be rejected' using errcode='42501';
  end if;
  update public.invitations set status='rejected' where token_hash=v_token_hash;
  return v_workspace;
end;
$$;
revoke all on function public.reject_workspace_invitation(text) from public,anon;
grant execute on function public.reject_workspace_invitation(text) to authenticated;
