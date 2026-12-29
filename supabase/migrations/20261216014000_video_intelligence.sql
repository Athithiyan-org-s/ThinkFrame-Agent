-- Video intelligence for Phase 15/29.
-- Advisory only; PostgreSQL admission remains authoritative.
begin;

-- Video metadata tracking.
create table if not exists private.video_metadata (
    id uuid primary key default gen_random_uuid(),
    workspace_id uuid not null,
    actor_id uuid not null,
    duration_seconds double precision not null,
    width integer not null,
    height integer not null,
    fps double precision not null,
    codec text not null,
    bitrate bigint not null,
    format text not null,
    size_bytes bigint not null,
    audio_codec text,
    audio_sample_rate integer,
    audio_channels integer,
    creation_time timestamptz,
    source_video_hash text not null check (source_video_hash ~ '^[0-9a-f]{64}$'),
    extracted_at timestamptz not null default statement_timestamp()
);

alter table private.video_metadata
    add constraint video_metadata_workspace_fkey foreign key (workspace_id) references public.workspaces(id);

create index if not exists video_metadata_workspace_idx on private.video_metadata(workspace_id, actor_id, extracted_at desc);

alter table private.video_metadata enable row level security;
create policy video_metadata_owner_policy on private.video_metadata
    for all to authenticated using (actor_id = auth.uid());

-- Frame extraction results.
create table if not exists private.video_frames (
    id uuid primary key default gen_random_uuid(),
    workspace_id uuid not null,
    actor_id uuid not null,
    frame_number integer not null,
    timestamp_seconds double precision not null,
    is_keyframe boolean not null default false,
    content_hash text not null check (content_hash ~ '^[0-9a-f]{64}$'),
    source_video_hash text not null check (source_video_hash ~ '^[0-9a-f]{64}$'),
    extracted_at timestamptz not null default statement_timestamp()
);

alter table private.video_frames
    add constraint video_frames_workspace_fkey foreign key (workspace_id) references public.workspaces(id);

create index if not exists video_frames_workspace_idx on private.video_frames(workspace_id, actor_id, extracted_at desc);
create index if not exists video_frames_source_idx on private.video_frames(source_video_hash);

alter table private.video_frames enable row level security;
create policy video_frames_owner_policy on private.video_frames
    for all to authenticated using (actor_id = auth.uid());

-- Keyframe extraction results.
create table if not exists private.video_keyframes (
    id uuid primary key default gen_random_uuid(),
    workspace_id uuid not null,
    actor_id uuid not null,
    frame_number integer not null,
    timestamp_seconds double precision not null,
    importance_score double precision not null check (importance_score >= 0 and importance_score <= 1),
    content_hash text not null check (content_hash ~ '^[0-9a-f]{64}$'),
    source_video_hash text not null check (source_video_hash ~ '^[0-9a-f]{64}$'),
    extracted_at timestamptz not null default statement_timestamp()
);

alter table private.video_keyframes
    add constraint video_keyframes_workspace_fkey foreign key (workspace_id) references public.workspaces(id);

create index if not exists video_keyframes_workspace_idx on private.video_keyframes(workspace_id, actor_id, extracted_at desc);
create index if not exists video_keyframes_source_idx on private.video_keyframes(source_video_hash);

alter table private.video_keyframes enable row level security;
create policy video_keyframes_owner_policy on private.video_keyframes
    for all to authenticated using (actor_id = auth.uid());

-- Scene segmentation results.
create table if not exists private.video_scenes (
    id uuid primary key default gen_random_uuid(),
    workspace_id uuid not null,
    actor_id uuid not null,
    scene_number integer not null,
    start_time double precision not null,
    end_time double precision not null,
    start_frame integer not null,
    end_frame integer not null,
    description text,
    keyframes jsonb not null default '[]'::jsonb,
    source_video_hash text not null check (source_video_hash ~ '^[0-9a-f]{64}$'),
    segmented_at timestamptz not null default statement_timestamp()
);

