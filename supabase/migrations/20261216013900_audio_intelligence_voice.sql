-- Audio and real-time voice intelligence for Phase 15/28.
-- Advisory only; PostgreSQL admission remains authoritative.
begin;

-- Audio model registry with capabilities and hardware requirements.
create table if not exists private.audio_models (
    id uuid primary key default gen_random_uuid(),
    workspace_id uuid not null,
    actor_id uuid not null,
    model_id text not null,
    alias text not null,
    backend text not null check (backend in ('transformers','whisper','faster_whisper','speechbrain','espnet','coqui_tts','bark','tortoise_tts','silero_vad','webrtc_vad','pyannote','nemo')),
    capabilities text[] not null check (capabilities <@ array['speech_to_text','text_to_speech','voice_activity_detection','speaker_diarization','language_identification','audio_enhancement','noise_reduction','audio_summarization','timestamp_generation','speaker_separation']::text[]),
    input_format text not null default 'audio',
    output_format text not null default 'text',
    languages text[] not null default '{}',
    sample_rate integer not null default 16000 check (sample_rate >= 8000 and sample_rate <= 48000),
    requires_gpu boolean not null default false,
    vram_required_mb integer not null default 0,
    max_duration_seconds integer not null default 3600 check (max_duration_seconds >= 1 and max_duration_seconds <= 86400),
    discovered_at timestamptz not null default statement_timestamp(),
    last_verified_at timestamptz not null default statement_timestamp()
);

alter table private.audio_models
    add constraint audio_models_workspace_fkey foreign key (workspace_id) references public.workspaces(id);

create index if not exists audio_models_workspace_idx on private.audio_models(workspace_id, actor_id, discovered_at desc);
create index if not exists audio_models_capabilities_idx on private.audio_models using gin(capabilities);
create index if not exists audio_models_backend_idx on private.audio_models(backend);

alter table private.audio_models enable row level security;
create policy audio_models_owner_policy on private.audio_models
    for all to authenticated using (actor_id = auth.uid());

-- Transcription results tracking.
create table if not exists private.transcription_results (
    id uuid primary key default gen_random_uuid(),
    workspace_id uuid not null,
    actor_id uuid not null,
    model_id text not null,
    model_alias text not null,
    language text not null,
    text text not null,
    confidence double precision not null check (confidence >= 0 and confidence <= 1),
    segments jsonb not null default '[]'::jsonb,
    duration_seconds double precision not null default 0,
    word_timestamps jsonb not null default '[]'::jsonb,
    source_audio_hash text not null check (source_audio_hash ~ '^[0-9a-f]{64}$'),
    created_at timestamptz not null default statement_timestamp()
);

alter table private.transcription_results
    add constraint transcription_results_workspace_fkey foreign key (workspace_id) references public.workspaces(id);

create index if not exists transcription_results_workspace_idx on private.transcription_results(workspace_id, actor_id, created_at desc);

alter table private.transcription_results enable row level security;
create policy transcription_results_owner_policy on private.transcription_results
    for all to authenticated using (actor_id = auth.uid());

-- TTS synthesis results tracking.
create table if not exists private.tts_results (
    id uuid primary key default gen_random_uuid(),
    workspace_id uuid not null,
    actor_id uuid not null,
    model_id text not null,
    model_alias text not null,
    text text not null,
    language text not null default 'en',
    speaker text,
    format text not null check (format in ('wav','mp3','ogg','flac')),
    sample_rate integer not null default 16000,
    duration_seconds double precision not null,
    content_hash text not null check (content_hash ~ '^[0-9a-f]{64}$'),
    created_at timestamptz not null default statement_timestamp()
);

alter table private.tts_results
    add constraint tts_results_workspace_fkey foreign key (workspace_id) references public.workspaces(id);

create index if not exists tts_results_workspace_idx on private.tts_results(workspace_id, actor_id, created_at desc);

alter table private.tts_results enable row level security;
create policy tts_results_owner_policy on private.tts_results
    for all to authenticated using (actor_id = auth.uid());

-- Voice activity detection results.
create table if not exists private.vad_results (
    id uuid primary key default gen_random_uuid(),
    workspace_id uuid not null,
    actor_id uuid not null,
    model_id text not null,
    model_alias text not null,
    speech_segments jsonb not null default '[]'::jsonb,
    total_speech_duration double precision not null default 0,
    total_silence_duration double precision not null default 0,
    threshold double precision not null default 0.5,
    min_speech_duration double precision not null default 0.1,
    min_silence_duration double precision not null default 0.5,
    source_audio_hash text not null check (source_audio_hash ~ '^[0-9a-f]{64}$'),
    created_at timestamptz not null default statement_timestamp()
);

