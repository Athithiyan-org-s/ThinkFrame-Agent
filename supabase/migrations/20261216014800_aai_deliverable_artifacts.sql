-- Durable deliverable-artifact ledger and publication (Mission v12.0 Unit 254).
-- Connects AAI execution results to deliverable-associated artifacts with
-- provenance, bounded content, versioning, reserved storage references, and
-- owner-authorized publication with immutable receipts. An objective is never
-- complete merely because execution returned a response: artifacts are tied to
-- the requested deliverables and to authoritative execution outcomes.
-- Forward-only; preserves all prior migrations, schemas, RLS and RPC contracts.
begin;

create table private.aai_deliverable_artifacts (
    id uuid primary key default gen_random_uuid(),
    workspace_id uuid not null,
    actor_id uuid not null,
    plan_id uuid not null,
    objective_id uuid not null,
    deliverable_id text,
    step_id text,
    artifact_kind text not null check (artifact_kind in ('intermediate','final')),
    title text not null check (octet_length(title) <= 200),
    content jsonb check (content is null or (jsonb_typeof(content) = 'object' and octet_length(content::text) <= 8192)),
    content_digest text check (content_digest is null or content_digest ~ '^[a-f0-9]{64}$'),
    version integer not null default 1 check (version between 1 and 100),
    storage_ref text check (storage_ref is null or octet_length(storage_ref) <= 500),
    provenance jsonb not null default '{}'::jsonb check (jsonb_typeof(provenance) = 'object' and octet_length(provenance::text) <= 2048),
    status text not null default 'draft' check (status in ('draft','published','superseded','revoked')),
    published_at timestamptz,
    publication_receipt_digest text check (publication_receipt_digest is null or publication_receipt_digest ~ '^[a-f0-9]{64}$'),
    created_at timestamptz not null default statement_timestamp(),
    updated_at timestamptz not null default statement_timestamp(),
    check (status <> 'published' or published_at is not null),
    check (status <> 'published' or publication_receipt_digest is not null)
);

create index aai_deliverable_artifacts_objective on private.aai_deliverable_artifacts(objective_id, created_at desc);
create index aai_deliverable_artifacts_plan on private.aai_deliverable_artifacts(plan_id);
create index aai_deliverable_artifacts_owner on private.aai_deliverable_artifacts(workspace_id, actor_id, created_at desc);

-- Deny-by-default at the table level; every access path is a scoped RPC below.
alter table private.aai_deliverable_artifacts enable row level security;
alter table private.aai_deliverable_artifacts force row level security;
revoke all on private.aai_deliverable_artifacts from public,anon,authenticated,service_role;

-- Worker-side artifact recording (service_role only): the trusted worker
-- persists intermediate and final artifacts from actual execution results.
create or replace function private.record_deliverable_artifact_impl(
    p_workspace uuid,
    p_actor uuid,
    p_plan_id uuid,
    p_objective_id uuid,
    p_deliverable_id text,
    p_step_id text,
    p_artifact_kind text,
    p_title text,
    p_content jsonb,
    p_version integer,
    p_storage_ref text,
    p_provenance jsonb
) returns jsonb
language plpgsql security definer set search_path='' as $$
declare
    v_id uuid := gen_random_uuid();
    v_digest text;
begin
    if auth.role() is distinct from 'service_role' then
        raise exception 'Forbidden' using errcode='42501';
    end if;
    if p_workspace is null or p_actor is null or p_plan_id is null or p_objective_id is null then
        raise exception 'Invalid artifact scope' using errcode='22023';
    end if;
    if p_artifact_kind is null or p_artifact_kind not in ('intermediate','final') then
        raise exception 'Invalid artifact kind' using errcode='22023';
    end if;
    if p_title is null or btrim(p_title) = '' or octet_length(p_title) > 200 then
        raise exception 'Invalid artifact title' using errcode='22023';
    end if;
    if p_content is not null and (jsonb_typeof(p_content) is distinct from 'object'
            or octet_length(p_content::text) > 8192) then
        raise exception 'Invalid artifact content' using errcode='22023';
    end if;

    v_digest := encode(extensions.digest(convert_to(coalesce(p_content, '{}'::jsonb)::text, 'UTF8'), 'sha256'), 'hex');

    insert into private.aai_deliverable_artifacts (
        id, workspace_id, actor_id, plan_id, objective_id, deliverable_id, step_id,
        artifact_kind, title, content, content_digest,
        version, storage_ref, provenance, status, created_at, updated_at
    ) values (
        v_id, p_workspace, p_actor, p_plan_id, p_objective_id, p_deliverable_id, p_step_id,
        p_artifact_kind, btrim(p_title), p_content, v_digest,
        coalesce(p_version, 1), p_storage_ref,
        coalesce(p_provenance, '{}'::jsonb), 'draft', statement_timestamp(), statement_timestamp()
    );

    return jsonb_build_object('artifact_id', v_id, 'content_digest', v_digest, 'status', 'draft');
