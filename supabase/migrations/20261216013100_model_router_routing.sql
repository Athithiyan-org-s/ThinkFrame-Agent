-- Automatic model routing for Phase 17.
-- Advisory only; PostgreSQL admission remains authoritative.
begin;

-- Model routing history for tracking selection decisions and outcomes.
create table if not exists private.model_routing_decisions (
    id uuid primary key default gen_random_uuid(),
    workspace_id uuid not null,
    actor_id uuid not null,
    objective_id uuid not null,
    intake_version integer not null,
    task_type text not null,
    selected_model_id text not null,
    selected_model_alias text not null,
    selected_model_engine text not null,
    selected_model_type text not null,
    selected_model_format text not null,
    reasoning text not null,
    confidence_score double precision not null check (confidence_score >= 0 and confidence_score <= 1),
    estimated_latency_ms integer,
    estimated_vram_mb integer,
    alternatives text[] not null default '{}',
    created_at timestamptz not null default statement_timestamp()
);

alter table private.model_routing_decisions
    add constraint model_routing_decisions_workspace_fkey foreign key (workspace_id) references public.workspaces(id);

create index if not exists model_routing_decisions_workspace_idx on private.model_routing_decisions(workspace_id, actor_id, created_at desc);
create index if not exists model_routing_decisions_objective_idx on private.model_routing_decisions(objective_id);

alter table private.model_routing_decisions enable row level security;
create policy model_routing_decisions_owner_policy on private.model_routing_decisions
    for all to authenticated using (actor_id = auth.uid());

-- Model performance tracking for routing decisions.
create table if not exists private.model_performance_tracking (
    id uuid primary key default gen_random_uuid(),
    workspace_id uuid not null,
    actor_id uuid not null,
    model_id text not null,
    model_alias text not null,
    task_type text not null,
    inference_count integer not null default 0,
    success_count integer not null default 0,
    failure_count integer not null default 0,
    total_latency_ms bigint not null default 0,
    avg_latency_ms double precision not null default 0,
    min_latency_ms integer,
    max_latency_ms integer,
    total_tokens_in bigint not null default 0,
    total_tokens_out bigint not null default 0,
    last_used_at timestamptz,
    created_at timestamptz not null default statement_timestamp()
);

alter table private.model_performance_tracking
    add constraint model_performance_tracking_workspace_fkey foreign key (workspace_id) references public.workspaces(id);

create index if not exists model_performance_tracking_workspace_idx on private.model_performance_tracking(workspace_id, actor_id, last_used_at desc);
create index if not exists model_performance_tracking_model_idx on private.model_performance_tracking(model_id);

alter table private.model_performance_tracking enable row level security;
create policy model_performance_tracking_owner_policy on private.model_performance_tracking
    for all to authenticated using (actor_id = auth.uid());

-- Record routing decision function.
create function private.record_routing_decision_impl(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_objective uuid,
    p_intake_version integer,
    p_task_type text,
    p_selected_model_id text,
    p_selected_model_alias text,
    p_selected_model_engine text,
    p_selected_model_type text,
    p_selected_model_format text,
    p_reasoning text,
    p_confidence_score double precision,
    p_estimated_latency_ms integer,
    p_estimated_vram_mb integer,
    p_alternatives text[]
) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare
    decision_id uuid;
begin
    if auth.role() is distinct from 'service_role' then
        raise exception 'Forbidden' using errcode='42501';
    end if;

    decision_id := p_id;

    insert into private.model_routing_decisions (
        id, workspace_id, actor_id, objective_id, intake_version,
        task_type, selected_model_id, selected_model_alias,
        selected_model_engine, selected_model_type, selected_model_format,
        reasoning, confidence_score, estimated_latency_ms,
        estimated_vram_mb, alternatives, created_at
    ) values (
        decision_id, p_workspace, p_actor, p_objective, p_intake_version,
        p_task_type, p_selected_model_id, p_selected_model_alias,
        p_selected_model_engine, p_selected_model_type, p_selected_model_format,
        p_reasoning, p_confidence_score, p_estimated_latency_ms,
        p_estimated_vram_mb, p_alternatives, statement_timestamp()
    );

    return jsonb_build_object(
        'decision_id', decision_id,
        'workspace_id', p_workspace,
        'actor_id', p_actor,
        'objective_id', p_objective,
        'task_type', p_task_type,
        'selected_model_id', p_selected_model_id,
        'selected_model_alias', p_selected_model_alias,
        'reasoning', p_reasoning,
        'confidence_score', p_confidence_score,
        'created_at', statement_timestamp(),
        'state', 'recorded'
    );
end
$body$;
revoke all on function private.record_routing_decision_impl(uuid,uuid,uuid,uuid,integer,text,text,text,text,text,text,text,double precision,integer,integer,text[]) from public,anon,authenticated,service_role;
grant execute on function private.record_routing_decision_impl(uuid,uuid,uuid,uuid,integer,text,text,text,text,text,text,text,double precision,integer,integer,text[]) to service_role;

