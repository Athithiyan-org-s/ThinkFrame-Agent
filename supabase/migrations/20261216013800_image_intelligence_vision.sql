-- Multimodal image intelligence for Phase 15/27.
-- Advisory only; PostgreSQL admission remains authoritative.
begin;

-- Vision model registry with capabilities and hardware requirements.
create table if not exists private.vision_models (
    id uuid primary key default gen_random_uuid(),
    workspace_id uuid not null,
    actor_id uuid not null,
    model_id text not null,
    alias text not null,
    backend text not null check (backend in ('transformers','diffusers','llama.cpp','onnx','clip','blip','paddleocr','tesseract','detectron2','sam')),
    capabilities text[] not null check (capabilities <@ array['image_classification','object_detection','instance_segmentation','semantic_segmentation','ocr','visual_question_answering','image_captioning','document_understanding','diagram_understanding','image_generation','inpainting','outpainting','background_removal','super_resolution','style_transfer']::text[]),
    input_resolution text,
    max_batch_size integer not null default 1 check (max_batch_size >= 1),
    requires_gpu boolean not null default false,
    vram_required_mb integer not null default 0,
    supports_batch boolean not null default false,
    quantization text,
    discovered_at timestamptz not null default statement_timestamp(),
    last_verified_at timestamptz not null default statement_timestamp()
);

alter table private.vision_models
    add constraint vision_models_workspace_fkey foreign key (workspace_id) references public.workspaces(id);

create index if not exists vision_models_workspace_idx on private.vision_models(workspace_id, actor_id, discovered_at desc);
create index if not exists vision_models_capabilities_idx on private.vision_models using gin(capabilities);
create index if not exists vision_models_backend_idx on private.vision_models(backend);

alter table private.vision_models enable row level security;
create policy vision_models_owner_policy on private.vision_models
    for all to authenticated using (actor_id = auth.uid());

-- Image analysis results tracking.
create table if not exists private.image_analysis_results (
    id uuid primary key default gen_random_uuid(),
    workspace_id uuid not null,
    actor_id uuid not null,
    task text not null check (task in ('classification','detection','segmentation','ocr','vqa','captioning','document_understanding','diagram_understanding','scene_interpretation','image_comparison','visual_grounding','metadata_extraction')),
    model_id text not null,
    model_alias text not null,
    results jsonb not null default '{}'::jsonb,
    confidence double precision,
    processing_time_ms integer not null,
    provenance jsonb not null default '{}'::jsonb,
    created_at timestamptz not null default statement_timestamp()
);

alter table private.image_analysis_results
    add constraint image_analysis_results_workspace_fkey foreign key (workspace_id) references public.workspaces(id);

create index if not exists image_analysis_results_workspace_idx on private.image_analysis_results(workspace_id, actor_id, created_at desc);
create index if not exists image_analysis_results_task_idx on private.image_analysis_results(task, model_id);

alter table private.image_analysis_results enable row level security;
create policy image_analysis_results_owner_policy on private.image_analysis_results
    for all to authenticated using (actor_id = auth.uid());

-- OCR results tracking.
create table if not exists private.ocr_results (
    id uuid primary key default gen_random_uuid(),
    workspace_id uuid not null,
    actor_id uuid not null,
    text text not null,
    confidence double precision not null check (confidence >= 0 and confidence <= 1),
    bounding_boxes jsonb not null default '[]'::jsonb,
    language text,
    page_count integer not null default 1,
    source_image_hash text not null check (source_image_hash ~ '^[0-9a-f]{64}$'),
    created_at timestamptz not null default statement_timestamp()
);

alter table private.ocr_results
    add constraint ocr_results_workspace_fkey foreign key (workspace_id) references public.workspaces(id);

create index if not exists ocr_results_workspace_idx on private.ocr_results(workspace_id, actor_id, created_at desc);

alter table private.ocr_results enable row level security;
create policy ocr_results_owner_policy on private.ocr_results
    for all to authenticated using (actor_id = auth.uid());

-- Visual question answering results.
create table if not exists private.vqa_results (
    id uuid primary key default gen_random_uuid(),
    workspace_id uuid not null,
    actor_id uuid not null,
    question text not null,
    answer text not null,
    confidence double precision not null check (confidence >= 0 and confidence <= 1),
    evidence text[] not null default '{}',
    source_image_hash text not null check (source_image_hash ~ '^[0-9a-f]{64}$'),
    model_id text not null,
    created_at timestamptz not null default statement_timestamp()
);

alter table private.vqa_results
    add constraint vqa_results_workspace_fkey foreign key (workspace_id) references public.workspaces(id);

create index if not exists vqa_results_workspace_idx on private.vqa_results(workspace_id, actor_id, created_at desc);

alter table private.vqa_results enable row level security;
create policy vqa_results_owner_policy on private.vqa_results
    for all to authenticated using (actor_id = auth.uid());