alter table private.vad_results
    add constraint vad_results_workspace_fkey foreign key (workspace_id) references public.workspaces(id);

create index if not exists vad_results_workspace_idx on private.vad_results(workspace_id, actor_id, created_at desc);

alter table private.vad_results enable row level security;
create policy vad_results_owner_policy on private.vad_results
    for all to authenticated using (actor_id = auth.uid());

-- Speaker diarization results.
create table if not exists private.diarization_results (
    id uuid primary key default gen_random_uuid(),
    workspace_id uuid not null,
    actor_id uuid not null,
    model_id text not null,
    model_alias text not null,
    num_speakers integer not null check (num_speakers >= 1),
    speakers jsonb not null default '[]'::jsonb,
    segments jsonb not null default '[]'::jsonb,
    source_audio_hash text not null check (source_audio_hash ~ '^[0-9a-f]{64}$'),
    created_at timestamptz not null default statement_timestamp()
);

alter table private.diarization_results
    add constraint diarization_results_workspace_fkey foreign key (workspace_id) references public.workspaces(id);

create index if not exists diarization_results_workspace_idx on private.diarization_results(workspace_id, actor_id, created_at desc);

alter table private.diarization_results enable row level security;
create policy diarization_results_owner_policy on private.diarization_results
    for all to authenticated using (actor_id = auth.uid());

-- Language identification results.
create table if not exists private.language_id_results (
    id uuid primary key default gen_random_uuid(),
    workspace_id uuid not null,
    actor_id uuid not null,
    model_id text not null,
    model_alias text not null,
    language text not null,
    confidence double precision not null check (confidence >= 0 and confidence <= 1),
    alternatives jsonb not null default '[]'::jsonb,
    source_audio_hash text not null check (source_audio_hash ~ '^[0-9a-f]{64}$'),
    created_at timestamptz not null default statement_timestamp()
);

alter table private.language_id_results
    add constraint language_id_results_workspace_fkey foreign key (workspace_id) references public.workspaces(id);

create index if not exists language_id_results_workspace_idx on private.language_id_results(workspace_id, actor_id, created_at desc);

alter table private.language_id_results enable row level security;
create policy language_id_results_owner_policy on private.language_id_results
    for all to authenticated using (actor_id = auth.uid());

-- Audio enhancement results.
create table if not exists private.audio_enhancement_results (
    id uuid primary key default gen_random_uuid(),
    workspace_id uuid not null,
    actor_id uuid not null,
    model_id text not null,
    model_alias text not null,
    improvements text[] not null default '{}',
    format text not null default 'wav',
    sample_rate integer not null default 16000,
    source_audio_hash text not null check (source_audio_hash ~ '^[0-9a-f]{64}$'),
    created_at timestamptz not null default statement_timestamp()
);

alter table private.audio_enhancement_results
    add constraint audio_enhancement_results_workspace_fkey foreign key (workspace_id) references public.workspaces(id);

create index if not exists audio_enhancement_results_workspace_idx on private.audio_enhancement_results(workspace_id, actor_id, created_at desc);

alter table private.audio_enhancement_results enable row level security;
create policy audio_enhancement_results_owner_policy on private.audio_enhancement_results
    for all to authenticated using (actor_id = auth.uid());

-- Register audio model function.
create function private.register_audio_model_impl(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_model_id text,
    p_alias text,
    p_backend text,
    p_capabilities text[],
    p_input_format text,
    p_output_format text,
    p_languages text[],
    p_sample_rate integer,
    p_requires_gpu boolean,
    p_vram_required_mb integer,
    p_max_duration_seconds integer
) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare
    model_id uuid;
