-- Extend 49000 and 50000 without replacing the durable queue or route authority.
begin;
alter table private.compute_listeners add column context_profile jsonb, add column profile_at timestamptz;
alter table private.route_decisions add column local_context_profile jsonb;
alter table private.local_ai_runs add column context_binding jsonb
  check(context_binding is null or (jsonb_typeof(context_binding)='object'
    and octet_length(context_binding::text)<=4096));

create function private.valid_loaded_profile(p jsonb,r jsonb,c integer,s integer)
returns boolean language plpgsql immutable set search_path='' as $$
declare field text;
begin
  if jsonb_typeof(p) is distinct from 'object' or octet_length(p::text)>512
    or not(p ?& array['engine','advertised','configured','loaded','effective','slots'])
    or (p-array['engine','advertised','configured','loaded','effective','slots'])<>'{}'::jsonb
    or p->>'engine' is distinct from r->>'engine'
    or coalesce(p->>'engine','') not in ('llama.cpp','transformers') then return false; end if;
  foreach field in array array['advertised','configured','loaded','effective','slots'] loop
    if jsonb_typeof(p->field) is distinct from 'number'
      or coalesce(p->>field,'') !~ '^[0-9]{1,10}$'
      or (p->>field)::numeric>2147483647 then return false; end if;
  end loop;
  return (p->>'advertised')::integer>=128 and (p->>'loaded')::integer>=128
    and (p->>'configured')::integer between 128 and 4096
    and c between 128 and 4096 and c=(p->>'effective')::integer
    and c=least((p->>'advertised')::integer,(p->>'configured')::integer,(p->>'loaded')::integer)
    and (p->>'slots')::integer between 1 and 2 and s between 1 and (p->>'slots')::integer
    and (p->>'engine'<>'transformers' or (p->>'slots')::integer=1);
end $$;
revoke all on function private.valid_loaded_profile(jsonb,jsonb,integer,integer)
  from public,anon,authenticated,service_role;

