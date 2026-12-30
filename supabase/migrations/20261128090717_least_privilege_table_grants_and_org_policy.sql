-- Least-privilege authenticated table grants and correct organization update scope.
revoke all on public.profiles, public.organizations, public.workspaces, public.workspace_members, public.invitations from authenticated, anon, public;
grant select, update on public.profiles to authenticated;
grant select, insert, update on public.organizations to authenticated;
grant select, insert, update on public.workspaces to authenticated;
grant select, update, delete on public.workspace_members to authenticated;
grant select, insert, update on public.invitations to authenticated;

create index if not exists organizations_created_by_idx on public.organizations(created_by);
create index if not exists invitations_invited_by_idx on public.invitations(invited_by);

drop policy if exists organizations_update_admin on public.organizations;
create policy organizations_update_admin on public.organizations for update to authenticated
using (created_by = (select auth.uid()) or exists (
  select 1 from public.workspaces w
  where w.organization_id = organizations.id and (select private.can_manage_workspace(w.id))
))
with check (created_by = (select auth.uid()) or exists (
  select 1 from public.workspaces w
  where w.organization_id = organizations.id and (select private.can_manage_workspace(w.id))
));
