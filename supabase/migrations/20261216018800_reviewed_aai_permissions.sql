-- Compare the reviewed grant under a row lock. An absent grant also needs
-- insert arbitration because SELECT FOR UPDATE cannot lock a missing row.
begin;
create function public.change_reviewed_aai_permission(
    p_workspace uuid, p_id uuid, p_version integer, p_capability text,
    p_enabled boolean, p_expected_expiry timestamptz
) returns jsonb language plpgsql security definer set search_path='' as $$
declare
    actor uuid := auth.uid();
    prior private.aai_sandbox_permissions%rowtype;
    until_at timestamptz;
begin
    if actor is null or private.has_workspace_role(p_workspace,array['owner']) is not true
       or private.job_actor_allowed(p_workspace,actor) is not true then
        raise exception 'Forbidden' using errcode='42501';
    end if;
    if p_capability is null or p_capability not in ('text_stats','line_diff','sha256')
       or p_enabled is distinct from (p_expected_expiry is null) then
        raise exception 'Invalid permission change' using errcode='22023';
    end if;
    perform 1 from private.objective_intakes i
      where i.id=p_id and i.workspace_id=p_workspace and i.actor_id=actor
        and i.version=p_version and i.admitted_proposal is null
        and i.erased_at is null and i.cancelled_at is null and i.expires_at>clock_timestamp()
        and exists(select from jsonb_array_elements(i.intake->'deliverables') d
                   where d#>>'{operation,action}'='tool' and d#>>'{operation,tool}'=p_capability
                     and d->>'when' is null)
      for share;
    if not found then raise exception 'Objective changed' using errcode='23505'; end if;

    -- Materialize a missing key as inactive inside this transaction. The
    -- unique key serializes concurrent first grants. Only the existing
    -- owner-checked function below can issue a live grant.
    if p_enabled then
        insert into private.aai_sandbox_permissions(workspace_id,capability,granted_by,expires_at)
        values(p_workspace,p_capability,actor,clock_timestamp()) on conflict do nothing;
    end if;
    select * into prior from private.aai_sandbox_permissions
      where workspace_id=p_workspace and capability=p_capability for update;
    if not found then raise exception 'Permission changed' using errcode='23505'; end if;

    perform 1 from public.workspace_members m
      where m.workspace_id=p_workspace and m.user_id=prior.granted_by
        and m.role='owner' and m.status='active' for share;
    if found and prior.expires_at>clock_timestamp() then
        until_at := prior.expires_at;
    end if;
    if until_at is distinct from p_expected_expiry then
        raise exception 'Permission changed' using errcode='23505';
    end if;
    return public.set_aai_sandbox_permission(p_workspace,p_capability,p_enabled);
end $$;
revoke all on function public.change_reviewed_aai_permission(uuid,uuid,integer,text,boolean,timestamptz)
  from public,anon,service_role;
grant execute on function public.change_reviewed_aai_permission(uuid,uuid,integer,text,boolean,timestamptz)
  to authenticated;
commit;
