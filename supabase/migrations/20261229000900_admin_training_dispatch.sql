begin;
insert into private.admin_permissions(permission_key,category,description)
values ('training.manage','models','Approve exact training requests and cancel shared training execution');
insert into private.admin_role_permissions(role_key,permission_key)
select role_key,'training.manage' from private.admin_roles where role_key in ('owner','super_admin','model_admin');

create table private.training_execution_approvals (
  job_id uuid primary key references private.model_training_runs(id) on delete cascade,
  decision_digest text not null check(decision_digest ~ '^[a-f0-9]{64}$'),
  reviewer uuid not null references auth.users(id) on delete cascade,
  approved_at timestamptz not null default clock_timestamp()
);
alter table private.training_execution_approvals enable row level security;
alter table private.training_execution_approvals force row level security;
revoke all on private.training_execution_approvals from public,anon,authenticated,service_role;

create function private.training_execution_allowed(job uuid)
returns boolean language sql stable security definer set search_path='' as $$
  select exists (
    select from private.training_execution_approvals a
    join private.model_training_runs t on t.id=a.job_id and t.decision_digest=a.decision_digest
    join private.durable_jobs j on j.id=t.id and j.kind='model_training'
    join private.admin_role_assignments g on g.user_id=a.reviewer
    join private.admin_role_permissions p on p.role_key=g.role_key
    where t.id=job and p.permission_key='training.manage'
      and g.organization_id is null and g.workspace_id is null
      and g.suspended_at is null and g.revoked_at is null
      and private.workload_admitted(j.actor_id,j.workspace_id,'model_training_enabled')
  )
$$;
revoke all on function private.training_execution_allowed(uuid) from public,anon,authenticated,service_role;

-- Request creation remains caller-scoped. Only the dedicated broker claims
-- approved requests, preserving all existing quota and device checks.
alter function private.entitlement_job_allowed(uuid,text,uuid,boolean) rename to entitlement_before_training_approval;
create function private.entitlement_job_allowed(p_workspace uuid,p_kind text,p_id uuid,p_claim boolean default false)
returns boolean language sql stable security definer set search_path='' as $$
  select private.entitlement_before_training_approval(p_workspace,p_kind,p_id,p_claim)
    and (p_kind <> 'model_training' or not p_claim
      or exists(select from private.model_training_runs where id=p_id and dispatched_at is not null)
      or private.training_execution_allowed(p_id))
$$;
revoke all on function private.entitlement_job_allowed(uuid,text,uuid,boolean) from public,anon,authenticated,service_role;

create function private.require_training_dispatch_approval()
returns trigger language plpgsql security definer set search_path='' as $$
begin
  if private.training_execution_allowed(new.id) is not true then
    raise exception 'Training execution approval unavailable' using errcode='42501';
  end if;
  return new;
end
$$;
revoke all on function private.require_training_dispatch_approval() from public,anon,authenticated,service_role;
create trigger training_dispatch_approval before update of dispatched_at on private.model_training_runs
  for each row when (old.dispatched_at is null and new.dispatched_at is not null)
  execute function private.require_training_dispatch_approval();
commit;