alter table private.video_scenes
    add constraint video_scenes_workspace_fkey foreign key (workspace_id) references public.workspaces(id);

create index if not exists video_scenes_workspace_idx on private.video_scenes(workspace_id, actor_id, segmented_at desc);
create index if not exists video_scenes_source_idx on private.video_scenes(source_video_hash);

alter table private.video_scenes enable row level security;
create policy video_scenes_owner_policy on private.video_scenes
    for all to authenticated using (actor_id = auth.uid());

-- Video summarization results.
create table if not exists private.video_summaries (
    id uuid primary key default gen_random_uuid(),
    workspace_id uuid not null,
    actor_id uuid not null,
    summary_text text not null,
    key_scenes jsonb not null default '[]'::jsonb,
    keyframes jsonb not null default '[]'::jsonb,
    duration_seconds double precision not null,
    confidence double precision not null check (confidence >= 0 and confidence <= 1),
    source_video_hash text not null check (source_video_hash ~ '^[0-9a-f]{64}$'),
    created_at timestamptz not null default statement_timestamp()
);

alter table private.video_summaries
    add constraint video_summaries_workspace_fkey foreign key (workspace_id) references public.workspaces(id);

create index if not exists video_summaries_workspace_idx on private.video_summaries(workspace_id, actor_id, created_at desc);

alter table private.video_summaries enable row level security;
create policy video_summaries_owner_policy on private.video_summaries
    for all to authenticated using (actor_id = auth.uid());

-- Video VQA results.
create table if not exists private.video_vqa_results (
    id uuid primary key default gen_random_uuid(),
    workspace_id uuid not null,
    actor_id uuid not null,
    question text not null,
    answer text not null,
    confidence double precision not null check (confidence >= 0 and confidence <= 1),
    evidence_frames jsonb not null default '[]'::jsonb,
    evidence_timestamps jsonb not null default '[]'::jsonb,
    source_video_hash text not null check (source_video_hash ~ '^[0-9a-f]{64}$'),
    model_id text,
    created_at timestamptz not null default statement_timestamp()
);

alter table private.video_vqa_results
    add constraint video_vqa_results_workspace_fkey foreign key (workspace_id) references public.workspaces(id);

create index if not exists video_vqa_results_workspace_idx on private.video_vqa_results(workspace_id, actor_id, created_at desc);

alter table private.video_vqa_results enable row level security;
create policy video_vqa_results_owner_policy on private.video_vqa_results
    for all to authenticated using (actor_id = auth.uid());

-- Caption generation results.
create table if not exists private.video_captions (
    id uuid primary key default gen_random_uuid(),
    workspace_id uuid not null,
    actor_id uuid not null,
    format text not null check (format in ('srt','vtt','ass','json')),
    captions jsonb not null default '[]'::jsonb,
    language text not null default 'en',
    total_duration double precision not null,
    source_video_hash text not null check (source_video_hash ~ '^[0-9a-f]{64}$'),
    model_id text,
    created_at timestamptz not null default statement_timestamp()
);

alter table private.video_captions
    add constraint video_captions_workspace_fkey foreign key (workspace_id) references public.workspaces(id);

create index if not exists video_captions_workspace_idx on private.video_captions(workspace_id, actor_id, created_at desc);

alter table private.video_captions enable row level security;
create policy video_captions_owner_policy on private.video_captions
    for all to authenticated using (actor_id = auth.uid());

-- Video processing results.
create table if not exists private.video_processing_results (
    id uuid primary key default gen_random_uuid(),
    workspace_id uuid not null,
    actor_id uuid not null,
    video_id uuid not null,
    format text not null check (format in ('mp4','webm','mov','avi','mkv','flv','m4v')),
    width integer not null,
    height integer not null,
    duration_seconds double precision not null,
    size_bytes bigint not null,
    content_hash text not null check (content_hash ~ '^[0-9a-f]{64}$'),
    operations text[] not null default '{}',
    processing_time_ms integer not null,
    created_at timestamptz not null default statement_timestamp()
);

