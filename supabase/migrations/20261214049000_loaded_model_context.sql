-- After compute_capacity, scheduled_route_release and reviewed_turns.
begin;
alter table private.compute_listeners
  add column context_tokens integer check (context_tokens between 128 and 4096),
  add column context_at timestamptz;
alter table private.route_decisions
  add column local_context integer check(local_context between 128 and 4096);

create function public.claim_profiled_text_capacity(p_worker uuid,p_lease_seconds integer,
    p_route jsonb,p_workspaces uuid[],p_slots integer,p_context integer)
returns jsonb language plpgsql security definer set search_path='' as $$
declare job jsonb; route_id text:=encode(sha256(convert_to(p_route::text,'UTF8')),'hex');
begin
  if p_context is null or p_context not between 128 and 4096 or p_route->>'device_identity' is null then
    raise exception 'Missing context' using errcode='22023'; end if;
  if not pg_try_advisory_xact_lock(hashtextextended(p_route->>'device_identity',3901)) then return null; end if;
  job:=public.claim_text_capacity(p_worker,p_lease_seconds,p_route,p_workspaces,p_slots);
  update private.compute_listeners set context_tokens=p_context,context_at=clock_timestamp()
    where identity=route_id and route=p_route and (context_tokens is distinct from p_context
      or context_at is null or context_at<clock_timestamp()-interval '10 seconds');
  return job;
end $$;
revoke all on function public.claim_profiled_text_capacity(uuid,integer,jsonb,uuid[],integer,integer)
 from public,anon,authenticated,service_role;
grant execute on function public.claim_profiled_text_capacity(uuid,integer,jsonb,uuid[],integer,integer) to service_role;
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
      'context',case when context_at>clock_timestamp()-interval '45 seconds' then context_tokens end,
      'observed',seen_at,'available',private.compute_free(device,identity,slots))) from (
        select * from private.compute_listeners l where p_workspace=any(l.workspaces)
        and (l.seen_at>clock_timestamp()-interval '45 seconds' or exists(
          select from private.compute_allocations a join private.durable_jobs j on j.id=a.job_id and j.fence=a.fence
          where a.identity=l.identity and j.state='running' and j.lease_until>clock_timestamp()))
        order by seen_at desc limit 64) live),'[]'::jsonb));
end $$;
alter function public.submit_intelligence_route(uuid,uuid,text,integer,text,jsonb,text,text,uuid,text,text,integer,boolean,integer,integer,integer,integer) rename to submit_scheduled_route;
alter function public.submit_scheduled_route(uuid,uuid,text,integer,text,jsonb,text,text,uuid,text,text,integer,boolean,integer,integer,integer,integer) set schema private;
revoke all on function private.submit_scheduled_route(uuid,uuid,text,integer,text,jsonb,text,text,uuid,text,text,integer,boolean,integer,integer,integer,integer) from public,anon,authenticated,service_role;
create function public.submit_intelligence_route(p_workspace uuid,p_id uuid,p_prompt text,p_maximum integer,
    p_model text,p_route jsonb,p_binding text,p_evidence text,p_source uuid,p_source_digest text,
    p_decision text,p_seconds integer,p_consent boolean,p_tree_limit integer,p_revision integer,p_hosted_tokens integer,p_delay integer,p_context integer default null)
returns jsonb language plpgsql security definer set search_path='' as $$
declare result jsonb; observed integer; existing integer;
begin
  result:=private.submit_scheduled_route(p_workspace,p_id,p_prompt,p_maximum,p_model,p_route,
    p_binding,p_evidence,p_source,p_source_digest,p_decision,p_seconds,p_consent,p_tree_limit,
    p_revision,p_hosted_tokens,p_delay);
  if p_route is not null then
    select local_context into strict existing from private.route_decisions where id=p_id for update;
    if existing is not null then
      if p_context is not null and existing<>p_context then
        raise exception 'Changed context' using errcode='23505'; end if;
      return result;
    end if;
    select l.context_tokens into observed from private.compute_listeners l
      where l.identity=encode(sha256(convert_to(p_route::text,'UTF8')),'hex')
        and l.route=p_route and p_workspace=any(l.workspaces)
        and l.context_at>clock_timestamp()-interval '45 seconds'
        and l.seen_at>clock_timestamp()-interval '45 seconds'
        and private.compute_free(l.device,l.identity,l.slots) for share;
    if observed is null or (p_context is not null and observed<>p_context)
        or octet_length(p_prompt)+p_maximum+96>observed then
      raise exception 'Model no longer available for this context' using errcode='23505'; end if;
    update private.route_decisions set local_context=observed where id=p_id;
  elsif p_context is not null then
    raise exception 'Unexpected local context' using errcode='22023';
  end if;
  return result;
end $$;
revoke all on function public.submit_intelligence_route(uuid,uuid,text,integer,text,jsonb,text,text,uuid,text,text,integer,boolean,integer,integer,integer,integer,integer) from public,anon,authenticated,service_role;
grant execute on function public.submit_intelligence_route(uuid,uuid,text,integer,text,jsonb,text,text,uuid,text,text,integer,boolean,integer,integer,integer,integer,integer) to authenticated;
create or replace function public.route_still_current(p_id uuid,p_worker uuid,p_fence bigint,p_evidence text)
returns boolean language plpgsql security definer set search_path='' as $$
declare j private.durable_jobs%rowtype; d private.route_decisions%rowtype;
begin
  select * into j from private.durable_jobs where id=p_id and worker_id=p_worker and fence=p_fence
    and state='running' and lease_until>clock_timestamp() and deadline>clock_timestamp()
    and cancel_requested_at is null and private.job_actor_allowed(workspace_id,actor_id) for share;
  if not found then return false; end if;
  if exists(select from private.reviewed_turns where id=p_id and evidence is distinct from p_evidence)
     or not private.turn_still_current(p_id) then return false; end if;
  select * into d from private.route_decisions where id=p_id;
  if not found then return true; end if;
  if d.source_id is not null and private.route_source(j.workspace_id,j.actor_id,d.source_id)->>'digest'
      is distinct from d.source_digest then return false; end if;
  if j.kind='local_chat' then
    return d.local_context is null or exists(
      select from private.compute_allocations a join private.compute_listeners l on l.identity=a.identity
      join private.local_ai_runs r on r.id=a.job_id and r.model_route=l.route
      where a.job_id=j.id and a.fence=j.fence and j.workspace_id=any(l.workspaces)
        and l.context_tokens=d.local_context and l.context_at>=a.opened_at-interval '12 seconds');
  end if;
  return d.evidence is not distinct from p_evidence and exists(
    select from private.ai_gemini_owner_connections c where c.user_id=j.actor_id and c.workspace_id=j.workspace_id
      and c.model_id=d.model and private.route_binding(c.account_id,c.credential_id,c.revision,c.model_id)=d.binding);
end $$;
commit;
