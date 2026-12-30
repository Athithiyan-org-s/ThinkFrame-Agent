begin;
insert into private.admin_permissions(permission_key,category,description) values
  ('marketplace.read','marketplace','Read published listing identifiers and moderation state'),
  ('marketplace.restrict','marketplace','Restrict listing visibility and installation across revisions');
insert into private.admin_role_permissions(role_key,permission_key)
select role_key,'marketplace.read' from private.admin_roles
where role_key in ('owner','super_admin','security_admin','auditor');
insert into private.admin_role_permissions(role_key,permission_key)
select role_key,'marketplace.restrict' from private.admin_roles
where role_key in ('owner','super_admin','security_admin');

create table private.platform_template_restrictions(
  workspace_id uuid not null references public.workspaces on delete cascade,
  publisher uuid not null references auth.users on delete cascade,
  source_id uuid not null,
  blocked boolean not null,
  version integer not null default 1 check(version>0),
  changed_at timestamptz not null default clock_timestamp(),
  primary key(workspace_id,publisher,source_id)
);
alter table private.platform_template_restrictions enable row level security;
alter table private.platform_template_restrictions force row level security;
revoke all on private.platform_template_restrictions from public,anon,authenticated,service_role;

alter function private.template_visible(uuid,uuid,uuid,uuid,integer) rename to workspace_template_visible;
create function private.template_visible(p_workspace uuid,p_actor uuid,p_publisher uuid,p_source uuid,p_revision integer)
returns boolean language sql stable security definer set search_path='' as $$
  select not exists(select from private.platform_template_restrictions
    where workspace_id=p_workspace and publisher=p_publisher and source_id=p_source and blocked)
    and private.workspace_template_visible(p_workspace,p_actor,p_publisher,p_source,p_revision)
$$;
revoke all on function private.template_visible(uuid,uuid,uuid,uuid,integer) from public,anon,authenticated,service_role;

-- Serialize publication and installed-copy commits with administrative decisions.
-- Local withdrawal, restriction, uninstall and detach remain available.
create function private.guard_platform_listing()
returns trigger language plpgsql security definer set search_path='' as $$
begin
  perform pg_advisory_xact_lock(hashtextextended(new.workspace_id::text||new.publisher::text||new.source_id::text,39));
  if new.action in ('install','upgrade','publish','share_group','share_users','restore')
     and exists(select from private.platform_template_restrictions where workspace_id=new.workspace_id
       and publisher=new.publisher and source_id=new.source_id and blocked) then
    raise exception 'Listing restricted' using errcode='42501';
  end if;
  return new;
end
$$;
revoke all on function private.guard_platform_listing() from public,anon,authenticated,service_role;
create trigger guard_platform_listing before insert on private.template_events
  for each row execute function private.guard_platform_listing();
commit;
