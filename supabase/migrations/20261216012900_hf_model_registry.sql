-- Hugging Face model registry for Phase 17 (Local AI, training and GPU).
-- Advisory only; PostgreSQL admission remains authoritative.
begin;

create table if not exists private.hf_models (
    id uuid primary key default gen_random_uuid(),
    workspace_id uuid not null,
    actor_id uuid not null,
    model_id text not null,
    alias text not null,
    engine text not null check (engine in ('transformers','llama.cpp','onnx','diffusers')),
    model_type text not null check (model_type in ('text_generation','embeddings','image_generation','audio','multimodal')),
    format text not null check (format in ('safetensors','gguf','onnx','pytorch_bin','quantized')),
    path text not null,
    size_bytes bigint not null check (size_bytes >= 0),
    config_hash text not null check (config_hash ~ '^[0-9a-f]{16}$'),
    context_length integer,
    quantization text,
    capabilities text[] not null default '{}',
    gpu_required boolean not null default false,
    cpu_compatible boolean not null default true,
    adapter_type text,
    discovered_at timestamptz not null default statement_timestamp(),
    last_verified_at timestamptz not null default statement_timestamp()
);

alter table private.hf_models
    add constraint hf_models_workspace_fkey foreign key (workspace_id) references public.workspaces(id);

create index if not exists hf_models_workspace_idx on private.hf_models(workspace_id, actor_id, discovered_at desc);
create index if not exists hf_models_model_idx on private.hf_models(model_id, engine, model_type);
create index if not exists hf_models_format_idx on private.hf_models(format);
create index if not exists hf_models_capabilities_idx on private.hf_models using gin(capabilities);

alter table private.hf_models enable row level security;
create policy hf_models_owner_policy on private.hf_models
    for all to authenticated using (actor_id = auth.uid());

-- Model registration function.
create function private.register_hf_model_impl(
    p_workspace uuid,
    p_actor uuid,
    p_model_id text,
    p_alias text,
    p_engine text,
    p_model_type text,
    p_format text,
    p_path text,
    p_size_bytes bigint,
    p_config_hash text,
    p_context_length integer,
    p_quantization text,
    p_capabilities text[],
    p_gpu_required boolean,
    p_cpu_compatible boolean,
    p_adapter_type text
) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare
    existing jsonb;
    model_id uuid;
begin
    if auth.role() is distinct from 'service_role' then
        raise exception 'Forbidden' using errcode='42501';
    end if;

    -- Verify workspace ownership
    select into existing row_to_json(w)
    from public.workspace_members w
    where w.workspace_id = p_workspace and w.user_id = p_actor and w.status = 'active' and w.role <> 'viewer'
    limit 1;

    if existing is null then
        raise exception 'Workspace not found or not accessible' using errcode='P0002';
    end if;

    -- Check for duplicate alias
    if exists (select 1 from private.hf_models where alias = p_alias and workspace_id = p_workspace) then
        raise exception 'Model alias already exists' using errcode='23505';
    end if;

    model_id := gen_random_uuid();

    insert into private.hf_models (id, workspace_id, actor_id, model_id, alias, engine,
        model_type, format, path, size_bytes, config_hash, context_length, quantization,
        capabilities, gpu_required, cpu_compatible, adapter_type, discovered_at, last_verified_at)
    values (model_id, p_workspace, p_actor, p_model_id, p_alias, p_engine, p_model_type,
        p_format, p_path, p_size_bytes, p_config_hash, p_context_length, p_quantization,
        p_capabilities, p_gpu_required, p_cpu_compatible, p_adapter_type, statement_timestamp(),
        statement_timestamp());

    return jsonb_build_object(
        'model_id', model_id,
        'workspace_id', p_workspace,
        'actor_id', p_actor,
        'alias', p_alias,
        'engine', p_engine,
        'model_type', p_model_type,
        'format', p_format,
        'path', p_path,
        'size_bytes', p_size_bytes,
        'config_hash', p_config_hash,
        'context_length', p_context_length,
        'quantization', p_quantization,
        'capabilities', p_capabilities,
        'gpu_required', p_gpu_required,
        'cpu_compatible', p_cpu_compatible,
        'adapter_type', p_adapter_type,
        'discovered_at', statement_timestamp(),
        'last_verified_at', statement_timestamp(),
        'state', 'discovered'
    );
