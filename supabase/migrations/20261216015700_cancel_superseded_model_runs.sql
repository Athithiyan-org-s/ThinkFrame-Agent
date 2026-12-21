begin;
-- The objective row lock serializes revision updates with dispatch. A running
-- worker keeps its lease until the existing stop or expiry protocol closes it.
create function private.stop_superseded_model_run() returns trigger
language plpgsql security definer set search_path='' as $$
declare
    j private.durable_jobs%rowtype;
begin
    for j in
        select d.* from private.objective_model_runs b
        join private.durable_jobs d on d.id=b.run_id
            and d.workspace_id=b.workspace_id and d.actor_id=b.actor_id
        where b.objective_id=old.id and b.workspace_id=old.workspace_id
            and b.actor_id=old.actor_id and b.objective_version=old.version
            and d.kind='local_chat' and d.state in ('queued','running')
            and d.cancel_requested_at is null
        for update of d
    loop
        if auth.uid()=j.actor_id and private.job_actor_allowed(j.workspace_id,j.actor_id) then
            perform private.cancel_durable_job_impl(j.id,j.workspace_id);
        else
            -- Retention cleanup can run without an owner JWT. Restrict the
            -- transition to the exact locked job and preserve its running fence.
            update private.durable_jobs set cancel_requested_at=clock_timestamp(),
                updated_at=clock_timestamp(),
                state=case when j.state='queued' then 'cancelled' else j.state end,
                finished_at=case when j.state='queued' then clock_timestamp() else null end,
                error_code=case when j.state='queued' then 'CANCELLED' else null end
            where id=j.id and fence=j.fence returning * into strict j;
            perform private.record_job_event(j,'CANCEL_REQUESTED');
        end if;
    end loop;
    return null;
end;
$$;
revoke all on function private.stop_superseded_model_run() from public,anon,authenticated,service_role;
create trigger stop_superseded_model_run
after update of version,cancelled_at,erased_at on private.objective_intakes
for each row when (old.version is distinct from new.version
    or (old.cancelled_at is null and new.cancelled_at is not null)
    or (old.erased_at is null and new.erased_at is not null))
execute function private.stop_superseded_model_run();
create trigger stop_deleted_model_run after delete on private.objective_intakes
for each row execute function private.stop_superseded_model_run();
commit;
