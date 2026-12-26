-- GPU/CPU compute optimizer hardware tracking for Phase 17.
-- Advisory only; PostgreSQL admission remains authoritative.
begin;

-- Hardware profile registry for local inference capacity planning.
create table if not exists private.compute_hardware_profiles (
    id uuid primary key default gen_random_uuid(),
    workspace_id uuid not null,
    actor_id uuid not null,
    gpu_available boolean not null default false,
    gpu_device_id text,
    gpu_name text,
    gpu_total_vram_bytes bigint,
    gpu_free_vram_bytes bigint,
    gpu_used_vram_bytes bigint,
    gpu_cuda_version text,
    gpu_driver_version text,
    gpu_compute_capability text,
    cpu_available boolean not null default true,
    cpu_logical_cores integer not null check (cpu_logical_cores >= 1),
    cpu_physical_cores integer not null check (cpu_physical_cores >= 1),
    cpu_total_ram_bytes bigint not null check (cpu_total_ram_bytes >= 0),
    cpu_available_ram_bytes bigint not null check (cpu_available_ram_bytes >= 0),
    recommended_engine text not null check (recommended_engine in ('transformers','llama.cpp','onnx','diffusers')),
    recommended_quantization text,
    max_context_length integer not null check (max_context_length >= 1),
    max_batch_size integer not null check (max_batch_size >= 1),
    offload_layers integer not null check (offload_layers >= 0),
    discovered_at timestamptz not null default statement_timestamp(),
    last_verified_at timestamptz not null default statement_timestamp()
);

alter table private.compute_hardware_profiles
    add constraint compute_hardware_profiles_workspace_fkey foreign key (workspace_id) references private.workspaces(id);

create index if not exists compute_hardware_profiles_workspace_idx on private.compute_hardware_profiles(workspace_id, actor_id, discovered_at desc);

alter table private.compute_hardware_profiles enable row level security;
create policy compute_hardware_profiles_owner_policy on private.compute_hardware_profiles
    for all to authenticated using (actor_id = auth.uid());

-- Memory pressure history for trend analysis and OOM prevention.
create table if not exists private.compute_memory_pressure (
    id uuid primary key default gen_random_uuid(),
    workspace_id uuid not null,
    actor_id uuid not null,
    vram_pressure double precision not null check (vram_pressure >= 0 and vram_pressure <= 1),
    ram_pressure double precision not null check (ram_pressure >= 0 and ram_pressure <= 1),
    memory_pressure double precision not null check (memory_pressure >= 0 and memory_pressure <= 1),
    pressure_high boolean not null default false,
    pressure_critical boolean not null default false,
    recorded_at timestamptz not null default statement_timestamp()
);

alter table private.compute_memory_pressure
    add constraint compute_memory_pressure_workspace_fkey foreign key (workspace_id) references private.workspaces(id);

create index if not exists compute_memory_pressure_workspace_idx on private.compute_memory_pressure(workspace_id, recorded_at desc);

alter table private.compute_memory_pressure enable row level security;
create policy compute_memory_pressure_owner_policy on private.compute_memory_pressure
    for all to authenticated using (actor_id = auth.uid());

-- Register hardware profile function.
create function private.register_compute_hardware_profile_impl(
    p_workspace uuid,
    p_actor uuid,
    p_gpu_available boolean,
    p_gpu_device_id text,
    p_gpu_name text,
    p_gpu_total_vram_bytes bigint,
    p_gpu_free_vram_bytes bigint,
    p_gpu_used_vram_bytes bigint,
    p_gpu_cuda_version text,
    p_gpu_driver_version text,
    p_gpu_compute_capability text,
    p_cpu_available boolean,
    p_cpu_logical_cores integer,
    p_cpu_physical_cores integer,
    p_cpu_total_ram_bytes bigint,
    p_cpu_available_ram_bytes bigint,
    p_recommended_engine text,
    p_recommended_quantization text,
    p_max_context_length integer,
    p_max_batch_size integer,
    p_offload_layers integer
) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare
    profile_id uuid;