begin
    if auth.role() is distinct from 'service_role' then
        raise exception 'Forbidden' using errcode='42501';
    end if;

    if exists (select 1 from private.audio_models where model_id = p_model_id and workspace_id = p_workspace) then
        raise exception 'Model already registered' using errcode='23505';
    end if;

    if p_backend not in ('transformers','whisper','faster_whisper','speechbrain','espnet','coqui_tts','bark','tortoise_tts','silero_vad','webrtc_vad','pyannote','nemo') then
        raise exception 'Invalid backend' using errcode='22023';
    end if;

    if p_capabilities is not null then
        for cap in select value from jsonb_array_elements_text(p_capabilities) loop
            if cap not in ('speech_to_text','text_to_speech','voice_activity_detection','speaker_diarization','language_identification','audio_enhancement','noise_reduction','audio_summarization','timestamp_generation','speaker_separation') then
                raise exception 'Invalid capability: ' || cap using errcode='22023';
            end if;
        end loop;
    end if;

    if p_backend not in ('transformers','whisper','faster_whisper','speechbrain','espnet','coqui_tts','bark','tortoise_tts','silero_vad','webrtc_vad','pyannote','nemo') then
        raise exception 'Invalid backend' using errcode='22023';
    end if;

    if p_sample_rate < 8000 or p_sample_rate > 48000 then
        raise exception 'Invalid sample rate' using errcode='22023';
    end if;

    if p_vram_required_mb < 0 then
        raise exception 'VRAM required must be non-negative' using errcode='22023';
    end if;

    insert into private.audio_models (
        id, workspace_id, actor_id, model_id, alias, backend, capabilities,
        input_format, output_format, languages, sample_rate, requires_gpu,
        vram_required_mb, max_duration_seconds, discovered_at, last_verified_at
    ) values (
        gen_random_uuid(), p_workspace, p_actor, p_model_id, p_alias, p_backend,
        p_capabilities, p_input_format, p_output_format, p_languages, p_sample_rate,
        p_requires_gpu, p_vram_required_mb, p_max_duration_seconds,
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
        'languages', p_languages,
        'sample_rate', p_sample_rate,
        'requires_gpu', p_requires_gpu,
        'vram_required_mb', p_vram_required_mb,
        'discovered_at', statement_timestamp(),
        'state', 'registered'
    );
end
$body$;
revoke all on function private.register_audio_model_impl(uuid,uuid,uuid,text,text,text,text[],text,text,text[],integer,boolean,integer,integer) from public,anon,authenticated,service_role;
grant execute on function private.register_audio_model_impl(uuid,uuid,uuid,text,text,text,text[],text,text,text[],integer,boolean,integer,integer) to service_role;

create function public.register_audio_model(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_model_id text,
    p_alias text,
    p_backend text,
    p_capabilities text[],
    p_input_format text,
    p_output_format text,
    p_languages text[],
    p_sample_rate integer,
    p_requires_gpu boolean,
    p_vram_required_mb integer,
    p_max_duration_seconds integer
) returns jsonb
language sql security invoker set search_path='' as $$
select private.register_audio_model_impl(p_id, p_workspace, p_actor, p_model_id, p_alias, p_backend, p_capabilities, p_input_format, p_output_format, p_languages, p_sample_rate, p_requires_gpu, p_vram_required_mb, p_max_duration_seconds);
$$;
revoke all on function public.register_audio_model(uuid,uuid,uuid,text,text,text,text[],text,text,text[],integer,boolean,integer,integer) from public,anon,authenticated,service_role;
grant execute on function public.register_audio_model(uuid,uuid,uuid,text,text,text,text[],text,text,text[],integer,boolean,integer,integer) to service_role;

-- Record transcription result.
create function private.record_transcription_impl(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_model_id text,
    p_model_alias text,
    p_language text,
    p_text text,
    p_confidence double precision,
    p_segments jsonb,
    p_duration_seconds double precision,
    p_word_timestamps jsonb,
    p_source_audio_hash text
) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare
    result_id uuid;
begin
    if auth.role() is distinct from 'service_role' then
        raise exception 'Forbidden' using errcode='42501';
    end if;

    if p_confidence < 0 or p_confidence > 1 then
        raise exception 'Confidence must be between 0 and 1' using errcode='22023';
    end if;

    insert into private.transcription_results (
        id, workspace_id, actor_id, model_id, model_alias, language,
        text, confidence, segments, duration_seconds, word_timestamps,
        source_audio_hash, created_at
    ) values (
        gen_random_uuid(), p_workspace, p_actor, p_model_id, p_model_alias, p_language,
        p_text, p_confidence, p_segments, p_duration_seconds, p_word_timestamps,
        p_source_audio_hash, statement_timestamp()
    ) returning id into result_id;

    return jsonb_build_object(
        'result_id', result_id,
        'workspace_id', p_workspace,
        'actor_id', p_actor,
        'model_id', p_model_id,
        'model_alias', p_model_alias,
        'language', p_language,
        'confidence', p_confidence,
        'duration_seconds', p_duration_seconds,
        'created_at', statement_timestamp(),
        'state', 'recorded'
    );