alter table private.video_processing_results
    add constraint video_processing_results_workspace_fkey foreign key (workspace_id) references public.workspaces(id);

create index if not exists video_processing_results_workspace_idx on private.video_processing_results(workspace_id, actor_id, created_at desc);

alter table private.video_processing_results enable row level security;
create policy video_processing_results_owner_policy on private.video_processing_results
    for all to authenticated using (actor_id = auth.uid());

-- Record video metadata.
create function private.record_video_metadata_impl(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_duration_seconds double precision,
    p_width integer,
    p_height integer,
    p_fps double precision,
    p_codec text,
    p_bitrate bigint,
    p_format text,
    p_size_bytes bigint,
    p_audio_codec text,
    p_audio_sample_rate integer,
    p_audio_channels integer,
    p_creation_time timestamptz,
    p_source_video_hash text
) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare
    meta_id uuid;
begin
    if auth.role() is distinct from 'service_role' then
        raise exception 'Forbidden' using errcode='42501';
    end if;

    if p_source_video_hash !~ '^[0-9a-f]{64}$' then
        raise exception 'Invalid source video hash' using errcode='22023';
    end if;

    insert into private.video_metadata (
        id, workspace_id, actor_id, duration_seconds, width, height, fps,
        codec, bitrate, format, size_bytes, audio_codec, audio_sample_rate,
        audio_channels, creation_time, source_video_hash, extracted_at
    ) values (
        gen_random_uuid(), p_workspace, p_actor, p_duration_seconds, p_width,
        p_height, p_fps, p_codec, p_bitrate, p_format, p_size_bytes,
        p_audio_codec, p_audio_sample_rate, p_audio_channels, p_creation_time,
        p_source_video_hash, statement_timestamp()
    ) returning id into meta_id;

    return jsonb_build_object(
        'metadata_id', meta_id,
        'workspace_id', p_workspace,
        'actor_id', p_actor,
        'duration_seconds', p_duration_seconds,
        'width', p_width,
        'height', p_height,
        'fps', p_fps,
        'codec', p_codec,
        'format', p_format,
        'source_video_hash', p_source_video_hash,
        'state', 'recorded'
    );
end
$body$;
revoke all on function private.record_video_metadata_impl(uuid,uuid,uuid,double precision,integer,integer,double precision,text,bigint,text,bigint,text,integer,integer,timestamptz,text) from public,anon,authenticated,service_role;
grant execute on function private.record_video_metadata_impl(uuid,uuid,uuid,double precision,integer,integer,double precision,text,bigint,text,bigint,text,integer,integer,timestamptz,text) to service_role;

create function public.record_video_metadata(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_duration_seconds double precision,
    p_width integer,
    p_height integer,
    p_fps double precision,
    p_codec text,
    p_bitrate bigint,
    p_format text,
    p_size_bytes bigint,
    p_audio_codec text,
    p_audio_sample_rate integer,
    p_audio_channels integer,
    p_creation_time timestamptz,
    p_source_video_hash text
) returns jsonb
language sql security invoker set search_path='' as $$
select private.record_video_metadata_impl(p_id, p_workspace, p_actor, p_duration_seconds, p_width, p_height, p_fps, p_codec, p_bitrate, p_format, p_size_bytes, p_audio_codec, p_audio_sample_rate, p_audio_channels, p_creation_time, p_source_video_hash);
$$;
revoke all on function public.record_video_metadata(uuid,uuid,uuid,double precision,integer,integer,double precision,text,bigint,text,bigint,text,integer,integer,timestamptz,text) from public,anon,authenticated,service_role;
grant execute on function public.record_video_metadata(uuid,uuid,uuid,double precision,integer,integer,double precision,text,bigint,text,bigint,text,integer,integer,timestamptz,text) to service_role;