-- Existing admission owns the resource lock, lease and allocation. Record
-- the observed context and immutable root binding in that same transaction.
create function public.claim_profiled_text_capacity(p_worker uuid,p_lease_seconds integer,
  p_route jsonb,p_workspaces uuid[],p_slots integer,p_context integer,p_profile jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare job jsonb; rid text:=encode(sha256(convert_to(p_route::text,'UTF8')),'hex');
  run_id uuid; d private.route_decisions%rowtype; bound_root uuid; bound_revision integer;
begin
  if private.valid_loaded_profile(p_profile,p_route,p_context,p_slots) is not true
    or p_route->>'device_identity' is null then
    raise exception 'Missing loaded profile' using errcode='22023'; end if;
  if not pg_try_advisory_xact_lock(hashtextextended(p_route->>'device_identity',3901)) then return null; end if;
  job:=public.claim_profiled_text_capacity(p_worker,p_lease_seconds,p_route,p_workspaces,p_slots,p_context);
  update private.compute_listeners set context_profile=p_profile,profile_at=clock_timestamp()
    where identity=rid and route=p_route;
  if job is null then return null; end if;
  run_id:=(job->>'id')::uuid;
  select * into d from private.route_decisions where id=run_id;
  -- An obsolete reviewed route must fail its dispatch guard, never acquire a
  -- replacement context merely because the current worker can claim it.
  if (d.id is null or d.local_context_profile=p_profile)
    and (job->>'attempt')::integer=1 then
    select l.root_id,l.revision into bound_root,bound_revision from private.route_legs l where l.id=run_id;
    update private.local_ai_runs r set context_binding=jsonb_build_object(
      'objective',run_id,'root',coalesce(bound_root,run_id),'route_revision',coalesce(bound_revision,0),
      'decision',d.decision,'route',p_route,'profile',p_profile,'max_output',r.max_output,
      'initial_worker',p_worker,'initial_fence',(job->>'fence')::bigint)
      where r.id=run_id and r.context_binding is null and r.model_route=p_route
        and r.objective_checkpoint_version=0;
  end if;
  return job;
end $$;
revoke all on function public.claim_profiled_text_capacity(uuid,integer,jsonb,uuid[],integer,integer,jsonb)
  from public,anon,authenticated,service_role;
grant execute on function public.claim_profiled_text_capacity(uuid,integer,jsonb,uuid[],integer,integer,jsonb) to service_role;

create or replace function public.compute_availability(p_workspace uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); membership text; rules jsonb;
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor) then
    raise exception 'Forbidden' using errcode='42501'; end if;
  select role::text into strict membership from public.workspace_members where workspace_id=p_workspace
    and user_id=actor and status='active';
  select restrictions into rules from private.job_denials where workspace_id=p_workspace order by revision desc limit 1;
  return jsonb_build_object('workspace_id',p_workspace,'actor_id',actor,
    'denied',coalesce((select jsonb_agg(v->>'kind') from jsonb_array_elements(rules) v
      where v->>'role'=membership),'[]'::jsonb),
    'listeners',coalesce((select jsonb_agg(jsonb_build_object('route',route,'slots',slots,
      'context',case when context_at>clock_timestamp()-interval '45 seconds'
        and profile_at>clock_timestamp()-interval '45 seconds' then context_tokens end,
      'context_profile',case when context_at>clock_timestamp()-interval '45 seconds'
        and profile_at>clock_timestamp()-interval '45 seconds'
        and private.valid_loaded_profile(context_profile,route,context_tokens,slots) then context_profile end,
      'context_state',case when context_profile is null then 'unavailable'
        when profile_at is null or profile_at<=clock_timestamp()-interval '45 seconds'
          or context_at is null or context_at<=clock_timestamp()-interval '45 seconds'
          or seen_at<=clock_timestamp()-interval '45 seconds' then 'stale'
        when private.valid_loaded_profile(context_profile,route,context_tokens,slots) is not true then 'incompatible'
        else 'eligible' end,
      'observed',seen_at,'available',private.compute_free(device,identity,slots))) from (
        select * from private.compute_listeners l where p_workspace=any(l.workspaces)
        and (l.seen_at>clock_timestamp()-interval '45 seconds' or exists(
          select from private.compute_allocations a join private.durable_jobs j on j.id=a.job_id and j.fence=a.fence
          where a.identity=l.identity and j.state='running' and j.lease_until>clock_timestamp()))
        order by seen_at desc limit 64) live),'[]'::jsonb));
end $$;

-- Preserve every earlier review, root budget, peer and scheduling check.
alter function public.submit_intelligence_route(uuid,uuid,text,integer,text,jsonb,text,text,uuid,text,text,integer,boolean,integer,integer,integer,integer,integer,jsonb)
  rename to submit_profile_predecessor;
alter function public.submit_profile_predecessor(uuid,uuid,text,integer,text,jsonb,text,text,uuid,text,text,integer,boolean,integer,integer,integer,integer,integer,jsonb)
  set schema private;
revoke all on function private.submit_profile_predecessor(uuid,uuid,text,integer,text,jsonb,text,text,uuid,text,text,integer,boolean,integer,integer,integer,integer,integer,jsonb)
  from public,anon,authenticated,service_role;
create function public.submit_intelligence_route(p_workspace uuid,p_id uuid,p_prompt text,p_maximum integer,
  p_model text,p_route jsonb,p_binding text,p_evidence text,p_source uuid,p_source_digest text,
  p_decision text,p_seconds integer,p_consent boolean,p_tree_limit integer,p_revision integer,p_hosted_tokens integer,p_delay integer,
  p_context integer default null,p_peers jsonb default '[]',p_context_profile jsonb default null)
