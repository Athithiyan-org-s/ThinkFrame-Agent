-- Do not consume the sole team_run request if a required capability
-- already lacks a live owner grant. Worker and dispatch checks still apply.
begin;
create function private.guard_required_aai_tools() returns trigger
language plpgsql security definer set search_path='' as $$
declare
  contract jsonb; item jsonb; found_required boolean:=false;
begin
  select i.intake into contract from private.objective_intakes i
    where i.id=new.objective_id and i.actor_id=new.actor_id and i.workspace_id=new.workspace_id
      and i.version=new.objective_version and i.admitted_proposal is null
      and i.cancelled_at is null and i.erased_at is null and i.expires_at>clock_timestamp()
    for update;
  if not found or auth.uid() is distinct from new.actor_id
    or private.workspace_feature_allowed(new.workspace_id,'agents') is not true
    or private.workspace_feature_allowed(new.workspace_id,'tools') is not true
    or (contract->>'deadline')::timestamptz<=clock_timestamp() then
    raise exception 'Current tool objective required' using errcode='42501';
  end if;
  for item in select value from jsonb_array_elements(contract->'deliverables')
    where value->'required' is distinct from 'false'::jsonb order by value#>>'{operation,tool}' loop
    found_required:=true;
    if item ? 'when' or item#>>'{operation,action}' is distinct from 'tool' then
      raise exception 'Required operation unavailable' using errcode='23505'; end if;
    perform 1 from private.aai_sandbox_permissions g join public.workspace_members m
      on m.workspace_id=g.workspace_id and m.user_id=g.granted_by and m.role='owner' and m.status='active'
      where g.workspace_id=new.workspace_id and g.capability=item#>>'{operation,tool}'
        and g.expires_at>clock_timestamp() for share of g,m;
    if not found then raise exception 'Required permission unavailable' using errcode='23505'; end if;
  end loop;
  if not found_required then raise exception 'No required operations' using errcode='23505'; end if;
  return new;
end $$;
revoke all on function private.guard_required_aai_tools() from public,anon,authenticated,service_role;
create trigger guard_required_aai_tools before insert on private.aai_execution_requests
  for each row execute function private.guard_required_aai_tools();
commit;