-- Record video frame.
create function private.record_video_frame_impl(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_frame_number integer,
    p_timestamp_seconds double precision,
    p_is_keyframe boolean,
    p_content_hash text,
    p_source_video_hash text
) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare
    frame_id uuid;
begin
    if auth.role() is distinct from 'service_role' then
        raise exception 'Forbidden' using errcode='42501';
    end if;

    insert into private.video_frames (
        id, workspace_id, actor_id, frame_number, timestamp_seconds,
        is_keyframe, content_hash, source_video_hash, extracted_at
    ) values (
        gen_random_uuid(), p_workspace, p_actor, p_frame_number, p_timestamp_seconds,
        p_is_keyframe, p_content_hash, p_source_video_hash, statement_timestamp()
    ) returning id into frame_id;

    return jsonb_build_object(
        'frame_id', frame_id,
        'frame_number', p_frame_number,
        'timestamp_seconds', p_timestamp_seconds,
        'is_keyframe', p_is_keyframe,
        'state', 'recorded'
    );
end
$body$;
revoke all on function private.record_video_frame_impl(uuid,uuid,uuid,integer,double precision,boolean,text,text) from public,anon,authenticated,service_role;
grant execute on function private.record_video_frame_impl(uuid,uuid,uuid,integer,double precision,boolean,text,text) to service_role;

create function public.record_video_frame(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_frame_number integer,
    p_timestamp_seconds double precision,
    p_is_keyframe boolean,
    p_content_hash text,
    p_source_video_hash text
) returns jsonb
language sql security invoker set search_path='' as $$
select private.record_video_frame_impl(p_id, p_workspace, p_actor, p_frame_number, p_timestamp_seconds, p_is_keyframe, p_content_hash, p_source_video_hash);
$$;
revoke all on function public.record_video_frame(uuid,uuid,uuid,integer,double precision,boolean,text,text) from public,anon,authenticated,service_role;
grant execute on function public.record_video_frame(uuid,uuid,uuid,integer,double precision,boolean,text,text) to service_role;

-- Record keyframe.
create function private.record_keyframe_impl(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_frame_number integer,
    p_timestamp_seconds double precision,
    p_importance_score double precision,
    p_content_hash text,
    p_source_video_hash text
) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare
    keyframe_id uuid;
begin
    if auth.role() is distinct from 'service_role' then
        raise exception 'Forbidden' using errcode='42501';
    end if;

    if p_importance_score < 0 or p_importance_score > 1 then
        raise exception 'Importance score must be between 0 and 1' using errcode='22023';
    end if;

    insert into private.video_keyframes (
        id, workspace_id, actor_id, frame_number, timestamp_seconds,
        importance_score, content_hash, source_video_hash, extracted_at
    ) values (
        gen_random_uuid(), p_workspace, p_actor, p_frame_number, p_timestamp_seconds,
        p_importance_score, p_content_hash, p_source_video_hash, statement_timestamp()
    ) returning id into keyframe_id;

    return jsonb_build_object(
        'keyframe_id', keyframe_id,
        'frame_number', p_frame_number,
        'timestamp_seconds', p_timestamp_seconds,
        'importance_score', p_importance_score,
        'state', 'recorded'
    );
end
$body$;
revoke all on function private.record_keyframe_impl(uuid,uuid,uuid,integer,double precision,double precision,text,text) from public,anon,authenticated,service_role;
grant execute on function private.record_keyframe_impl(uuid,uuid,uuid,integer,double precision,double precision,text,text) to service_role;

create function public.record_keyframe(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_frame_number integer,
    p_timestamp_seconds double precision,
    p_importance_score double precision,
    p_content_hash text,
    p_source_video_hash text
) returns jsonb
language sql security invoker set search_path='' as $$
select private.record_keyframe_impl(p_id, p_workspace, p_actor, p_frame_number, p_timestamp_seconds, p_importance_score, p_content_hash, p_source_video_hash);
$$;
revoke all on function public.record_keyframe(uuid,uuid,uuid,integer,double precision,double precision,text,text) from public,anon,authenticated,service_role;
grant execute on function public.record_keyframe(uuid,uuid,uuid,integer,double precision,double precision,text,text) to service_role;