end
$body$;
revoke all on function private.record_transcription_impl(uuid,uuid,uuid,text,text,text,text,double precision,jsonb,double precision,jsonb,text) from public,anon,authenticated,service_role;
grant execute on function private.record_transcription_impl(uuid,uuid,uuid,text,text,text,text,double precision,jsonb,double precision,jsonb,text) to service_role;

create function public.record_transcription(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_model_id text,
    p_model_alias text,
    p_language text,
    p_text text,
    p_confidence double precision,
    p_segments jsonb,
    p_duration_seconds double precision,
    p_word_timestamps jsonb,
    p_source_audio_hash text
) returns jsonb
language sql security invoker set search_path='' as $$
select private.record_transcription_impl(p_id, p_workspace, p_actor, p_model_id, p_model_alias, p_language, p_text, p_confidence, p_segments, p_duration_seconds, p_word_timestamps, p_source_audio_hash);
$$;
revoke all on function public.record_transcription(uuid,uuid,uuid,text,text,text,text,double precision,jsonb,double precision,jsonb,text) from public,anon,authenticated,service_role;
grant execute on function public.record_transcription(uuid,uuid,uuid,text,text,text,text,double precision,jsonb,double precision,jsonb,text) to service_role;

-- Record TTS result.
create function private.record_tts_impl(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_model_id text,
    p_model_alias text,
    p_text text,
    p_language text,
    p_speaker text,
    p_format text,
    p_sample_rate integer,
    p_duration_seconds double precision,
    p_content_hash text
) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare
    result_id uuid;
begin
    if auth.role() is distinct from 'service_role' then
        raise exception 'Forbidden' using errcode='42501';
    end if;

    insert into private.tts_results (
        id, workspace_id, actor_id, model_id, model_alias, text, language,
        speaker, format, sample_rate, duration_seconds, content_hash, created_at
    ) values (
        gen_random_uuid(), p_workspace, p_actor, p_model_id, p_model_alias,
        p_text, p_language, p_speaker, p_format, p_sample_rate,
        p_duration_seconds, p_content_hash, statement_timestamp()
    ) returning id into result_id;

    return jsonb_build_object(
        'result_id', result_id,
        'workspace_id', p_workspace,
        'actor_id', p_actor,
        'model_id', p_model_id,
        'model_alias', p_model_alias,
        'duration_seconds', p_duration_seconds,
        'state', 'recorded'
    );
end
$body$;
revoke all on function private.record_tts_impl(uuid,uuid,uuid,text,text,text,text,text,text,integer,double precision,text) from public,anon,authenticated,service_role;
grant execute on function private.record_tts_impl(uuid,uuid,uuid,text,text,text,text,text,text,integer,double precision,text) to service_role;

create function public.record_tts(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_model_id text,
    p_model_alias text,
    p_text text,
    p_language text,
    p_speaker text,
    p_format text,
    p_sample_rate integer,
    p_duration_seconds double precision,
    p_content_hash text
) returns jsonb
language sql security invoker set search_path='' as $$
select private.record_tts_impl(p_id, p_workspace, p_actor, p_model_id, p_model_alias, p_text, p_language, p_speaker, p_format, p_sample_rate, p_duration_seconds, p_content_hash);
$$;
revoke all on function public.record_tts(uuid,uuid,uuid,text,text,text,text,text,text,integer,double precision,text) from public,anon,authenticated,service_role;
grant execute on function public.record_tts(uuid,uuid,uuid,text,text,text,text,text,text,integer,double precision,text) to service_role;

-- Record VAD result.
create function private.record_vad_impl(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_model_id text,
    p_model_alias text,
    p_speech_segments jsonb,
    p_total_speech_duration double precision,
    p_total_silence_duration double precision,
    p_threshold double precision,
    p_min_speech_duration double precision,
    p_min_silence_duration double precision,
    p_source_audio_hash text
) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare
    result_id uuid;
