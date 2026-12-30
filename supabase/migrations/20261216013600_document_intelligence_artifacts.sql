-- Document and artifact intelligence for Phase 15/25.
-- Advisory only; PostgreSQL admission remains authoritative.
begin;

-- Document metadata tracking for processing operations.
create table if not exists private.document_metadata (
    id uuid primary key default gen_random_uuid(),
    workspace_id uuid not null,
    actor_id uuid not null,
    format text not null check (format in ('pdf','docx','xlsx','pptx','txt','markdown','csv','json','html','source_code','image','audio','video')),
    title text not null check (length(title) >= 1 and length(title) <= 256),
    size_bytes bigint not null check (size_bytes >= 0),
    content_hash text not null check (content_hash ~ '^[0-9a-f]{64}$'),
    page_count integer check (page_count >= 0),
    word_count integer check (word_count >= 0),
    created_at timestamptz not null default statement_timestamp(),
    modified_at timestamptz,
    author_id uuid
);

alter table private.document_metadata
    add constraint document_metadata_workspace_fkey foreign key (workspace_id) references public.workspaces(id);

create index if not exists document_metadata_workspace_idx on private.document_metadata(workspace_id, actor_id, created_at desc);

alter table private.document_metadata enable row level security;
create policy document_metadata_owner_policy on private.document_metadata
    for all to authenticated using (actor_id = auth.uid());

-- Artifacts with versioning, ownership, sharing, and publication tracking.
create table if not exists private.artifacts (
    id uuid primary key default gen_random_uuid(),
    workspace_id uuid not null,
    owner_id uuid not null,
    artifact_type text not null check (artifact_type in ('document','spreadsheet','presentation','report','chart','diagram','code_artifact','media','template')),
    format text not null check (format in ('pdf','docx','xlsx','pptx','txt','markdown','csv','json','html','source_code','image','audio','video')),
    title text not null check (length(title) >= 1 and length(title) <= 256),
    size_bytes bigint not null check (size_bytes >= 0),
    content_hash text not null check (content_hash ~ '^[0-9a-f]{64}$'),
    version integer not null check (version >= 1) default 1,
    parent_artifact_id uuid,
    metadata jsonb not null default '{}'::jsonb,
    provenance jsonb not null default '{}'::jsonb,
    visibility text not null check (visibility in ('private','workspace','public')) default 'private',
    tags text[] not null default '{}',
    created_at timestamptz not null default statement_timestamp(),
    updated_at timestamptz not null default statement_timestamp()
);

alter table private.artifacts
    add constraint artifacts_workspace_fkey foreign key (workspace_id) references public.workspaces(id);

create index if not exists artifacts_workspace_idx on private.artifacts(workspace_id, owner_id, created_at desc);
create index if not exists artifacts_parent_idx on private.artifacts(parent_artifact_id);
create index if not exists artifacts_type_idx on private.artifacts(artifact_type, format);

alter table private.artifacts enable row level security;
create policy artifacts_owner_policy on private.artifacts
    for select to authenticated using (exists (select 1 from public.workspace_members m where m.workspace_id=artifacts.workspace_id and m.user_id=auth.uid() and m.status='active') and (owner_id=auth.uid() or visibility in ('workspace','public'))); 

-- Artifact versions for version history and restoration.
create table if not exists private.artifact_versions (
    id uuid primary key default gen_random_uuid(),
    artifact_id uuid not null references private.artifacts(id) on delete cascade,
    version integer not null check (version >= 1),
    content_hash text not null check (content_hash ~ '^[0-9a-f]{64}$'),
    content bytea not null,
    size_bytes bigint not null check (size_bytes >= 0),
    created_at timestamptz not null default statement_timestamp(),
    created_by uuid not null,
    change_description text,
    unique (artifact_id,version)
);

alter table private.artifact_versions
    add constraint artifact_versions_artifact_fkey foreign key (artifact_id) references private.artifacts(id);

create index if not exists artifact_versions_artifact_idx on private.artifact_versions(artifact_id, version desc);

alter table private.artifact_versions enable row level security;
create policy artifact_versions_owner_policy on private.artifact_versions
    for select to authenticated using (exists (select 1 from private.artifacts a where a.id=artifact_id));