-- Record scene.
create function private.record_scene_impl(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_scene_number integer,
    p_start_time double precision,
    p_end_time double precision,
    p_start_frame integer,
    p_end_frame integer,
    p_description text,
    p_keyframes jsonb,
    p_source_video_hash text
) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare
    scene_id uuid;
begin
    if auth.role() is distinct from 'service_role' then
        raise exception 'Forbidden' using errcode='42501';
    end if;

    insert into private.video_scenes (
        id, workspace_id, actor_id, scene_number, start_time, end_time,
        start_frame, end_frame, description, keyframes, source_video_hash, segmented_at
    ) values (
        gen_random_uuid(), p_workspace, p_actor, p_scene_number, p_start_time,
        p_end_time, p_start_frame, p_end_frame, p_description, p_keyframes,
        p_source_video_hash, statement_timestamp()
    ) returning id into scene_id;

    return jsonb_build_object(
        'scene_id', scene_id,
        'scene_number', p_scene_number,
        'start_time', p_start_time,
        'end_time', p_end_time,
        'state', 'recorded'
    );
end
$body$;
revoke all on function private.record_scene_impl(uuid,uuid,uuid,integer,double precision,double precision,integer,integer,text,jsonb,text) from public,anon,authenticated,service_role;
grant execute on function private.record_scene_impl(uuid,uuid,uuid,integer,double precision,double precision,integer,integer,text,jsonb,text) to service_role;

create function public.record_scene(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_scene_number integer,
    p_start_time double precision,
    p_end_time double precision,
    p_start_frame integer,
    p_end_frame integer,
    p_description text,
    p_keyframes jsonb,
    p_source_video_hash text
) returns jsonb
language sql security invoker set search_path='' as $$
select private.record_scene_impl(p_id, p_workspace, p_actor, p_scene_number, p_start_time, p_end_time, p_start_frame, p_end_frame, p_description, p_keyframes, p_source_video_hash);
$$;
revoke all on function public.record_scene(uuid,uuid,uuid,integer,double precision,double precision,integer,integer,text,jsonb,text) from public,anon,authenticated,service_role;
grant execute on function public.record_scene(uuid,uuid,uuid,integer,double precision,double precision,integer,integer,text,jsonb,text) to service_role;

-- Record video summary.
create function private.record_video_summary_impl(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_summary_text text,
    p_key_scenes jsonb,
    p_keyframes jsonb,
    p_duration_seconds double precision,
    p_confidence double precision,
    p_source_video_hash text
) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare
    summary_id uuid;
begin
    if auth.role() is distinct from 'service_role' then
        raise exception 'Forbidden' using errcode='42501';
    end if;

    if p_confidence < 0 or p_confidence > 1 then
        raise exception 'Confidence must be between 0 and 1' using errcode='22023';
    end if;

    insert into private.video_summaries (
        id, workspace_id, actor_id, summary_text, key_scenes, keyframes,
        duration_seconds, confidence, source_video_hash, created_at
    ) values (
        gen_random_uuid(), p_workspace, p_actor, p_summary_text, p_key_scenes,
        p_keyframes, p_duration_seconds, p_confidence, p_source_video_hash, statement_timestamp()
    ) returning id into summary_id;

    return jsonb_build_object(
        'summary_id', summary_id,
        'workspace_id', p_workspace,
        'actor_id', p_actor,
        'duration_seconds', p_duration_seconds,
        'confidence', p_confidence,
        'state', 'recorded'
    );
end
$body$;
revoke all on function private.record_video_summary_impl(uuid,uuid,uuid,text,jsonb,jsonb,double precision,double precision,text) from public,anon,authenticated,service_role;
grant execute on function private.record_video_summary_impl(uuid,uuid,uuid,text,jsonb,jsonb,double precision,double precision,text) to service_role;

