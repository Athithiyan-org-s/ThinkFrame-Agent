-- AAI-04/06. Preserve the existing claim and plan checks, and verify the
-- receipt chain inside the same transaction that stores each draft.
begin;

create function private.check_aai_artifact_evidence() returns trigger
language plpgsql security definer set search_path='' as $$
declare
    matched integer;
    succeeded integer;
begin
    if new.artifact_kind='intermediate' then
        perform 1 from private.aai_execution_steps e
        where e.id=(new.provenance->>'execution_step_id')::uuid
          and e.workspace_id=new.workspace_id and e.actor_id=new.actor_id
          and e.plan_id=new.plan_id and e.step_id=new.step_id
          and e.status in ('completed','failed','skipped') and e.status=new.content->>'step_status'
          and new.content->'success'=to_jsonb(e.status='completed')
          and coalesce(new.content->'result','null'::jsonb)=coalesce(e.result,'null'::jsonb)
          and new.content->>'error' is not distinct from e.error
        for share;
        if not found then
            raise exception 'Execution receipt mismatch' using errcode='22023';
        end if;
    else
        -- Require a distinct, visible intermediate from this attempt for
        -- every declared outcome. UUID lookup keeps this bounded by plan size.
        select count(distinct a.step_id),count(*) filter (where a.content->'success'='true'::jsonb)
        into matched,succeeded
        from jsonb_array_elements(new.content->'deliverable_outcomes') d
        join private.aai_deliverable_artifacts a on a.id=(d->>'artifact_id')::uuid
        where a.workspace_id=new.workspace_id and a.actor_id=new.actor_id
          and a.plan_id=new.plan_id and a.objective_id=new.objective_id
          and a.artifact_kind='intermediate' and a.status in ('draft','published')
          and a.provenance->'claim'=new.provenance->'claim'
          and a.content->'objective_version'=new.content->'objective_version'
          and a.step_id=d->>'deliverable_id' and a.content_digest=d->>'digest'
          and a.content->'step_status'=d->'step_status' and a.content->'success'=d->'success'
          and a.content->'required'=d->'required';
        if matched=0 or new.content->'steps_total' is distinct from to_jsonb(matched)
           or new.content->'steps_succeeded' is distinct from to_jsonb(succeeded)
           or new.content->'execution_complete' is distinct from to_jsonb(matched=succeeded)
           or new.content->'step_artifacts_saved' is distinct from 'true'::jsonb then
            raise exception 'Synthesis receipt mismatch' using errcode='22023';
        end if;
    end if;
    return new;
end;
$$;
revoke all on function private.check_aai_artifact_evidence() from public,anon,authenticated,service_role;
create trigger check_aai_artifact_evidence before insert on private.aai_deliverable_artifacts
for each row execute function private.check_aai_artifact_evidence();

commit;