-- Image captioning results.
create table if not exists private.caption_results (
    id uuid primary key default gen_random_uuid(),
    workspace_id uuid not null,
    actor_id uuid not null,
    caption text not null,
    confidence double precision not null check (confidence >= 0 and confidence <= 1),
    alternative_captions text[] not null default '{}',
    source_image_hash text not null check (source_image_hash ~ '^[0-9a-f]{64}$'),
    model_id text not null,
    created_at timestamptz not null default statement_timestamp()
);

alter table private.caption_results
    add constraint caption_results_workspace_fkey foreign key (workspace_id) references public.workspaces(id);

create index if not exists caption_results_workspace_idx on private.caption_results(workspace_id, actor_id, created_at desc);

alter table private.caption_results enable row level security;
create policy caption_results_owner_policy on private.caption_results
    for all to authenticated using (actor_id = auth.uid());

-- Generated images tracking.
create table if not exists private.generated_images (
    id uuid primary key default gen_random_uuid(),
    workspace_id uuid not null,
    actor_id uuid not null,
    format text not null check (format in ('png','jpeg','webp','bmp','tiff')),
    width integer not null check (width >= 1 and width <= 4096),
    height integer not null check (height >= 1 and height <= 4096),
    size_bytes bigint not null check (size_bytes >= 0),
    content_hash text not null check (content_hash ~ '^[0-9a-f]{64}$'),
    generation_time_ms integer not null,
    model_id text not null,
    prompt text not null,
    seed integer,
    negative_prompt text,
    guidance_scale double precision,
    steps integer,
    created_at timestamptz not null default statement_timestamp()
);

alter table private.generated_images
    add constraint generated_images_workspace_fkey foreign key (workspace_id) references public.workspaces(id);

create index if not exists generated_images_workspace_idx on private.generated_images(workspace_id, actor_id, created_at desc);
create index if not exists generated_images_model_idx on private.generated_images(model_id);

alter table private.generated_images enable row level security;
create policy generated_images_owner_policy on private.generated_images
    for all to authenticated using (actor_id = auth.uid());

-- Inpainting results tracking.
create table if not exists private.inpainting_results (
    id uuid primary key default gen_random_uuid(),
    workspace_id uuid not null,
    actor_id uuid not null,
    format text not null check (format in ('png','jpeg','webp','bmp','tiff')),
    width integer not null check (width >= 1 and width <= 4096),
    height integer not null check (height >= 1 and height <= 4096),
    size_bytes bigint not null check (size_bytes >= 0),
    content_hash text not null check (content_hash ~ '^[0-9a-f]{64}$'),
    mask_hash text not null check (mask_hash ~ '^[0-9a-f]{64}$'),
    generation_time_ms integer not null,
    model_id text not null,
    prompt text not null,
    created_at timestamptz not null default statement_timestamp()
);

alter table private.inpainting_results
    add constraint inpainting_results_workspace_fkey foreign key (workspace_id) references public.workspaces(id);

create index if not exists inpainting_results_workspace_idx on private.inpainting_results(workspace_id, actor_id, created_at desc);

alter table private.inpainting_results enable row level security;
create policy inpainting_results_owner_policy on private.inpainting_results
    for all to authenticated using (actor_id = auth.uid());

-- Vision model registration function.
create function private.register_vision_model_impl(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_model_id text,
    p_alias text,
    p_backend text,
    p_capabilities text[],
    p_input_resolution text,
    p_max_batch_size integer,
    p_requires_gpu boolean,
    p_vram_required_mb integer,
    p_supports_batch boolean,
    p_quantization text
) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare
    model_id uuid;
begin
    if auth.role() is distinct from 'service_role' then
        raise exception 'Forbidden' using errcode='42501';
    end if;

    if exists (select 1 from private.vision_models where model_id = p_model_id and workspace_id = p_workspace) then
        raise exception 'Model already registered' using errcode='23505';
    end if;

    if p_backend not in ('transformers','diffusers','llama.cpp','onnx','clip','blip','paddleocr','tesseract','detectron2','sam') then
        raise exception 'Invalid backend' using errcode='22023';
    end if;

    if p_capabilities is not null then
        for cap in select value from jsonb_array_elements_text(p_capabilities) loop
            if cap not in ('image_classification','object_detection','instance_segmentation','semantic_segmentation','ocr','visual_question_answering','image_captioning','document_understanding','diagram_understanding','image_generation','inpainting','outpainting','background_removal','super_resolution','style_transfer') then
                raise exception 'Invalid capability: ' || cap using errcode='22023';
            end if;
        end loop;
    end if;

    if p_backend not in ('transformers','diffusers','llama.cpp','onnx','clip','blip','paddleocr','tesseract','detectron2','sam') then
        raise exception 'Invalid backend' using errcode='22023';
    end if;

    if p_vram_required_mb < 0 then
        raise exception 'VRAM required must be non-negative' using errcode='22023';
    end if;

    insert into private.vision_models (
        id, workspace_id, actor_id, model_id, alias, backend, capabilities,
        input_resolution, max_batch_size, requires_gpu, vram_required_mb,
        supports_batch, quantization, discovered_at, last_verified_at
    ) values (
        gen_random_uuid(), p_workspace, p_actor, p_model_id, p_alias, p_backend,
        p_capabilities, p_input_resolution, p_max_batch_size, p_requires_gpu,
        p_vram_required_mb, p_supports_batch, p_quantization,
        statement_timestamp(), statement_timestamp()
    ) returning id into model_id;

    return jsonb_build_object(
        'model_id', model_id,
        'workspace_id', p_workspace,
        'actor_id', p_actor,
        'model_id_str', p_model_id,
        'alias', p_alias,
        'backend', p_backend,
        'capabilities', p_capabilities,
        'requires_gpu', p_requires_gpu,
        'vram_required_mb', p_vram_required_mb,
        'discovered_at', statement_timestamp(),
        'state', 'registered'
    );