create function public.record_routing_decision(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_objective uuid,
    p_intake_version integer,
    p_task_type text,
    p_selected_model_id text,
    p_selected_model_alias text,
    p_selected_model_engine text,
    p_selected_model_type text,
    p_selected_model_format text,
    p_reasoning text,
    p_confidence_score double precision,
    p_estimated_latency_ms integer,
    p_estimated_vram_mb integer,
    p_alternatives text[]
) returns jsonb
language sql security invoker set search_path='' as $$
select private.record_routing_decision_impl(p_id, p_workspace, p_actor, p_objective, p_intake_version, p_task_type, p_selected_model_id, p_selected_model_alias, p_selected_model_engine, p_selected_model_type, p_selected_model_format, p_reasoning, p_confidence_score, p_estimated_latency_ms, p_estimated_vram_mb, p_alternatives);
$$;
revoke all on function public.record_routing_decision(uuid,uuid,uuid,uuid,integer,text,text,text,text,text,text,text,double precision,integer,integer,text[]) from public,anon,authenticated,service_role;
grant execute on function public.record_routing_decision(uuid,uuid,uuid,uuid,integer,text,text,text,text,text,text,text,double precision,integer,integer,text[]) to service_role;

-- Record inference performance.
create function private.record_model_performance_impl(
    p_workspace uuid,
    p_actor uuid,
    p_model_id text,
    p_model_alias text,
    p_task_type text,
    p_latency_ms integer,
    p_tokens_in integer,
    p_tokens_out integer,
    p_success boolean
) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare
    perf_record jsonb;
begin
    if auth.role() is distinct from 'service_role' then
        raise exception 'Forbidden' using errcode='42501';
    end if;

    -- Upsert performance tracking
    insert into private.model_performance_tracking (
        workspace_id, actor_id, model_id, model_alias, task_type,
        inference_count, success_count, failure_count,
        total_latency_ms, avg_latency_ms, min_latency_ms, max_latency_ms,
        total_tokens_in, total_tokens_out, last_used_at, created_at
    ) values (
        p_workspace, p_actor, p_model_id, p_model_alias, p_task_type,
        1,
        case when p_success then 1 else 0 end,
        case when not p_success then 1 else 0 end,
        p_latency_ms,
        p_latency_ms::double precision,
        p_latency_ms,
        p_latency_ms,
        p_tokens_in,
        p_tokens_out,
        statement_timestamp(),
        statement_timestamp()
    ) on conflict (workspace_id, actor_id, model_id, task_type) do update set
        inference_count = model_performance_tracking.inference_count + 1,
        success_count = model_performance_tracking.success_count + case when p_success then 1 else 0 end,
        failure_count = model_performance_tracking.failure_count + case when not p_success then 1 else 0 end,
        total_latency_ms = model_performance_tracking.total_latency_ms + p_latency_ms,
        avg_latency_ms = (model_performance_tracking.total_latency_ms + p_latency_ms)::double precision /
                         nullif(model_performance_tracking.inference_count + 1, 0),
        min_latency_ms = least(coalesce(model_performance_tracking.min_latency_ms, p_latency_ms), p_latency_ms),
        max_latency_ms = greatest(coalesce(model_performance_tracking.max_latency_ms, p_latency_ms), p_latency_ms),
        total_tokens_in = model_performance_tracking.total_tokens_in + p_tokens_in,
        total_tokens_out = model_performance_tracking.total_tokens_out + p_tokens_out,
        last_used_at = statement_timestamp();

    select into perf_record row_to_json(t)
    from private.model_performance_tracking t
    where t.workspace_id = p_workspace and t.actor_id = p_actor
      and t.model_id = p_model_id and t.task_type = p_task_type
    limit 1;

    return perf_record;
end
$body$;
revoke all on function private.record_model_performance_impl(uuid,uuid,text,text,text,integer,integer,integer,boolean) from public,anon,authenticated,service_role;
grant execute on function private.record_model_performance_impl(uuid,uuid,text,text,text,integer,integer,integer,boolean) to service_role;

create function public.record_model_performance(
    p_workspace uuid,
    p_actor uuid,
    p_model_id text,
    p_model_alias text,
    p_task_type text,
    p_latency_ms integer,
    p_tokens_in integer,
    p_tokens_out integer,
    p_success boolean
) returns jsonb
language sql security invoker set search_path='' as $$
select private.record_model_performance_impl(p_workspace, p_actor, p_model_id, p_model_alias, p_task_type, p_latency_ms, p_tokens_in, p_tokens_out, p_success);
$$;
revoke all on function public.record_model_performance(uuid,uuid,text,text,text,integer,integer,integer,boolean) from public,anon,authenticated,service_role;
grant execute on function public.record_model_performance(uuid,uuid,text,text,text,integer,integer,integer,boolean) to service_role;

commit;
