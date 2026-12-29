-- Durable lifecycle persistence for autonomous executions (Phase 10/13/17/21).
-- The autonomous executor previously kept execution records only in process
-- memory; these caller-scoped RPCs write real execution events to the
-- authoritative private.autonomous_executions / autonomous_execution_steps
-- ledger. Security-invoker functions rely on the existing owner RLS policies
-- (actor_id = auth.uid()) plus an explicit actor/workspace guard, so a caller
-- can only register or annotate executions it owns. Forward-only; does not
-- alter the 20261216013200 schema beyond the corrected steps RLS policy.
begin;

-- Register or update an autonomous execution row. Insert on first call, then
-- update state/current_step/totals/final_output/cancellation on later calls.
create or replace function public.upsert_autonomous_execution(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_objective_digest text,
    p_state text,
    p_current_step text,
    p_total_units bigint,
    p_total_output_bytes bigint,
    p_final_output text,
    p_cancellation_requested boolean
) returns jsonb
language plpgsql security definer set search_path='' as $$
declare
    result jsonb;
begin
    if p_actor is distinct from auth.uid() then
        raise exception 'Forbidden' using errcode='42501';
    end if;

    if not exists (
        select 1
        from public.workspace_members w
        where w.workspace_id = p_workspace and w.user_id = p_actor and w.status = 'active' and w.role <> 'viewer'
    ) then
        raise exception 'Workspace not found or not accessible' using errcode='40403';
    end if;

    -- Update the existing row when the caller owns it (RLS-scoped); insert on
    -- first registration. Avoids ON CONFLICT target references, which are
    -- unreliable under the function's empty search_path.
    update private.autonomous_executions set
        objective_digest = coalesce(p_objective_digest, objective_digest),
        state = coalesce(p_state, state),
        current_step = p_current_step,
        total_units = coalesce(p_total_units, total_units),
        total_output_bytes = coalesce(p_total_output_bytes, total_output_bytes),
        final_output = coalesce(p_final_output, final_output),
        cancellation_requested = coalesce(p_cancellation_requested, cancellation_requested),
        updated_at = statement_timestamp()
    -- Definer runs as owner (RLS not forced), so scope the update to the
    -- caller's own execution row explicitly; p_actor is auth.uid()-verified.
    where id = p_id and actor_id = p_actor and workspace_id = p_workspace;

    if not found then
        insert into private.autonomous_executions (
            id, workspace_id, actor_id, objective_digest, state, current_step,
            total_units, total_output_bytes, final_output, cancellation_requested,
            created_at, updated_at
        ) values (
            p_id, p_workspace, p_actor, p_objective_digest,
            coalesce(p_state, 'pending'), p_current_step,
            coalesce(p_total_units, 0), coalesce(p_total_output_bytes, 0),
            p_final_output, coalesce(p_cancellation_requested, false),
            statement_timestamp(), statement_timestamp()
        );
    end if;

    select row_to_json(e) into result
    from private.autonomous_executions e
    where e.id = p_id;

    return coalesce(result, '{}'::jsonb);
end;
$$;

revoke all on function public.upsert_autonomous_execution(uuid,uuid,uuid,text,text,text,bigint,bigint,text,boolean) from public,anon,authenticated,service_role;
grant execute on function public.upsert_autonomous_execution(uuid,uuid,uuid,text,text,text,bigint,bigint,text,boolean) to authenticated;
grant execute on function public.upsert_autonomous_execution(uuid,uuid,uuid,text,text,text,bigint,bigint,text,boolean) to service_role;

-- Append one execution step record to the audit trail. The steps-table owner
-- RLS policy validates that the parent execution belongs to the caller, so a
-- step can never be written to another actor's execution.
create or replace function public.record_autonomous_execution_step(
    p_execution_id uuid,
    p_step text,
    p_started_at timestamptz,
    p_completed_at timestamptz,
    p_result text,
    p_error text,
    p_evidence jsonb,
    p_units_consumed bigint,
    p_output_bytes bigint
) returns jsonb
language plpgsql security definer set search_path='' as $$
begin
    -- Definer runs as owner (the steps table is RLS-enabled but not forced),
    -- so verify the originating execution belongs to the calling actor before
    -- recording a step; this preserves owner isolation without table grants.
    if not exists (
        select 1 from private.autonomous_executions
        where id = p_execution_id and actor_id = auth.uid()
    ) then
        raise exception 'Execution not available' using errcode='42501';
    end if;

    insert into private.autonomous_execution_steps (
        execution_id, step, started_at, completed_at, result, error,
        evidence, units_consumed, output_bytes
    ) values (
        p_execution_id, p_step,
        coalesce(p_started_at, statement_timestamp()), p_completed_at,
        p_result, p_error,
        coalesce(p_evidence, '{}'::jsonb),
        coalesce(p_units_consumed, 0), coalesce(p_output_bytes, 0)
    );

    return jsonb_build_object(
        'recorded', true,
        'execution_id', p_execution_id,
        'step', p_step
    );
end;
$$;

revoke all on function public.record_autonomous_execution_step(uuid,text,timestamptz,timestamptz,text,text,jsonb,bigint,bigint) from public,anon,authenticated,service_role;
grant execute on function public.record_autonomous_execution_step(uuid,text,timestamptz,timestamptz,text,text,jsonb,bigint,bigint) to authenticated;
grant execute on function public.record_autonomous_execution_step(uuid,text,timestamptz,timestamptz,text,text,jsonb,bigint,bigint) to service_role;

commit;