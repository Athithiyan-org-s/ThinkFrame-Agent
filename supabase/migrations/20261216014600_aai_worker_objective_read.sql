-- Trusted service-role objective read for the AAI autonomous worker.
-- The user-scoped objective_intake RPC derives its actor from auth.uid(), which
-- is null for a service-role worker, so the AAI chain could not run under the
-- trusted worker boundary. This adds a dedicated, fail-closed, scope-explicit
-- read used only by the trusted AAI worker. It does not weaken any existing
-- restriction, expose credentials, or permit cross-tenant access: the private
-- implementation is service_role-gated and reads only the exact objective
-- identified by (workspace, actor, objective). Forward-only; preserves all
-- prior migrations and their recorded identities.
begin;

create or replace function private.read_objective_for_worker_impl(
    p_workspace uuid,
    p_actor uuid,
    p_objective_id uuid
) returns jsonb
language plpgsql security definer set search_path='' as $$
declare
    row_value private.objective_intakes%rowtype;
begin
    if auth.role() is distinct from 'service_role' then
        raise exception 'Forbidden' using errcode='42501';
    end if;

    if p_workspace is null or p_actor is null or p_objective_id is null then
        raise exception 'Invalid objective scope' using errcode='22023';
    end if;

    select * into row_value
    from private.objective_intakes
    where id = p_objective_id
      and workspace_id = p_workspace
      and actor_id = p_actor;

    if row_value.id is null then
        return null;
    end if;

    -- Never serve an erased or expired objective to the worker.
    if row_value.erased_at is not null or row_value.expires_at <= clock_timestamp() then
        return null;
    end if;

    return jsonb_build_object(
        'id', row_value.id,
        'workspace_id', row_value.workspace_id,
        'actor_id', row_value.actor_id,
        'version', row_value.version,
        'intake', row_value.intake,
        'cancelled_at', row_value.cancelled_at
    );
end;
$$;

revoke all on function private.read_objective_for_worker_impl(uuid,uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function private.read_objective_for_worker_impl(uuid,uuid,uuid) to service_role;

create or replace function public.read_objective_for_worker(
    p_workspace uuid,
    p_actor uuid,
    p_objective_id uuid
) returns jsonb
language sql security invoker set search_path='' as $$
select private.read_objective_for_worker_impl(p_workspace, p_actor, p_objective_id);
$$;

revoke all on function public.read_objective_for_worker(uuid,uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function public.read_objective_for_worker(uuid,uuid,uuid) to service_role;

commit;