-- Register artifact creation function.
create function private.create_artifact_impl(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_artifact_type text,
    p_format text,
    p_title text,
    p_content bytea,
    p_visibility text,
    p_parent_artifact_id uuid,
    p_metadata jsonb,
    p_tags text[]
) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare
    artifact_id uuid;
    size_bytes bigint;
    content_hash text;
begin
    if auth.role() is distinct from 'service_role' or not exists (
        select from public.workspace_members m where m.user_id=p_actor
        and m.workspace_id=p_workspace and m.status='active'
    ) then
        raise exception 'Forbidden' using errcode='42501';
    end if;

    if p_content is null or octet_length(p_content) = 0 then
        raise exception 'Content cannot be empty' using errcode='22023';
    end if;

    size_bytes := octet_length(p_content);
    content_hash := encode(extensions.digest(p_content, 'sha256'), 'hex');

    -- Check for duplicate content hash in workspace
    if exists (select 1 from private.artifacts a where a.content_hash = encode(extensions.digest(p_content, 'sha256'), 'hex') and workspace_id = p_workspace and owner_id = p_actor) then
        raise exception 'Artifact with identical content already exists' using errcode='23505';
    end if;

    insert into private.artifacts (
        id, workspace_id, owner_id, artifact_type, format, title,
        size_bytes, content_hash, parent_artifact_id, metadata,
        provenance, visibility, tags, created_at, updated_at
    ) values (
        p_id, p_workspace, p_actor, p_artifact_type, p_format, p_title,
        size_bytes, encode(extensions.digest(p_content, 'sha256'), 'hex'), p_parent_artifact_id, p_metadata,
        jsonb_build_object(
            'source', 'creation',
            'created_at', statement_timestamp(),
            'created_by', p_actor
        ),
        p_visibility, p_tags, statement_timestamp(), statement_timestamp()
    ) returning id into artifact_id;

    insert into private.artifact_versions (
        artifact_id, version, content_hash, content, size_bytes,
        created_at, created_by, change_description
    ) values (
        artifact_id, 1, encode(extensions.digest(p_content, 'sha256'), 'hex'), p_content, size_bytes,
        statement_timestamp(), p_actor, 'Initial creation'
    );

    return jsonb_build_object(
        'artifact_id', artifact_id,
        'workspace_id', p_workspace,
        'owner_id', p_actor,
        'artifact_type', p_artifact_type,
        'format', p_format,
        'title', p_title,
        'size_bytes', size_bytes,
        'content_hash', encode(extensions.digest(p_content, 'sha256'), 'hex'),
        'version', 1,
        'visibility', p_visibility,
        'tags', p_tags,
        'created_at', statement_timestamp(),
        'state', 'created'
    );
end
$body$;
revoke all on function private.create_artifact_impl(uuid,uuid,uuid,text,text,text,bytea,text,uuid,jsonb,text[]) from public,anon,authenticated,service_role;
grant execute on function private.create_artifact_impl(uuid,uuid,uuid,text,text,text,bytea,text,uuid,jsonb,text[]) to service_role;

create function public.create_artifact(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_artifact_type text,
    p_format text,
    p_title text,
    p_content bytea,
    p_visibility text,
    p_parent_artifact_id uuid,
    p_metadata jsonb,
    p_tags text[]
) returns jsonb
language sql security invoker set search_path='' as $$
select private.create_artifact_impl(p_id, p_workspace, p_actor, p_artifact_type, p_format, p_title, p_content, p_visibility, p_parent_artifact_id, p_metadata, p_tags);
$$;
revoke all on function public.create_artifact(uuid,uuid,uuid,text,text,text,bytea,text,uuid,jsonb,text[]) from public,anon,authenticated,service_role;
grant execute on function public.create_artifact(uuid,uuid,uuid,text,text,text,bytea,text,uuid,jsonb,text[]) to service_role;

-- Update artifact function.
create function private.update_artifact_impl(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_artifact_id uuid,
    p_content bytea,
    p_title text,
    p_metadata jsonb,
    p_visibility text,
    p_tags text[],
    p_change_description text
) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare
    artifact_record jsonb;
    new_version integer;
    size_bytes bigint;
    content_hash text;
    new_version_id uuid;
