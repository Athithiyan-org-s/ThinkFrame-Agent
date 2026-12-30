-- AAI-05/06/07. Keep the reviewed revision inside the hashed content.
-- Never infer a revision for an existing artifact from mutable intake.
begin;

create function private.check_aai_artifact_claim() returns trigger
language plpgsql security definer set search_path='' as $$
declare
    claim jsonb := new.provenance->'claim';
    job uuid := (claim->>'p_id')::uuid;
    worker uuid := (claim->>'p_worker')::uuid;
    generation bigint := (claim->>'p_fence')::bigint;
    reviewed jsonb;
    steps jsonb;
begin
    -- Hold the revision, attempt and reservation until the insert commits.
    perform 1 from private.objective_intakes where id=new.objective_id for share;
    perform 1 from private.durable_jobs where id=job for share;
    reviewed := public.read_claimed_aai_objective(job,worker,generation);
    if reviewed is null or (reviewed->>'id')::uuid is distinct from new.objective_id
       or (reviewed->>'actor_id')::uuid is distinct from new.actor_id
       or (reviewed->>'workspace_id')::uuid is distinct from new.workspace_id
       or new.content->'objective_version' is distinct from reviewed->'objective_version' then
        raise exception 'Artifact claim unavailable' using errcode='42501';
    end if;
    select p.steps into steps from private.aai_execution_fences f
    join private.aai_structured_plans p on p.plan_id=f.execution_id
        and p.workspace_id=f.workspace_id and p.actor_id=f.actor_id
    where f.job_id=job and f.worker_id=worker and f.job_fence=generation
        and f.released_at is null and f.execution_id=new.plan_id
        and p.actor_id=new.actor_id and p.workspace_id=new.workspace_id
        and p.objective_id=new.objective_id and p.status='validated'
    limit 1 for share of f,p;
    if steps is null then
        raise exception 'Artifact reservation unavailable' using errcode='42501';
    end if;
    if new.artifact_kind='intermediate' then
        if new.step_id is distinct from new.deliverable_id or not exists (
            select 1 from jsonb_array_elements(steps) s
            where s->>'id'=new.step_id and new.content->>'step_id'=new.step_id
              and new.content->'required'=coalesce(s#>'{arguments,required}','true'::jsonb)
        ) then raise exception 'Artifact step mismatch' using errcode='22023'; end if;
    elsif new.content->>'plan_id' is distinct from new.plan_id::text
       or new.content->>'objective_id' is distinct from new.objective_id::text
       or new.content->'steps_total' is distinct from to_jsonb(jsonb_array_length(steps))
       or jsonb_array_length(new.content->'deliverable_outcomes') is distinct from jsonb_array_length(steps)
       or exists (
           select 1 from jsonb_array_elements(steps) s where not exists (
               select 1 from jsonb_array_elements(new.content->'deliverable_outcomes') outcome
               where outcome->>'deliverable_id'=s->>'id'
                 and outcome->'required'=coalesce(s#>'{arguments,required}','true'::jsonb)
           )
       ) then raise exception 'Artifact plan mismatch' using errcode='22023';
    end if;
    return new;
end;
$$;
revoke all on function private.check_aai_artifact_claim() from public,anon,authenticated,service_role;
create trigger check_aai_artifact_claim before insert on private.aai_deliverable_artifacts
for each row execute function private.check_aai_artifact_claim();

-- The public invoker RPCs keep their existing signatures and grants. Scope
-- checks must also protect callers using them directly, outside Core.
create function private.retained_artifact_revision(w uuid, a uuid, target uuid)
returns integer language plpgsql security invoker set search_path='' as $$
declare
    revision integer;
begin
    select o.version into revision from private.objective_intakes o
    join public.workspace_members m on m.workspace_id=o.workspace_id and m.user_id=o.actor_id
    where o.id=target and o.workspace_id=w and o.actor_id=a and m.status='active'
      and o.cancelled_at is null and o.erased_at is null and o.expires_at>clock_timestamp()
    for share of o,m;
    if revision is null or private.job_actor_allowed(w,a) is not true then
        raise exception 'Artifact scope unavailable' using errcode='42501';
    end if;
    return revision;
end;
$$;
revoke all on function private.retained_artifact_revision(uuid,uuid,uuid) from public,anon,authenticated,service_role;

create or replace function private.publish_deliverable_artifact_impl(
    p_workspace uuid,
    p_artifact_id uuid
) returns jsonb
language plpgsql security definer set search_path='' as $$
declare
    actor uuid := auth.uid();
    row_value private.aai_deliverable_artifacts%rowtype;
    v_receipt text;
    revision integer;
begin
    if actor is null or p_workspace is null or p_artifact_id is null then
        raise exception 'Artifact scope unavailable' using errcode='42501';
    end if;

    select * into row_value
    from private.aai_deliverable_artifacts
    where id = p_artifact_id and workspace_id = p_workspace and actor_id = actor
    for update;

    if row_value.id is null then
        return jsonb_build_object('outcome', 'NOT_FOUND');
    end if;
    revision := private.retained_artifact_revision(p_workspace,actor,row_value.objective_id);
    if row_value.status = 'published' then
        return jsonb_build_object('outcome', 'ALREADY_PUBLISHED',
            'receipt_digest', row_value.publication_receipt_digest);
    end if;
    if row_value.status <> 'draft' then
        return jsonb_build_object('outcome', 'NOT_PUBLISHABLE', 'status', row_value.status);
    end if;

    -- Previously stored unversioned drafts retain their exact-ID publication
    -- contract. New inserts always have a reviewed revision.
    if row_value.content ? 'objective_version'
       and row_value.content->'objective_version' is distinct from to_jsonb(revision) then
        return jsonb_build_object('outcome','STALE_REVISION');
    end if;
    v_receipt := encode(extensions.digest(convert_to(row_value.id::text || ':' ||
        coalesce(row_value.content_digest, '') || ':' || row_value.version::text, 'UTF8'), 'sha256'), 'hex');

    update private.aai_deliverable_artifacts
    set status = 'published', published_at = clock_timestamp(),
        publication_receipt_digest = v_receipt, updated_at = clock_timestamp()
    where id = p_artifact_id;

    return jsonb_build_object('outcome', 'PUBLISHED', 'artifact_id', p_artifact_id,
        'receipt_digest', v_receipt);
end;
$$;

create or replace function private.read_deliverable_artifacts_impl(
    p_workspace uuid,
    p_objective_id uuid,
    p_limit integer
) returns jsonb
language plpgsql security definer set search_path='' as $$
declare
    actor uuid := auth.uid();
    result jsonb;
begin
    if actor is null or p_workspace is null or p_objective_id is null then
        raise exception 'Artifact scope unavailable' using errcode='42501';
    end if;
    perform private.retained_artifact_revision(p_workspace,actor,p_objective_id);
    select coalesce(jsonb_agg(to_jsonb(x)-'provenance'-'storage_ref' order by x.created_at desc,x.id), '[]'::jsonb) into result
    from (
        select a.* from private.aai_deliverable_artifacts a
        where a.workspace_id = p_workspace and a.actor_id = actor
          and a.objective_id = p_objective_id
          and a.status in ('draft','published')
        order by a.created_at desc,a.id
        limit greatest(1,least(coalesce(p_limit, 20), 50))
    ) x;
    return result;
end;
$$;

commit;