begin
    if auth.role() is distinct from 'service_role' then
        raise exception 'Forbidden' using errcode='42501';
    end if;

    model_id := gen_random_uuid();

    insert into private.compute_hardware_profiles (
        id, workspace_id, actor_id, gpu_available, gpu_device_id, gpu_name,
        gpu_total_vram_bytes, gpu_free_vram_bytes, gpu_used_vram_bytes,
        gpu_cuda_version, gpu_driver_version, gpu_compute_capability,
        cpu_available, cpu_logical_cores, cpu_physical_cores,
        cpu_total_ram_bytes, cpu_available_ram_bytes,
        recommended_engine, recommended_quantization, max_context_length,
        max_batch_size, offload_layers, discovered_at, last_verified_at
    ) values (
        model_id, p_workspace, p_actor, p_gpu_available, p_gpu_device_id, p_gpu_name,
        p_gpu_total_vram_bytes, p_gpu_free_vram_bytes, p_gpu_used_vram_bytes,
        p_gpu_cuda_version, p_gpu_driver_version, p_gpu_compute_capability,
        p_cpu_available, p_cpu_logical_cores, p_cpu_physical_cores,
        p_cpu_total_ram_bytes, p_cpu_available_ram_bytes,
        p_recommended_engine, p_recommended_quantization, p_max_context_length,
        p_max_batch_size, p_offload_layers, statement_timestamp(), statement_timestamp()
    );

    return jsonb_build_object(
        'profile_id', model_id,
        'workspace_id', p_workspace,
        'actor_id', p_actor,
        'gpu_available', p_gpu_available,
        'gpu_name', p_gpu_name,
        'gpu_total_vram_bytes', p_gpu_total_vram_bytes,
        'gpu_free_vram_bytes', p_gpu_free_vram_bytes,
        'cpu_logical_cores', p_cpu_logical_cores,
        'cpu_total_ram_bytes', p_cpu_total_ram_bytes,
        'cpu_available_ram_bytes', p_cpu_available_ram_bytes,
        'recommended_engine', p_recommended_engine,
        'recommended_quantization', p_recommended_quantization,
        'max_context_length', p_max_context_length,
        'max_batch_size', p_max_batch_size,
        'offload_layers', p_offload_layers,
        'discovered_at', statement_timestamp(),
        'last_verified_at', statement_timestamp(),
        'state', 'discovered'
    );
end
$body$;
revoke all on function private.register_compute_hardware_profile_impl(uuid,uuid,boolean,text,text,bigint,bigint,bigint,text,text,text,boolean,integer,integer,bigint,bigint,text,text,integer,integer,integer) from public,anon,authenticated,service_role;
grant execute on function private.register_compute_hardware_profile_impl(uuid,uuid,boolean,text,text,bigint,bigint,bigint,text,text,text,boolean,integer,integer,bigint,bigint,text,text,integer,integer,integer) to service_role;

create function public.register_compute_hardware_profile(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_gpu_available boolean,
    p_gpu_device_id text,
    p_gpu_name text,
    p_gpu_total_vram_bytes bigint,
    p_gpu_free_vram_bytes bigint,
    p_gpu_used_vram_bytes bigint,
    p_gpu_cuda_version text,
    p_gpu_driver_version text,
    p_gpu_compute_capability text,
    p_cpu_available boolean,
    p_cpu_logical_cores integer,
    p_cpu_physical_cores integer,
    p_cpu_total_ram_bytes bigint,
    p_cpu_available_ram_bytes bigint,
    p_recommended_engine text,
    p_recommended_quantization text,
    p_max_context_length integer,
    p_max_batch_size integer,
    p_offload_layers integer
) returns jsonb
language sql security invoker set search_path='' as $$
select private.register_compute_hardware_profile_impl(
    p_id, p_workspace, p_actor, p_gpu_available, p_gpu_device_id, p_gpu_name,
    p_gpu_total_vram_bytes, p_gpu_free_vram_bytes, p_gpu_used_vram_bytes,
    p_gpu_cuda_version, p_gpu_driver_version, p_gpu_compute_capability,
    p_cpu_available, p_cpu_logical_cores, p_cpu_physical_cores,
    p_cpu_total_ram_bytes, p_cpu_available_ram_bytes,
    p_recommended_engine, p_recommended_quantization, p_max_context_length,
    p_max_batch_size, p_offload_layers
);
$$;
revoke all on function public.register_compute_hardware_profile(uuid,uuid,uuid,boolean,text,text,bigint,bigint,bigint,text,text,text,boolean,integer,integer,bigint,bigint,text,text,integer,integer,integer) from public,anon,authenticated,service_role;
grant execute on function public.register_compute_hardware_profile(uuid,uuid,uuid,boolean,text,text,bigint,bigint,bigint,text,text,text,boolean,integer,integer,bigint,bigint,text,text,integer,integer,integer) to authenticated;

commit;