begin
    if auth.role() is distinct from 'service_role' then
        raise exception 'Forbidden' using errcode='42501';
    end if;

    insert into private.vad_results (
        id, workspace_id, actor_id, model_id, model_alias,
        speech_segments, total_speech_duration, total_silence_duration,
        threshold, min_speech_duration, min_silence_duration,
        source_audio_hash, created_at
    ) values (
        gen_random_uuid(), p_workspace, p_actor, p_model_id, p_model_alias,
        p_speech_segments, p_total_speech_duration, p_total_silence_duration,
        p_threshold, p_min_speech_duration, p_min_silence_duration,
        p_source_audio_hash, statement_timestamp()
    ) returning id into result_id;

    return jsonb_build_object(
        'result_id', result_id,
        'workspace_id', p_workspace,
        'actor_id', p_actor,
        'model_id', p_model_id,
        'model_alias', p_model_alias,
        'total_speech_duration', p_total_speech_duration,
        'total_silence_duration', p_total_silence_duration,
        'state', 'recorded'
    );
end
$body$;
revoke all on function private.record_vad_impl(uuid,uuid,uuid,text,text,jsonb,double precision,double precision,double precision,double precision,double precision,text) from public,anon,authenticated,service_role;
grant execute on function private.record_vad_impl(uuid,uuid,uuid,text,text,jsonb,double precision,double precision,double precision,double precision,double precision,text) to service_role;

create function public.record_vad(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_model_id text,
    p_model_alias text,
    p_speech_segments jsonb,
    p_total_speech_duration double precision,
    p_total_silence_duration double precision,
    p_threshold double precision,
    p_min_speech_duration double precision,
    p_min_silence_duration double precision,
    p_source_audio_hash text
) returns jsonb
language sql security invoker set search_path='' as $$
select private.record_vad_impl(p_id, p_workspace, p_actor, p_model_id, p_model_alias, p_speech_segments, p_total_speech_duration, p_total_silence_duration, p_threshold, p_min_speech_duration, p_min_silence_duration, p_source_audio_hash);
$$;
revoke all on function public.record_vad(uuid,uuid,uuid,text,text,jsonb,double precision,double precision,double precision,double precision,double precision,text) from public,anon,authenticated,service_role;
grant execute on function public.record_vad(uuid,uuid,uuid,text,text,jsonb,double precision,double precision,double precision,double precision,double precision,text) to service_role;

-- Record diarization result.
create function private.record_diarization_impl(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_model_id text,
    p_model_alias text,
    p_num_speakers integer,
    p_speakers jsonb,
    p_segments jsonb,
    p_source_audio_hash text
) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare
    result_id uuid;
begin
    if auth.role() is distinct from 'service_role' then
        raise exception 'Forbidden' using errcode='42501';
    end if;

    if p_num_speakers < 1 then
        raise exception 'Must have at least 1 speaker' using errcode='22023';
    end if;

    insert into private.diarization_results (
        id, workspace_id, actor_id, model_id, model_alias, num_speakers,
        speakers, segments, source_audio_hash, created_at
    ) values (
        gen_random_uuid(), p_workspace, p_actor, p_model_id, p_model_alias,
        p_num_speakers, p_speakers, p_segments, p_source_audio_hash, statement_timestamp()
    ) returning id into result_id;

    return jsonb_build_object(
        'result_id', result_id,
        'workspace_id', p_workspace,
        'actor_id', p_actor,
        'model_id', p_model_id,
        'model_alias', p_model_alias,
        'num_speakers', p_num_speakers,
        'state', 'recorded'
    );
end
$body$;
revoke all on function private.record_diarization_impl(uuid,uuid,uuid,text,text,integer,jsonb,jsonb,text) from public,anon,authenticated,service_role;
grant execute on function private.record_diarization_impl(uuid,uuid,uuid,text,text,integer,jsonb,jsonb,text) to service_role;

create function public.record_diarization(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_model_id text,
    p_model_alias text,
    p_num_speakers integer,
    p_speakers jsonb,
    p_segments jsonb,
    p_source_audio_hash text
) returns jsonb
language sql security invoker set search_path='' as $$
select private.record_diarization_impl(p_id, p_workspace, p_actor, p_model_id, p_model_alias, p_num_speakers, p_speakers, p_segments, p_source_audio_hash);
$$;
revoke all on function public.record_diarization(uuid,uuid,uuid,text,text,integer,jsonb,jsonb,text) from public,anon,authenticated,service_role;
grant execute on function public.record_diarization(uuid,uuid,uuid,text,text,integer,jsonb,jsonb,text) to service_role;

