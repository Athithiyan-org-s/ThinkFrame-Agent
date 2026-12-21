begin;
create table private.objective_model_runs (
    run_id uuid primary key references private.local_ai_runs(id) on delete cascade,
    objective_id uuid not null,
    objective_version integer not null,
    workspace_id uuid not null references public.workspaces(id) on delete cascade,
    actor_id uuid not null references auth.users(id) on delete cascade,
    route jsonb not null check(jsonb_typeof(route)='object' and octet_length(route::text)<=1024),
    input_tokens integer not null check(input_tokens between 1 and 4096),
    created_at timestamptz not null default clock_timestamp(),
    unique(objective_id, objective_version)
);
alter table private.objective_model_runs enable row level security;
revoke all on private.objective_model_runs from public,anon,authenticated,service_role;

create function public.dispatch_objective_model(p_workspace uuid,p_objective uuid,p_version integer,
    p_route jsonb,p_input integer,p_output integer)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
    o private.objective_intakes%rowtype;
    binding private.objective_model_runs%rowtype;
    actor uuid := auth.uid();
    run uuid;
    result jsonb;
begin
    if actor is null or private.job_actor_allowed(p_workspace,actor) is not true then
        raise exception 'Forbidden' using errcode='42501';
    end if;
    select * into o from private.objective_intakes where id=p_objective and workspace_id=p_workspace
        and actor_id=actor and version=p_version and cancelled_at is null and erased_at is null
        and expires_at>clock_timestamp() for update;
    if not found or o.intake is null or p_route->>'mode' is distinct from 'registered'
       or p_input is null or p_output is null or p_output not between 1 and 256
       or p_input+p_output>4096 or cardinality(o.clarification_ids)>0
       or coalesce(o.intake->>'interpretation_only','false')<>'false'
       or o.intake->>'deadline' is not null or o.intake->>'conversation_anchor' is not null
       or o.intake->>'followup_model' is not null
       or coalesce(o.intake->>'continue_after_interpretation','false')<>'false'
       or exists(select 1 from jsonb_each(o.intake) f
          where f.key in ('sources','models','constraints','exclusions','deliverables','missing_inputs')
          and f.value <> '[]'::jsonb)
       or coalesce(jsonb_strip_nulls(o.intake->'ceilings'),'{}'::jsonb)<>'{}'::jsonb then
        raise exception 'Requires a reviewed execution plan' using errcode='22023';
    end if;
    select * into binding from private.objective_model_runs
        where objective_id=o.id and objective_version=o.version;
    if found then
        if binding.route is distinct from p_route or binding.input_tokens<>p_input then
            raise exception 'Route conflict' using errcode='23505';
        end if;
        run := binding.run_id;
    else
        run := gen_random_uuid();
    end if;
    result := public.submit_local_ai_run(run,p_workspace,'chat',o.intake->>'instructions',p_output,null);
    if binding.run_id is null then
        insert into private.objective_model_runs(run_id,objective_id,objective_version,workspace_id,actor_id,route,input_tokens)
        values(run,o.id,o.version,p_workspace,actor,p_route,p_input);
    end if;
    return jsonb_build_object('id',run,'state',result->>'state');
end;
$$;
revoke all on function public.dispatch_objective_model(uuid,uuid,integer,jsonb,integer,integer) from public,anon,service_role;
grant execute on function public.dispatch_objective_model(uuid,uuid,integer,jsonb,integer,integer) to authenticated;

create function public.local_objective_route(p_id uuid,p_worker uuid,p_fence bigint)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
    binding private.objective_model_runs%rowtype;
begin
    if auth.role() is distinct from 'service_role' then raise exception 'Forbidden' using errcode='42501'; end if;
    select * into binding from private.objective_model_runs where run_id=p_id;
    if not found then return '{}'::jsonb; end if;
    if not exists (
        select 1 from private.durable_jobs j join private.objective_intakes o
          on o.workspace_id=j.workspace_id and o.actor_id=j.actor_id
        where j.id=p_id and j.worker_id=p_worker and j.fence=p_fence and j.kind='local_chat'
          and j.state='running' and j.cancel_requested_at is null and j.lease_until>clock_timestamp()
          and j.deadline>clock_timestamp() and private.job_actor_allowed(j.workspace_id,j.actor_id)
          and o.id=binding.objective_id and o.version=binding.objective_version
          and o.cancelled_at is null and o.erased_at is null and o.expires_at>clock_timestamp()
    ) then return '{"revoked":true}'::jsonb; end if;
    return jsonb_build_object('route',binding.route,'input_tokens',binding.input_tokens);
end;
$$;
revoke all on function public.local_objective_route(uuid,uuid,bigint) from public,anon,authenticated;
grant execute on function public.local_objective_route(uuid,uuid,bigint) to service_role;
commit;