end;
$$;

revoke all on function private.record_deliverable_artifact_impl(uuid,uuid,uuid,uuid,text,text,text,text,jsonb,integer,text,jsonb) from public,anon,authenticated,service_role;
grant execute on function private.record_deliverable_artifact_impl(uuid,uuid,uuid,uuid,text,text,text,text,jsonb,integer,text,jsonb) to service_role;

create or replace function public.record_deliverable_artifact(
    p_workspace uuid, p_actor uuid, p_plan_id uuid, p_objective_id uuid,
    p_deliverable_id text, p_step_id text, p_artifact_kind text, p_title text,
    p_content jsonb, p_version integer, p_storage_ref text, p_provenance jsonb
) returns jsonb
language sql security invoker set search_path='' as $$
select private.record_deliverable_artifact_impl(p_workspace, p_actor, p_plan_id, p_objective_id,
    p_deliverable_id, p_step_id, p_artifact_kind, p_title, p_content, p_version, p_storage_ref, p_provenance);
$$;

revoke all on function public.record_deliverable_artifact(uuid,uuid,uuid,uuid,text,text,text,text,jsonb,integer,text,jsonb) from public,anon,authenticated,service_role;
grant execute on function public.record_deliverable_artifact(uuid,uuid,uuid,uuid,text,text,text,text,jsonb,integer,text,jsonb) to service_role;

-- Owner-authorized publication with an immutable receipt. Only the owning actor
-- publishes, only a draft artifact is published, and the receipt binds the
-- published content digest. Publication never resurrects a revoked artifact.
create or replace function private.publish_deliverable_artifact_impl(
    p_workspace uuid,
    p_artifact_id uuid
) returns jsonb
language plpgsql security definer set search_path='' as $$
declare
    actor uuid := auth.uid();
    row_value private.aai_deliverable_artifacts%rowtype;
    v_receipt text;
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
    if row_value.status = 'published' then
        return jsonb_build_object('outcome', 'ALREADY_PUBLISHED',
            'receipt_digest', row_value.publication_receipt_digest);
    end if;
    if row_value.status <> 'draft' then
        return jsonb_build_object('outcome', 'NOT_PUBLISHABLE', 'status', row_value.status);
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

revoke all on function private.publish_deliverable_artifact_impl(uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function private.publish_deliverable_artifact_impl(uuid,uuid) to service_role;
-- The owner-authorized wrapper is invoker-granted to authenticated; the impl is
-- auth.uid()-scoped, so the calling owner also needs impl EXECUTE for the
-- invoker wrapper's internal call to resolve.
grant execute on function private.publish_deliverable_artifact_impl(uuid,uuid) to authenticated;

create or replace function public.publish_deliverable_artifact(
    p_workspace uuid,
    p_artifact_id uuid
) returns jsonb
language sql security invoker set search_path='' as $$
select private.publish_deliverable_artifact_impl(p_workspace, p_artifact_id);
$$;

revoke all on function public.publish_deliverable_artifact(uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function public.publish_deliverable_artifact(uuid,uuid) to authenticated;

-- Owner-scoped artifact read for an objective (bounded recent list).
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
    select coalesce(jsonb_agg(row_to_json(x) order by x.created_at desc), '[]'::jsonb) into result
    from (
        select a.* from private.aai_deliverable_artifacts a
        where a.workspace_id = p_workspace and a.actor_id = actor
          and a.objective_id = p_objective_id
        order by a.created_at desc
        limit least(coalesce(p_limit, 20), 50)
    ) x;
    return result;
end;
$$;

revoke all on function private.read_deliverable_artifacts_impl(uuid,uuid,integer) from public,anon,authenticated,service_role;
grant execute on function private.read_deliverable_artifacts_impl(uuid,uuid,integer) to service_role;
-- Owner-scoped read: the invoker wrapper's internal call requires the calling
-- owner to hold impl EXECUTE; the impl is auth.uid()-scoped.
grant execute on function private.read_deliverable_artifacts_impl(uuid,uuid,integer) to authenticated;

create or replace function public.read_deliverable_artifacts(
    p_workspace uuid,
    p_objective_id uuid,
    p_limit integer
) returns jsonb
language sql security invoker set search_path='' as $$
select private.read_deliverable_artifacts_impl(p_workspace, p_objective_id, p_limit);
$$;

revoke all on function public.read_deliverable_artifacts(uuid,uuid,integer) from public,anon,authenticated,service_role;
grant execute on function public.read_deliverable_artifacts(uuid,uuid,integer) to authenticated;

commit;