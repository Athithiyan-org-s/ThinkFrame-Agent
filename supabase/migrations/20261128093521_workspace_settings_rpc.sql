-- Phase 04 workspace settings. SECURITY INVOKER keeps table RLS in force.
create or replace function public.update_workspace_settings(
  p_workspace_id uuid,
  p_workspace_name text,
  p_organization_name text default null,
  p_organization_slug text default null
) returns uuid language plpgsql security invoker set search_path=''
as $$
declare v_org uuid; v_kind text;
begin
  if (select auth.uid()) is null then raise exception 'authentication required' using errcode='42501'; end if;
  if length(trim(p_workspace_name)) not between 1 and 160 then raise exception 'invalid workspace name' using errcode='22023'; end if;
  if not private.can_manage_workspace(p_workspace_id) then raise exception 'workspace settings permission denied' using errcode='42501'; end if;
  select organization_id,kind into v_org,v_kind from public.workspaces where id=p_workspace_id;
  if not found then raise exception 'workspace not found' using errcode='P0002'; end if;
  if v_kind='organization' then
    if length(trim(p_organization_name)) not between 1 and 160
      or p_organization_slug !~ '^[a-z0-9]+(-[a-z0-9]+)*$'
      or length(p_organization_slug) not between 2 and 80 then
      raise exception 'invalid organization settings' using errcode='22023';
    end if;
    update public.organizations set name=trim(p_organization_name),slug=p_organization_slug where id=v_org;
  elsif p_organization_name is not null or p_organization_slug is not null then
    raise exception 'personal workspaces do not have organization settings' using errcode='22023';
  end if;
  update public.workspaces set name=trim(p_workspace_name) where id=p_workspace_id;
  return p_workspace_id;
end;
$$;
revoke all on function public.update_workspace_settings(uuid,text,text,text) from public,anon;
grant execute on function public.update_workspace_settings(uuid,text,text,text) to authenticated;

create or replace function private.audit_workspace_settings_change()
returns trigger language plpgsql security definer set search_path=''
as $$
begin
  if new.name is distinct from old.name then
    insert into public.audit_events(actor_user_id,workspace_id,event_type,metadata)
    values((select auth.uid()),new.id,'workspace.settings.updated',jsonb_build_object('name_changed',true));
  end if;
  return new;
end;
$$;
create trigger audit_workspace_settings after update of name on public.workspaces
for each row execute function private.audit_workspace_settings_change();
revoke all on function private.audit_workspace_settings_change() from public,anon,authenticated;

create or replace function private.audit_organization_settings_change()
returns trigger language plpgsql security definer set search_path=''
as $$
declare v_workspace uuid;
begin
  if new.name is distinct from old.name or new.slug is distinct from old.slug then
    select id into v_workspace from public.workspaces where organization_id=new.id and kind='organization';
    insert into public.audit_events(actor_user_id,workspace_id,event_type,metadata)
    values((select auth.uid()),v_workspace,'organization.settings.updated',jsonb_build_object('name_changed',new.name is distinct from old.name,'slug_changed',new.slug is distinct from old.slug));
  end if;
  return new;
end;
$$;
create trigger audit_organization_settings after update of name,slug on public.organizations
for each row execute function private.audit_organization_settings_change();
revoke all on function private.audit_organization_settings_change() from public,anon,authenticated;