begin
    if auth.role() is distinct from 'service_role' or not exists (
        select from public.workspace_members m where m.user_id=p_actor
        and m.workspace_id=p_workspace and m.status='active'
    ) then
        raise exception 'Forbidden' using errcode='42501';
    end if;

    select into artifact_record row_to_json(t)
    from private.artifacts t
    where t.id = p_artifact_id and t.workspace_id = p_workspace and t.owner_id = p_actor
    for update;

    if artifact_record is null then
        raise exception 'Artifact not found or not accessible' using errcode='P0002';
    end if;

    if (artifact_record->>'owner_id')::uuid is distinct from p_actor then
        raise exception 'Only owner can update artifact' using errcode='42501';
    end if;

    new_version := (artifact_record->>'version')::integer + 1;

    if p_content is null then
        select v.content into strict p_content from private.artifact_versions v
        where v.artifact_id=p_artifact_id and v.version=new_version-1;
    end if;
    if p_content is not null then
        size_bytes := octet_length(p_content);
        content_hash := encode(extensions.digest(p_content, 'sha256'), 'hex');
    else
        size_bytes := (artifact_record->>'size_bytes')::bigint;
        content_hash := (artifact_record->>'content_hash')::text;
    end if;

    update private.artifacts
    set content_hash = encode(extensions.digest(p_content, 'sha256'), 'hex'),
        size_bytes = octet_length(p_content),
        version = new_version,
        title = coalesce(p_title, artifact_record->>'title'),
        metadata = coalesce(p_metadata, artifact_record->'metadata'),
        visibility = coalesce(p_visibility, artifact_record->>'visibility'),
        tags = coalesce(p_tags, tags),
        updated_at = statement_timestamp()
    where id = p_artifact_id and workspace_id = p_workspace and owner_id = p_actor;

    if p_content is not null then
        insert into private.artifact_versions (
            artifact_id, version, content_hash, content, size_bytes,
            created_at, created_by, change_description
        ) values (
            p_artifact_id, new_version, encode(extensions.digest(p_content, 'sha256'), 'hex'),
            p_content, size_bytes, statement_timestamp(), p_actor, p_change_description
        );
    end if;

    return jsonb_build_object(
        'artifact_id', p_artifact_id,
        'workspace_id', p_workspace,
        'owner_id', p_actor,
        'version', new_version,
        'content_hash', encode(extensions.digest(p_content, 'sha256'), 'hex'),
        'size_bytes', size_bytes,
        'updated_at', statement_timestamp(),
        'state', 'updated'
    );
end
$body$;
revoke all on function private.update_artifact_impl(uuid,uuid,uuid,uuid,bytea,text,jsonb,text,text[],text) from public,anon,authenticated,service_role;
grant execute on function private.update_artifact_impl(uuid,uuid,uuid,uuid,bytea,text,jsonb,text,text[],text) to service_role;

create function public.update_artifact(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_artifact_id uuid,
    p_content bytea,
    p_title text,
    p_metadata jsonb,
    p_visibility text,
    p_tags text[],
    p_change_description text
) returns jsonb
language sql security invoker set search_path='' as $$
select private.update_artifact_impl(p_id, p_workspace, p_actor, p_artifact_id, p_content, p_title, p_metadata, p_visibility, p_tags, p_change_description);
$$;
revoke all on function public.update_artifact(uuid,uuid,uuid,uuid,bytea,text,jsonb,text,text[],text) from public,anon,authenticated,service_role;
grant execute on function public.update_artifact(uuid,uuid,uuid,uuid,bytea,text,jsonb,text,text[],text) to service_role;

-- Get artifact function.
create function private.get_artifact_impl(
    p_workspace uuid,
    p_actor uuid,
    p_artifact_id uuid
) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare
    artifact_record jsonb;
begin
    if auth.role() is distinct from 'service_role' or not exists (
        select from public.workspace_members m where m.user_id=p_actor
        and m.workspace_id=p_workspace and m.status='active'
    ) then
        raise exception 'Forbidden' using errcode='42501';
    end if;

    select into artifact_record row_to_json(t)
    from private.artifacts t
    where t.id = p_artifact_id and t.workspace_id = p_workspace
    limit 1;

    if artifact_record is null then
        raise exception 'Artifact not found' using errcode='P0002';
    end if;

    if (artifact_record->>'visibility') = 'private' and (artifact_record->>'owner_id')::uuid is distinct from p_actor then
        raise exception 'Artifact access denied' using errcode='42501';
    end if;

    return artifact_record;