create function public.record_video_summary(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_summary_text text,
    p_key_scenes jsonb,
    p_keyframes jsonb,
    p_duration_seconds double precision,
    p_confidence double precision,
    p_source_video_hash text
) returns jsonb
language sql security invoker set search_path='' as $$
select private.record_video_summary_impl(p_id, p_workspace, p_actor, p_summary_text, p_key_scenes, p_keyframes, p_duration_seconds, p_confidence, p_source_video_hash);
$$;
revoke all on function public.record_video_summary(uuid,uuid,uuid,text,jsonb,jsonb,double precision,double precision,text) from public,anon,authenticated,service_role;
grant execute on function public.record_video_summary(uuid,uuid,uuid,text,jsonb,jsonb,double precision,double precision,text) to service_role;

-- Record video VQA result.
create function private.record_video_vqa_impl(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_question text,
    p_answer text,
    p_confidence double precision,
    p_evidence_frames jsonb,
    p_evidence_timestamps jsonb,
    p_source_video_hash text,
    p_model_id text
) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare
    vqa_id uuid;
begin
    if auth.role() is distinct from 'service_role' then
        raise exception 'Forbidden' using errcode='42501';
    end if;

    if p_confidence < 0 or p_confidence > 1 then
        raise exception 'Confidence must be between 0 and 1' using errcode='22023';
    end if;

    insert into private.video_vqa_results (
        id, workspace_id, actor_id, question, answer, confidence,
        evidence_frames, evidence_timestamps, source_video_hash, model_id, created_at
    ) values (
        gen_random_uuid(), p_workspace, p_actor, p_question, p_answer, p_confidence,
        p_evidence_frames, p_evidence_timestamps, p_source_video_hash, p_model_id, statement_timestamp()
    ) returning id into vqa_id;

    return jsonb_build_object(
        'vqa_id', vqa_id,
        'workspace_id', p_workspace,
        'actor_id', p_actor,
        'confidence', p_confidence,
        'state', 'recorded'
    );
end
$body$;
revoke all on function private.record_video_vqa_impl(uuid,uuid,uuid,text,text,double precision,jsonb,jsonb,text,text) from public,anon,authenticated,service_role;
grant execute on function private.record_video_vqa_impl(uuid,uuid,uuid,text,text,double precision,jsonb,jsonb,text,text) to service_role;

create function public.record_video_vqa(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_question text,
    p_answer text,
    p_confidence double precision,
    p_evidence_frames jsonb,
    p_evidence_timestamps jsonb,
    p_source_video_hash text,
    p_model_id text
) returns jsonb
language sql security invoker set search_path='' as $$
select private.record_video_vqa_impl(p_id, p_workspace, p_actor, p_question, p_answer, p_confidence, p_evidence_frames, p_evidence_timestamps, p_source_video_hash, p_model_id);
$$;
revoke all on function public.record_video_vqa(uuid,uuid,uuid,text,text,double precision,jsonb,jsonb,text,text) from public,anon,authenticated,service_role;
grant execute on function public.record_video_vqa(uuid,uuid,uuid,text,text,double precision,jsonb,jsonb,text,text) to service_role;

-- Record video captions.
create function private.record_video_captions_impl(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_format text,
    p_captions jsonb,
    p_language text,
    p_total_duration double precision,
    p_source_video_hash text,
    p_model_id text
) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare
    caption_id uuid;
begin
    if auth.role() is distinct from 'service_role' then
        raise exception 'Forbidden' using errcode='42501';
    end if;

    if p_format not in ('srt','vtt','ass','json') then
        raise exception 'Invalid caption format' using errcode='22023';
    end if;

    insert into private.video_captions (
        id, workspace_id, actor_id, format, captions, language,
        total_duration, source_video_hash, model_id, created_at
    ) values (
        gen_random_uuid(), p_workspace, p_actor, p_format, p_captions,
        p_language, p_total_duration, p_source_video_hash, p_model_id, statement_timestamp()
    ) returning id into caption_id;

    return jsonb_build_object(
        'caption_id', caption_id,
        'workspace_id', p_workspace,
        'actor_id', p_actor,
        'format', p_format,
        'language', p_language,
        'total_duration', p_total_duration,
        'state', 'recorded'
    );
