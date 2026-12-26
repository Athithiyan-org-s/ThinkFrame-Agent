-- Reduce the public organization provisioning RPC to SECURITY INVOKER.
-- RLS insert policies already constrain creator identity and organization/workspace pairing.
create or replace function public.create_organization_workspace(p_organization_name text,p_slug text,p_workspace_name text)
returns uuid language plpgsql security invoker set search_path=''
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