-- Record language ID result.
create function private.record_language_id_impl(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_model_id text,
    p_model_alias text,
    p_language text,
    p_confidence double precision,
    p_alternatives jsonb,
    p_source_audio_hash text
) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare
    result_id uuid;
begin
    if auth.role() is distinct from 'service_role' then
        raise exception 'Forbidden' using errcode='42501';
    end if;

    if p_confidence < 0 or p_confidence > 1 then
        raise exception 'Confidence must be between 0 and 1' using errcode='22023';
    end if;

    insert into private.language_id_results (
        id, workspace_id, actor_id, model_id, model_alias, language,
        confidence, alternatives, source_audio_hash, created_at
    ) values (
        gen_random_uuid(), p_workspace, p_actor, p_model_id, p_model_alias,
        p_language, p_confidence, p_alternatives, p_source_audio_hash, statement_timestamp()
    ) returning id into result_id;

    return jsonb_build_object(
        'result_id', result_id,
        'workspace_id', p_workspace,
        'actor_id', p_actor,
        'model_id', p_model_id,
        'model_alias', p_model_alias,
        'language', p_language,
        'confidence', p_confidence,
        'state', 'recorded'
    );
end
$body$;
revoke all on function private.record_language_id_impl(uuid,uuid,uuid,text,text,text,double precision,jsonb,text) from public,anon,authenticated,service_role;
grant execute on function private.record_language_id_impl(uuid,uuid,uuid,text,text,text,double precision,jsonb,text) to service_role;

create function public.record_language_id(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_model_id text,
    p_model_alias text,
    p_language text,
    p_confidence double precision,
    p_alternatives jsonb,
    p_source_audio_hash text
) returns jsonb
language sql security invoker set search_path='' as $$
select private.record_language_id_impl(p_id, p_workspace, p_actor, p_model_id, p_model_alias, p_language, p_confidence, p_alternatives, p_source_audio_hash);
$$;
revoke all on function public.record_language_id(uuid,uuid,uuid,text,text,text,double precision,jsonb,text) from public,anon,authenticated,service_role;
grant execute on function public.record_language_id(uuid,uuid,uuid,text,text,text,double precision,jsonb,text) to service_role;

-- Record audio enhancement result.
create function private.record_audio_enhancement_impl(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_model_id text,
    p_model_alias text,
    p_improvements text[],
    p_format text,
    p_sample_rate integer,
    p_source_audio_hash text
) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare
    result_id uuid;
begin
    if auth.role() is distinct from 'service_role' then
        raise exception 'Forbidden' using errcode='42501';
    end if;

    insert into private.audio_enhancement_results (
        id, workspace_id, actor_id, model_id, model_alias,
        improvements, format, sample_rate, source_audio_hash, created_at
    ) values (
        gen_random_uuid(), p_workspace, p_actor, p_model_id, p_model_alias,
        p_improvements, p_format, p_sample_rate, p_source_audio_hash, statement_timestamp()
    ) returning id into result_id;

    return jsonb_build_object(
        'result_id', result_id,
        'workspace_id', p_workspace,
        'actor_id', p_actor,
        'model_id', p_model_id,
        'model_alias', p_model_alias,
        'improvements', p_improvements,
        'format', p_format,
        'sample_rate', p_sample_rate,
        'state', 'enhanced'
    );
end
$body$;
revoke all on function private.record_audio_enhancement_impl(uuid,uuid,uuid,text,text,text[],text,integer,text) from public,anon,authenticated,service_role;
grant execute on function private.record_audio_enhancement_impl(uuid,uuid,uuid,text,text,text[],text,integer,text) to service_role;

create function public.record_audio_enhancement(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_model_id text,
    p_model_alias text,
    p_improvements text[],
    p_format text,
    p_sample_rate integer,
    p_source_audio_hash text
) returns jsonb
language sql security invoker set search_path='' as $$
select private.record_audio_enhancement_impl(p_id, p_workspace, p_actor, p_model_id, p_model_alias, p_improvements, p_format, p_sample_rate, p_source_audio_hash);
$$;
revoke all on function public.record_audio_enhancement(uuid,uuid,uuid,text,text,text[],text,integer,text) from public,anon,authenticated,service_role;
grant execute on function public.record_audio_enhancement(uuid,uuid,uuid,text,text,text[],text,integer,text) to service_role;

commit;