end
$body$;
revoke all on function private.record_video_captions_impl(uuid,uuid,uuid,text,jsonb,text,double precision,text,text) from public,anon,authenticated,service_role;
grant execute on function private.record_video_captions_impl(uuid,uuid,uuid,text,jsonb,text,double precision,text,text) to service_role;

create function public.record_video_captions(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_format text,
    p_captions jsonb,
    p_language text,
    p_total_duration double precision,
    p_source_video_hash text,
    p_model_id text
) returns jsonb
language sql security invoker set search_path='' as $$
select private.record_video_captions_impl(p_id, p_workspace, p_actor, p_format, p_captions, p_language, p_total_duration, p_source_video_hash, p_model_id);
$$;
revoke all on function public.record_video_captions(uuid,uuid,uuid,text,jsonb,text,double precision,text,text) from public,anon,authenticated,service_role;
grant execute on function public.record_video_captions(uuid,uuid,uuid,text,jsonb,text,double precision,text,text) to service_role;

-- Record video processing result.
create function private.record_video_processing_impl(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_video_id uuid,
    p_format text,
    p_width integer,
    p_height integer,
    p_duration_seconds double precision,
    p_size_bytes bigint,
    p_content_hash text,
    p_operations text[],
    p_processing_time_ms integer
) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare
    proc_id uuid;
begin
    if auth.role() is distinct from 'service_role' then
        raise exception 'Forbidden' using errcode='42501';
    end if;

    if p_format not in ('mp4','webm','mov','avi','mkv','flv','m4v') then
        raise exception 'Invalid video format' using errcode='22023';
    end if;

    insert into private.video_processing_results (
        id, workspace_id, actor_id, video_id, format, width, height,
        duration_seconds, size_bytes, content_hash, operations, processing_time_ms, created_at
    ) values (
        gen_random_uuid(), p_workspace, p_actor, p_video_id, p_format, p_width,
        p_height, p_duration_seconds, p_size_bytes, p_content_hash, p_operations,
        p_processing_time_ms, statement_timestamp()
    ) returning id into proc_id;

    return jsonb_build_object(
        'processing_id', proc_id,
        'workspace_id', p_workspace,
        'actor_id', p_actor,
        'video_id', p_video_id,
        'format', p_format,
        'width', p_width,
        'height', p_height,
        'duration_seconds', p_duration_seconds,
        'operations', p_operations,
        'state', 'processed'
    );
end
$body$;
revoke all on function private.record_video_processing_impl(uuid,uuid,uuid,uuid,text,integer,integer,double precision,bigint,text,text[],integer) from public,anon,authenticated,service_role;
grant execute on function private.record_video_processing_impl(uuid,uuid,uuid,uuid,text,integer,integer,double precision,bigint,text,text[],integer) to service_role;

create function public.record_video_processing(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_video_id uuid,
    p_format text,
    p_width integer,
    p_height integer,
    p_duration_seconds double precision,
    p_size_bytes bigint,
    p_content_hash text,
    p_operations text[],
    p_processing_time_ms integer
) returns jsonb
language sql security invoker set search_path='' as $$
select private.record_video_processing_impl(p_id, p_workspace, p_actor, p_video_id, p_format, p_width, p_height, p_duration_seconds, p_size_bytes, p_content_hash, p_operations, p_processing_time_ms);
$$;
revoke all on function public.record_video_processing(uuid,uuid,uuid,uuid,text,integer,integer,double precision,bigint,text,text[],integer) from public,anon,authenticated,service_role;
grant execute on function public.record_video_processing(uuid,uuid,uuid,uuid,text,integer,integer,double precision,bigint,text,text[],integer) to service_role;

commit;