returns jsonb language plpgsql security definer set search_path='' as $$
declare result jsonb; previous boolean; saved jsonb; observed jsonb;
begin
  if p_id is null or auth.uid() is null then raise exception 'Forbidden' using errcode='42501'; end if;
  perform pg_advisory_xact_lock(hashtextextended(p_id::text,0));
  select local_context_profile into saved from private.route_decisions where id=p_id;
  previous:=found;
  result:=private.submit_profile_predecessor(p_workspace,p_id,p_prompt,p_maximum,p_model,p_route,p_binding,p_evidence,
    p_source,p_source_digest,p_decision,p_seconds,p_consent,p_tree_limit,p_revision,p_hosted_tokens,p_delay,p_context,p_peers);
  if previous then
    if saved is distinct from p_context_profile then raise exception 'Changed profile' using errcode='23505'; end if;
  elsif p_route is not null then
    select l.context_profile into observed from private.compute_listeners l
      where l.identity=encode(sha256(convert_to(p_route::text,'UTF8')),'hex')
        and l.route=p_route and p_workspace=any(l.workspaces)
        and l.profile_at>clock_timestamp()-interval '45 seconds' and l.context_at>clock_timestamp()-interval '45 seconds'
        and l.seen_at>clock_timestamp()-interval '45 seconds'
        and private.valid_loaded_profile(l.context_profile,p_route,p_context,l.slots)
        and private.compute_free(l.device,l.identity,l.slots) for share;
    if observed is null or p_context_profile is distinct from observed then
      raise exception 'Loaded context changed; review route again' using errcode='23505'; end if;
    update private.route_decisions set local_context_profile=observed where id=p_id;
  elsif p_context_profile is not null then raise exception 'Unexpected local profile' using errcode='22023'; end if;
  return result;
end $$;
revoke all on function public.submit_intelligence_route(uuid,uuid,text,integer,text,jsonb,text,text,uuid,text,text,integer,boolean,integer,integer,integer,integer,integer,jsonb,jsonb)
  from public,anon,authenticated,service_role;
grant execute on function public.submit_intelligence_route(uuid,uuid,text,integer,text,jsonb,text,text,uuid,text,text,integer,boolean,integer,integer,integer,integer,integer,jsonb,jsonb)
  to authenticated;

create function private.local_context_current(p_id uuid,p_worker uuid,p_fence bigint)
returns boolean language plpgsql security definer set search_path='' as $$
declare r private.local_ai_runs%rowtype; d private.route_decisions%rowtype;
begin
  select * into r from private.local_ai_runs where id=p_id;
  if not found or coalesce(r.model_route->>'mode','legacy')='legacy' then return true; end if;
  if r.context_binding is null or r.context_binding->'route' is distinct from r.model_route
    or r.context_binding->>'objective' is distinct from p_id::text
    or r.context_binding->>'max_output' is distinct from r.max_output::text then return false; end if;
  select * into d from private.route_decisions where id=p_id;
  if found and (d.local_context_profile is distinct from r.context_binding->'profile'
    or d.decision is distinct from r.context_binding->>'decision') then return false; end if;
  if exists(select from private.route_legs l where l.id=p_id and
    (l.root_id::text is distinct from r.context_binding->>'root'
      or l.revision::text is distinct from r.context_binding->>'route_revision')) then return false; end if;
  return exists(select from private.durable_jobs j
    join private.compute_allocations a on a.job_id=j.id and a.fence=j.fence
    join private.compute_listeners l on l.identity=a.identity
    where j.id=p_id and j.worker_id=p_worker and j.fence=p_fence
      and j.state='running' and j.lease_until>clock_timestamp() and j.deadline>clock_timestamp()
      and j.cancel_requested_at is null and private.job_actor_allowed(j.workspace_id,j.actor_id)
      and j.workspace_id=any(l.workspaces) and l.route=r.model_route
      and l.context_profile=r.context_binding->'profile'
      and l.profile_at>=a.opened_at-interval '12 seconds'
      and private.valid_loaded_profile(l.context_profile,l.route,l.context_tokens,l.slots));
