-- Reveal only whether the current confirmed user can begin Admin MFA.
-- All administrative operations still require AAL2 and their individual grants.
create function public.admin_sign_in_eligible()
returns boolean language sql stable security definer set search_path='' as $$
  select exists (
    select from private.admin_role_assignments a
    join private.admin_role_permissions p on p.role_key=a.role_key
    join auth.users u on u.id=a.user_id
    where a.user_id=auth.uid() and u.email_confirmed_at is not null
      and u.deleted_at is null and (u.banned_until is null or u.banned_until<=now())
      and a.workspace_id is null and a.organization_id is null
      and a.revoked_at is null and a.suspended_at is null and p.permission_key='dashboard.read'
  )
$$;
revoke all on function public.admin_sign_in_eligible() from public, anon;
grant execute on function public.admin_sign_in_eligible() to authenticated;