end
$body$;
revoke all on function private.get_artifact_impl(uuid,uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function private.get_artifact_impl(uuid,uuid,uuid) to service_role;

create function public.get_artifact(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_artifact_id uuid
) returns jsonb
language sql security invoker set search_path='' as $$
select private.get_artifact_impl(p_workspace, p_actor, p_artifact_id)
$$;
revoke all on function public.get_artifact(uuid,uuid,uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function public.get_artifact(uuid,uuid,uuid,uuid) to service_role;

-- Delete artifact function (soft delete).
create function private.delete_artifact_impl(
    p_workspace uuid,
    p_actor uuid,
    p_artifact_id uuid
) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare
    artifact_record jsonb;
begin
    if auth.role() is distinct from 'service_role' or not exists (
        select from public.workspace_members m where m.user_id=p_actor
        and m.workspace_id=p_workspace and m.status='active'
    ) then
        raise exception 'Forbidden' using errcode='42501';
    end if;

    select into artifact_record row_to_json(t)
    from private.artifacts t
    where t.id = p_artifact_id and t.workspace_id = p_workspace and t.owner_id = p_actor
    for update;

    if artifact_record is null then
        raise exception 'Artifact not found or not accessible' using errcode='P0002';
    end if;

    if (artifact_record->>'owner_id')::uuid is distinct from p_actor then
        raise exception 'Only owner can delete artifact' using errcode='42501';
    end if;

    update private.artifacts
    set metadata = metadata || jsonb_build_object(
        'deleted', true,
        'deleted_at', statement_timestamp(),
        'deleted_by', p_actor
    ),
    updated_at = statement_timestamp()
    where id = p_artifact_id and workspace_id = p_workspace and owner_id = p_actor;

    return jsonb_build_object(
        'artifact_id', p_artifact_id,
        'deleted', true,
        'deleted_at', statement_timestamp()
    );
end
$body$;
revoke all on function private.delete_artifact_impl(uuid,uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function private.delete_artifact_impl(uuid,uuid,uuid) to service_role;

create function public.delete_artifact(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_artifact_id uuid
) returns jsonb
language sql security invoker set search_path='' as $$
select private.delete_artifact_impl(p_workspace, p_actor, p_artifact_id)
$$;
revoke all on function public.delete_artifact(uuid,uuid,uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function public.delete_artifact(uuid,uuid,uuid,uuid) to service_role;

-- Get artifact version history.
create function private.get_artifact_versions_impl(
    p_workspace uuid,
    p_actor uuid,
    p_artifact_id uuid
) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare
    versions jsonb;
begin
    if auth.role() is distinct from 'service_role' or not exists (
        select from public.workspace_members m where m.user_id=p_actor
        and m.workspace_id=p_workspace and m.status='active'
    ) then
        raise exception 'Forbidden' using errcode='42501';
    end if;

    select into versions jsonb_agg(row_to_json(v) order by v.version desc)
    from private.artifact_versions v
    where v.artifact_id = p_artifact_id
      and exists (select 1 from private.artifacts a where a.id = v.artifact_id and a.workspace_id = p_workspace and a.owner_id = p_actor)
    ;

    return coalesce(versions, '[]'::jsonb);
end
$body$;
revoke all on function private.get_artifact_versions_impl(uuid,uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function private.get_artifact_versions_impl(uuid,uuid,uuid) to service_role;

create function public.get_artifact_versions(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_artifact_id uuid
) returns jsonb
language sql security invoker set search_path='' as $$
select private.get_artifact_versions_impl(p_workspace, p_actor, p_artifact_id)
$$;
revoke all on function public.get_artifact_versions(uuid,uuid,uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function public.get_artifact_versions(uuid,uuid,uuid,uuid) to service_role;

-- Restore artifact version.
create function private.restore_artifact_version_impl(
    p_workspace uuid,
    p_actor uuid,
    p_artifact_id uuid,
    p_version integer
) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare
    artifact_record jsonb;
    version_record private.artifact_versions%rowtype;
    new_version integer;
begin
    if auth.role() is distinct from 'service_role' or not exists (
        select from public.workspace_members m where m.user_id=p_actor
        and m.workspace_id=p_workspace and m.status='active'
    ) then
        raise exception 'Forbidden' using errcode='42501';
    end if;

    select into artifact_record row_to_json(t)
    from private.artifacts t
    where t.id = p_artifact_id and t.workspace_id = p_workspace and t.owner_id = p_actor
    for update;

    if artifact_record is null then
        raise exception 'Artifact not found or not accessible' using errcode='P0002';
    end if;

    if (artifact_record->>'owner_id')::uuid is distinct from p_actor then
        raise exception 'Only owner can restore artifact version' using errcode='42501';
    end if;

    select v.* into version_record
    from private.artifact_versions v
    where v.artifact_id = p_artifact_id and v.version = p_version
    limit 1;

    if not found then
        raise exception 'Version not found' using errcode='P0002';
    end if;

    new_version := (artifact_record->>'version')::integer + 1;

    update private.artifacts
    set size_bytes = version_record.size_bytes,
        content_hash = version_record.content_hash,
        version = new_version,
        updated_at = statement_timestamp()
    where id = p_artifact_id and workspace_id = p_workspace and owner_id = p_actor;

    insert into private.artifact_versions (
        artifact_id, version, content_hash, content, size_bytes,
        created_at, created_by, change_description
    ) values (
        p_artifact_id, new_version, version_record.content_hash,
        version_record.content, version_record.size_bytes,
        statement_timestamp(), p_actor, 'Restored from version ' || p_version
    );

    return jsonb_build_object(
        'artifact_id', p_artifact_id,
        'version', new_version,
        'restored_from_version', p_version,
        'state', 'restored'
    );
end
$body$;
revoke all on function private.restore_artifact_version_impl(uuid,uuid,uuid,integer) from public,anon,authenticated,service_role;
grant execute on function private.restore_artifact_version_impl(uuid,uuid,uuid,integer) to service_role;

create function public.restore_artifact_version(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_artifact_id uuid,
    p_version integer
) returns jsonb
language sql security invoker set search_path='' as $$
select private.restore_artifact_version_impl(p_workspace, p_actor, p_artifact_id, p_version)
$$;
revoke all on function public.restore_artifact_version(uuid,uuid,uuid,uuid,integer) from public,anon,authenticated,service_role;
grant execute on function public.restore_artifact_version(uuid,uuid,uuid,uuid,integer) to service_role;

-- Share artifact function.
create function private.share_artifact_impl(
    p_workspace uuid,
    p_actor uuid,
    p_artifact_id uuid,
    p_visibility text,
    p_shared_with text[]
) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare
    artifact_record jsonb;
begin
    if auth.role() is distinct from 'service_role' or not exists (
        select from public.workspace_members m where m.user_id=p_actor
        and m.workspace_id=p_workspace and m.status='active'
    ) then
        raise exception 'Forbidden' using errcode='42501';
    end if;

    select into artifact_record row_to_json(t)
    from private.artifacts t
    where t.id = p_artifact_id and t.workspace_id = p_workspace and t.owner_id = p_actor
    for update;

    if artifact_record is null then
        raise exception 'Artifact not found or not accessible' using errcode='P0002';
    end if;

    if (artifact_record->>'owner_id')::uuid is distinct from p_actor then
        raise exception 'Only owner can share artifact' using errcode='42501';
    end if;

    if p_visibility not in ('private','workspace','public') then
        raise exception 'Invalid visibility' using errcode='22023';
    end if;

    update private.artifacts
    set visibility = p_visibility,
        provenance = provenance || jsonb_build_object(
            'shared_at', statement_timestamp(),
            'shared_by', p_actor,
            'shared_with', p_shared_with
        ),
        updated_at = statement_timestamp()
    where id = p_artifact_id and workspace_id = p_workspace and owner_id = p_actor;

    return jsonb_build_object(
        'artifact_id', p_artifact_id,
        'visibility', p_visibility,
        'shared_with', p_shared_with,
        'state', 'shared'
    );
end
$body$;
revoke all on function private.share_artifact_impl(uuid,uuid,uuid,text,text[]) from public,anon,authenticated,service_role;
grant execute on function private.share_artifact_impl(uuid,uuid,uuid,text,text[]) to service_role;

create function public.share_artifact(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_artifact_id uuid,
    p_visibility text,
    p_shared_with text[]
) returns jsonb
language sql security invoker set search_path='' as $$
select private.share_artifact_impl(p_workspace, p_actor, p_artifact_id, p_visibility, p_shared_with)
$$;
revoke all on function public.share_artifact(uuid,uuid,uuid,uuid,text,text[]) from public,anon,authenticated,service_role;
grant execute on function public.share_artifact(uuid,uuid,uuid,uuid,text,text[]) to service_role;

-- Download artifact function.
create function private.download_artifact_impl(
    p_workspace uuid,
    p_actor uuid,
    p_artifact_id uuid
) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare
    artifact_record jsonb;
begin
    if auth.role() is distinct from 'service_role' or not exists (
        select from public.workspace_members m where m.user_id=p_actor
        and m.workspace_id=p_workspace and m.status='active'
    ) then
        raise exception 'Forbidden' using errcode='42501';
    end if;

    select into artifact_record row_to_json(t)
    from private.artifacts t
    where t.id = p_artifact_id and t.workspace_id = p_workspace
    limit 1;

    if artifact_record is null then
        raise exception 'Artifact not found' using errcode='P0002';
    end if;

    if (artifact_record->>'visibility') = 'private' and (artifact_record->>'owner_id')::uuid is distinct from p_actor then
        raise exception 'Artifact access denied' using errcode='42501';
    end if;

    return jsonb_build_object(
        'artifact_id', p_artifact_id,
        'content_hash', artifact_record->'content_hash',
        'format', artifact_record->'format',
        'size_bytes', artifact_record->'size_bytes',
        'content', (select v.content from private.artifact_versions v
                    where v.artifact_id=p_artifact_id and v.version=(artifact_record->>'version')::integer)
    );
end
$body$;
revoke all on function private.download_artifact_impl(uuid,uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function private.download_artifact_impl(uuid,uuid,uuid) to service_role;

create function public.download_artifact(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_artifact_id uuid
) returns jsonb
language sql security invoker set search_path='' as $$
select private.download_artifact_impl(p_workspace, p_actor, p_artifact_id)
$$;
revoke all on function public.download_artifact(uuid,uuid,uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function public.download_artifact(uuid,uuid,uuid,uuid) to service_role;

-- Get artifact version content.
create function private.get_artifact_version_impl(
    p_workspace uuid,
    p_actor uuid,
    p_artifact_id uuid,
    p_version integer
) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare
    version_record jsonb;
begin
    if auth.role() is distinct from 'service_role' or not exists (
        select from public.workspace_members m where m.user_id=p_actor
        and m.workspace_id=p_workspace and m.status='active'
    ) then
        raise exception 'Forbidden' using errcode='42501';
    end if;

    select into version_record row_to_json(v)
    from private.artifact_versions v
    where v.artifact_id = p_artifact_id and v.version = p_version
      and exists (select 1 from private.artifacts a where a.id = v.artifact_id and a.workspace_id = p_workspace and a.owner_id = p_actor)
    limit 1;

    if version_record is null then
        raise exception 'Version not found' using errcode='P0002';
    end if;

    return version_record;
end
$body$;
revoke all on function private.get_artifact_version_impl(uuid,uuid,uuid,integer) from public,anon,authenticated,service_role;
grant execute on function private.get_artifact_version_impl(uuid,uuid,uuid,integer) to service_role;

create function public.get_artifact_version(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_artifact_id uuid,
    p_version integer
) returns jsonb
language sql security invoker set search_path='' as $$
select private.get_artifact_version_impl(p_workspace, p_actor, p_artifact_id, p_version)
$$;
revoke all on function public.get_artifact_version(uuid,uuid,uuid,uuid,integer) from public,anon,authenticated,service_role;
grant execute on function public.get_artifact_version(uuid,uuid,uuid,uuid,integer) to service_role;

commit;