end $$;
revoke all on function private.local_context_current(uuid,uuid,bigint) from public,anon,authenticated,service_role;
create function public.local_context_binding(p_id uuid,p_worker uuid,p_fence bigint)
returns jsonb language plpgsql security definer set search_path='' as $$
declare b jsonb;
begin
  perform private.read_local_ai_context_impl(p_id,p_worker,p_fence);
  if not private.local_context_current(p_id,p_worker,p_fence) then
    raise exception 'Loaded context changed' using errcode='42501'; end if;
  select context_binding into strict b from private.local_ai_runs where id=p_id;
  if b is null then raise exception 'Context unavailable' using errcode='42501'; end if;
  return b;
end $$;
revoke all on function public.local_context_binding(uuid,uuid,bigint) from public,anon,authenticated,service_role;
grant execute on function public.local_context_binding(uuid,uuid,bigint) to service_role;

alter function public.route_still_current(uuid,uuid,bigint,text) rename to route_still_current_before_profile;
alter function public.route_still_current_before_profile(uuid,uuid,bigint,text) set schema private;
revoke all on function private.route_still_current_before_profile(uuid,uuid,bigint,text) from public,anon,authenticated,service_role;
create function public.route_still_current(p_id uuid,p_worker uuid,p_fence bigint,p_evidence text)
returns boolean language sql security definer set search_path='' as $$
  select private.route_still_current_before_profile(p_id,p_worker,p_fence,p_evidence)
    and private.local_context_current(p_id,p_worker,p_fence)
$$;
revoke all on function public.route_still_current(uuid,uuid,bigint,text) from public,anon,authenticated,service_role;
grant execute on function public.route_still_current(uuid,uuid,bigint,text) to service_role;

-- Specialists must receive the root profile and independently check their
-- listener. Preserve the original task authorization and receipt functions.
alter function private.local_specialist_impl(text,uuid,uuid,bigint,text,uuid,jsonb)
  rename to local_specialist_before_profile;
revoke all on function private.local_specialist_before_profile(text,uuid,uuid,bigint,text,uuid,jsonb)
  from public,anon,authenticated,service_role;
create function private.local_specialist_impl(p_op text,p_worker uuid,p_id uuid,p_fence bigint,
  p_node text,p_claim uuid,p_data jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare result jsonb; t private.local_specialist_tasks%rowtype; profile jsonb;
begin
  if p_op in ('start','authorize','complete') then
    select * into strict t from private.local_specialist_tasks where root=p_id and node=p_node;
    if not private.local_context_current(p_id,t.coordinator,t.fence) then
      raise exception 'Specialist context changed' using errcode='42501'; end if;
  elsif p_op='publish' and not private.local_context_current(p_id,p_worker,p_fence) then
    raise exception 'Objective context changed' using errcode='42501';
  end if;
  result:=private.local_specialist_before_profile(p_op,p_worker,p_id,p_fence,p_node,p_claim,p_data);
  if p_op in ('start','claim') and result ? 'request' then
    select context_binding->'profile' into profile from private.local_ai_runs where id=(result->>'id')::uuid;
    return result||jsonb_build_object('context_profile',profile);
  end if;
  return result;
end $$;
revoke all on function private.local_specialist_impl(text,uuid,uuid,bigint,text,uuid,jsonb)
  from public,anon,authenticated,service_role;
grant execute on function private.local_specialist_impl(text,uuid,uuid,bigint,text,uuid,jsonb) to service_role;
create or replace function public.local_specialist(p_op text,p_worker uuid,p_id uuid default null,p_fence bigint default null,
  p_node text default null,p_claim uuid default null,p_data jsonb default null)
returns jsonb language sql security invoker set search_path='' as $$
  select private.local_specialist_impl(p_op,p_worker,p_id,p_fence,p_node,p_claim,p_data)
$$;
commit;