end
$body$;
revoke all on function private.register_vision_model_impl(uuid,uuid,uuid,text,text,text,text[],text,integer,boolean,integer,boolean,text) from public,anon,authenticated,service_role;
grant execute on function private.register_vision_model_impl(uuid,uuid,uuid,text,text,text,text[],text,integer,boolean,integer,boolean,text) to service_role;

create function public.register_vision_model(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_model_id text,
    p_alias text,
    p_backend text,
    p_capabilities text[],
    p_input_resolution text,
    p_max_batch_size integer,
    p_requires_gpu boolean,
    p_vram_required_mb integer,
    p_supports_batch boolean,
    p_quantization text
) returns jsonb
language sql security invoker set search_path='' as $$
select private.register_vision_model_impl(p_id, p_workspace, p_actor, p_model_id, p_alias, p_backend, p_capabilities, p_input_resolution, p_max_batch_size, p_requires_gpu, p_vram_required_mb, p_supports_batch, p_quantization);
$$;
revoke all on function public.register_vision_model(uuid,uuid,uuid,text,text,text,text[],text,integer,boolean,integer,boolean,text) from public,anon,authenticated,service_role;
grant execute on function public.register_vision_model(uuid,uuid,uuid,text,text,text,text[],text,integer,boolean,integer,boolean,text) to service_role;

-- Record image analysis result.
create function private.record_image_analysis_impl(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_task text,
    p_model_id text,
    p_model_alias text,
    p_results jsonb,
    p_confidence double precision,
    p_processing_time_ms integer,
    p_provenance jsonb
) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare
    result_id uuid;
begin
    if auth.role() is distinct from 'service_role' then
        raise exception 'Forbidden' using errcode='42501';
    end if;

    if p_confidence is not null and (p_confidence < 0 or p_confidence > 1) then
        raise exception 'Confidence must be between 0 and 1' using errcode='22023';
    end if;

    if p_task not in ('classification','detection','segmentation','ocr','vqa','captioning','document_understanding','diagram_understanding','scene_interpretation','image_comparison','visual_grounding','metadata_extraction') then
        raise exception 'Invalid task' using errcode='22023';
    end if;

    insert into private.image_analysis_results (
        id, workspace_id, actor_id, task, model_id, model_alias,
        results, confidence, processing_time_ms, provenance, created_at
    ) values (
        gen_random_uuid(), p_workspace, p_actor, p_task, p_model_id,
        p_model_alias, p_results, p_confidence, p_processing_time_ms, p_provenance,
        statement_timestamp()
    ) returning id into result_id;

    return jsonb_build_object(
        'result_id', result_id,
        'workspace_id', p_workspace,
        'actor_id', p_actor,
        'task', p_task,
        'model_id', p_model_id,
        'model_alias', p_model_alias,
        'confidence', p_confidence,
        'processing_time_ms', p_processing_time_ms,
        'created_at', statement_timestamp(),
        'state', 'recorded'
    );
end
$body$;
revoke all on function private.record_image_analysis_impl(uuid,uuid,uuid,text,text,text,jsonb,double precision,integer,jsonb) from public,anon,authenticated,service_role;
grant execute on function private.record_image_analysis_impl(uuid,uuid,uuid,text,text,text,jsonb,double precision,integer,jsonb) to service_role;

create function public.record_image_analysis(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_task text,
    p_model_id text,
    p_model_alias text,
    p_results jsonb,
    p_confidence double precision,
    p_processing_time_ms integer,
    p_provenance jsonb
) returns jsonb
language sql security invoker set search_path='' as $$
select private.record_image_analysis_impl(p_id, p_workspace, p_actor, p_task, p_model_id, p_model_alias, p_results, p_confidence, p_processing_time_ms, p_provenance);
$$;
revoke all on function public.record_image_analysis(uuid,uuid,uuid,text,text,text,jsonb,double precision,integer,jsonb) from public,anon,authenticated,service_role;
grant execute on function public.record_image_analysis(uuid,uuid,uuid,text,text,text,jsonb,double precision,integer,jsonb) to service_role;

commit;
