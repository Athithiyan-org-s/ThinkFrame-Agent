begin;
create function private.admin_account_active(actor uuid)
returns boolean language sql stable security definer set search_path='' as $$
  select exists(select from auth.users u where u.id=actor and u.email_confirmed_at is not null
    and not u.is_anonymous and u.deleted_at is null and (u.banned_until is null or u.banned_until<=now()))
$$;
revoke all on function private.admin_account_active(uuid) from public,anon,authenticated,service_role;

create or replace function public.require_admin_aal2()
returns uuid language plpgsql stable security definer set search_path='' as $$
declare actor uuid:=auth.uid();
begin
  if (auth.jwt()->>'aal') is distinct from 'aal2' or not private.admin_account_active(actor)
     or not exists(select from private.admin_role_assignments a
        where a.user_id=actor and a.suspended_at is null and a.revoked_at is null) then
    raise exception 'Active administrative identity and MFA required' using errcode='42501';
  end if;
  return actor;
end
$$;

insert into private.admin_permissions(permission_key,category,description)
values ('training.read','models','Read platform training queue metadata');
insert into private.admin_role_permissions(role_key,permission_key)
select role_key,'training.read' from private.admin_roles
where role_key in ('owner','super_admin','model_admin','ops_admin','auditor');

-- Only an uninterrupted grant held at review time may authorize dispatch.
-- A new grant or restored assignment cannot revive a past decision.
create function private.training_reviewer_active(job uuid)
returns boolean language sql stable security definer set search_path='' as $$
  select exists (
    select from private.training_execution_approvals a
    join private.admin_role_assignments g on g.user_id=a.reviewer
    join private.admin_role_permissions p using(role_key)
    where a.job_id=job and private.admin_account_active(a.reviewer)
      and g.organization_id is null and g.workspace_id is null
      and g.suspended_at is null and g.revoked_at is null
      and g.updated_at<=a.approved_at and g.created_at<=a.approved_at
      and p.permission_key='training.manage'
  )
$$;
revoke all on function private.training_reviewer_active(uuid) from public,anon,authenticated,service_role;
create or replace function private.training_execution_allowed(job uuid)
returns boolean language sql stable security definer set search_path='' as $$
  select private.training_reviewer_active(job) and exists (
    select from private.training_execution_approvals a
    join private.model_training_runs t on t.id=a.job_id and t.decision_digest=a.decision_digest
    join private.durable_jobs j on j.id=t.id and j.kind='model_training'
    where t.id=job and private.workload_admitted(j.actor_id,j.workspace_id,'model_training_enabled')
  )
$$;
commit;
