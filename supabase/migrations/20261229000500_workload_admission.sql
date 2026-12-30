-- Admission only. Outstanding leases, cancellation, reconciliation and
-- previously accepted AAI requests continue through their normal lifecycle.
create function private.workload_admitted(p_actor uuid, p_workspace uuid, p_feature text)
returns boolean language sql stable security definer set search_path='' as $$
  select exists (select from private.admin_maintenance_state
                 where id and not maintenance_mode and not draining)
    and not exists (
      select from private.admin_feature_configs f
      left join public.workspaces w on w.id=p_workspace
      left join public.workspace_members m on m.workspace_id=w.id and m.user_id=p_actor and m.status='active'
      where f.client_type='all' and f.config_key in ('workloads_enabled',p_feature)
        and (f.role_key='all' or f.role_key=m.role)
        and not f.enabled and (
          (f.scope_type='global' and f.scope_id='global')
          or (f.scope_type='organization' and f.scope_id=w.organization_id::text)
          or (f.scope_type='workspace' and f.scope_id=p_workspace::text)
          or (f.scope_type='user' and f.scope_id=p_actor::text)
          or (f.scope_type='role' and f.scope_id=m.role)
        )
    )
$$;
revoke all on function private.workload_admitted(uuid,uuid,text) from public,anon,authenticated;
grant execute on function private.workload_admitted(uuid,uuid,text) to service_role;

create function private.enforce_workload_admission()
returns trigger language plpgsql security definer set search_path='' as $$
declare feature text;
begin
  if tg_table_name='aai_execution_requests' then
    feature := 'aai_enabled';
  else
    if new.kind='team_run' and exists (
        select from private.aai_execution_requests r where r.workspace_id=new.workspace_id
          and r.actor_id=new.actor_id and r.objective_id=new.resource_id and r.status='pending'
    ) then
      return new;
    end if;
    feature := case new.kind when 'team_run' then 'aai_enabled' else new.kind || '_enabled' end;
  end if;
  if private.workload_admitted(new.actor_id,new.workspace_id,feature) is not true then
    raise exception 'New workload admission paused' using errcode='42501';
  end if;
  return new;
end;
$$;
revoke all on function private.enforce_workload_admission() from public,anon,authenticated;
create trigger admit_job after insert on private.durable_jobs
  for each row execute function private.enforce_workload_admission();
create trigger admit_aai after insert on private.aai_execution_requests
  for each row execute function private.enforce_workload_admission();