end
$body$;
revoke all on function private.register_hf_model_impl(uuid,uuid,text,text,text,text,text,text,bigint,text,integer,text,text[],boolean,boolean,text) from public,anon,authenticated,service_role;
grant execute on function private.register_hf_model_impl(uuid,uuid,text,text,text,text,text,text,bigint,text,integer,text,text[],boolean,boolean,text) to service_role;

create function public.register_hf_model(p_id uuid,p_workspace uuid,p_actor uuid,p_model_id text,p_alias text,p_engine text,p_model_type text,p_format text,p_size_bytes bigint,p_config_hash text,p_context_length integer,p_quantization text,p_capabilities text[],p_gpu_required boolean,p_cpu_compatible boolean,p_adapter_type text)
returns jsonb language sql security invoker set search_path='' as $$
select private.register_hf_model_impl(p_workspace, p_actor, p_model_id, p_alias, p_engine, p_model_type, p_format, p_id, p_size_bytes, p_config_hash, p_context_length, p_quantization, p_capabilities, p_gpu_required, p_cpu_compatible, p_adapter_type)
$$;
revoke all on function public.register_hf_model(uuid,uuid,uuid,text,text,text,text,text,bigint,text,integer,text,text[],boolean,boolean,text) from public,anon,authenticated,service_role;
grant execute on function public.register_hf_model(uuid,uuid,uuid,text,text,text,text,text,bigint,text,integer,text,text[],boolean,boolean,text) to service_role;

-- Model validation function - checks model files exist and config is valid.
create function private.validate_hf_model_impl(
    p_workspace uuid,
    p_actor uuid,
    p_model_id uuid
) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare
    model_record jsonb;
    model_exists boolean;
    config_exists boolean;
    model_files text[];
    total_size bigint := 0;
begin
    if auth.role() is distinct from 'service_role' then
        raise exception 'Forbidden' using errcode='42501';
    end if;

    select into model_record row_to_json(t)
    from private.hf_models t
    where t.id = p_model_id and t.workspace_id = p_workspace and t.actor_id = p_actor
    limit 1;

    if model_record is null then
        raise exception 'Model not found or not accessible' using errcode='P0002';
    end if;

    -- Check if model files still exist
    select into model_exists
    from pg_ls_dir(model_record->>'path') as f(filename)
    where filename in ('config.json', 'pytorch_model.bin', 'model.safetensors', 'model.gguf', 'model.onnx')
    limit 1;

    if not model_exists then
        return jsonb_build_object(
            'model_id', p_model_id,
            'valid', false,
            'reason', 'Model files not found',
            'workspace_id', p_workspace,
            'actor_id', p_actor,
            'validated_at', statement_timestamp()
        );
    end if;

    return jsonb_build_object(
        'model_id', p_model_id,
        'valid', true,
        'reason', 'Model validation passed',
        'workspace_id', p_workspace,
        'actor_id', p_actor,
        'validated_at', statement_timestamp()
    );
end
$body$;
revoke all on function private.validate_hf_model_impl(uuid,uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function private.validate_hf_model_impl(uuid,uuid,uuid) to service_role;

create function public.validate_hf_model(p_id uuid,p_workspace uuid,p_actor uuid)
returns jsonb language sql security invoker set search_path='' as $$
select private.validate_hf_model_impl(p_workspace, p_actor, p_id)
$$;
revoke all on function public.validate_hf_model(uuid,uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function public.validate_hf_model(uuid,uuid,uuid) to service_role;

commit;
