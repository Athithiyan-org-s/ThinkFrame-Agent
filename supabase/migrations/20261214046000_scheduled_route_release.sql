-- After scheduled objective receipts, shared routes and tree stop.
-- A recurring local trigger grants no hosted rights. Each occurrence
-- requires a separate exact route submission within the normal consent TTL.
begin;
create function private.workflow_route_evidence(w uuid,a uuid,occurrence uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare payload jsonb; item record; evidence text;
begin
  if not private.job_actor_allowed(w,a) then return null; end if;
  select s.id,s.revision,s.objective_node,j.result->'nodes'->s.objective_node as node_value,
      least(s.expires_at,r.created_at+interval '15 minutes') as expires
    into item from private.workflow_trigger_receipts r
    join private.workflow_schedules s on s.id=r.schedule_id
    join private.durable_jobs j on j.id=r.job_id
    where r.job_id=occurrence and s.actor_id=a and s.workspace_id=w and s.state in ('active','finished')
      and s.objective_node is not null and s.expires_at>clock_timestamp()
      and r.created_at>clock_timestamp()-interval '15 minutes'
      and j.workspace_id=w and j.actor_id=a and j.kind='workflow_run'
      and j.state='succeeded' and j.resource_id=r.job_id and j.cancel_requested_at is null
      and exists(select from jsonb_array_elements(s.plan) n where n->>'id'=s.objective_node
        and n->>'tool' in ('text_stats','sha256','line_diff','media_info'))
    for share of s,r,j;
  if not found or jsonb_typeof(item.node_value) is distinct from 'object'
      or item.node_value->>'skipped'='true' then return null; end if;
  payload:=jsonb_build_object('schedule',item.id,'revision',item.revision,'occurrence',occurrence,
    'node',item.objective_node,'data',item.node_value);
  evidence:=payload::text;
  if length(evidence)>800 then return null; end if;
  return jsonb_build_object('kind','workflow_run','excerpt',evidence,'expires_at',item.expires,
    'digest',encode(sha256(convert_to(evidence,'UTF8')),'hex'));
end $$;
revoke all on function private.workflow_route_evidence(uuid,uuid,uuid) from public,anon,authenticated,service_role;
create or replace function private.route_source(w uuid,a uuid,s uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare current_id uuid:=s; expected text; item jsonb; released jsonb;
  tree private.route_roots%rowtype; parent_id uuid; hops integer:=0;
begin
  if s is null or not private.job_actor_allowed(w,a) then return null; end if;
  select t.* into tree from private.route_legs l join private.route_roots t using(root_id)
    where l.id=s and t.expires_at>clock_timestamp();
  if not found then
    -- Legacy standalone decisions remain usable only as the start of a fresh tree.
    if exists(select from private.route_decisions d where d.id=s and d.source_id is null and not d.grouped)
      and not exists(select from private.route_legs l where l.id=s) then
      return private.route_release(w,a,s);
    end if;
    return private.workflow_route_evidence(w,a,s);
  end if;
  loop
    hops:=hops+1;
    if hops>17 then return null; end if;
    item:=private.route_release(w,a,current_id);
    if item is null and expected is not null and exists(
        select from private.route_decisions d where d.id=tree.root_id and d.source_id=current_id) then
      item:=private.workflow_route_evidence(w,a,current_id);
      if item is null or item->>'digest' is distinct from expected then return null; end if;
      exit;
    end if;
    if item is null or (expected is not null and item->>'digest' is distinct from expected) then return null; end if;
    if current_id=s then released:=item; end if;
    select d.source_id,d.source_digest into parent_id,expected from private.route_decisions d
      where d.id=current_id;
    if not found then return null; end if;
    if not exists(select from private.route_legs l where l.id=current_id and l.root_id=tree.root_id) then
      if parent_id is not null or not exists(select from private.route_decisions
          where id=tree.root_id and source_id=current_id) then return null; end if;
    end if;
    exit when parent_id is null;
    current_id:=parent_id;
  end loop;
  return released||jsonb_build_object('budget',to_jsonb(tree));
end $$;
create or replace function public.intelligence_inventory(p_workspace uuid,p_hosted boolean,p_source uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid();
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor) then
    raise exception 'Forbidden' using errcode='42501'; end if;
  return jsonb_build_object('workspace_id',p_workspace,'actor_id',actor,
    'models',case when p_hosted then private.route_models(p_workspace) else '[]'::jsonb end,
    'source',private.route_source(p_workspace,actor,p_source),
    'local_active',(select count(*) from private.durable_jobs where workspace_id=p_workspace and actor_id=actor
      and kind='local_chat' and state in ('queued','running')),
    'hosted_active',(select count(*) from private.durable_jobs where workspace_id=p_workspace and actor_id=actor
      and kind='gemini_chat' and state in ('queued','running','reconciliation_required')),
    'history',(select coalesce(jsonb_agg(to_jsonb(h)),'[]'::jsonb) from (
      select d.id,d.model,d.source_id,d.decision,q.created_at,q.available_at,q.deadline,q.kind,q.state,q.error_code,l.root_id,l.revision,l.hosted_tokens,l.local_output,to_jsonb(t) as budget
      from private.durable_jobs q join private.route_decisions d on d.id=q.id
      left join private.route_legs l on l.id=d.id left join private.route_roots t on t.root_id=l.root_id
      where q.workspace_id=p_workspace and q.actor_id=actor and (
        exists(select from private.local_ai_runs where id=q.id and expires_at>clock_timestamp())
        or exists(select from private.gemini_chat_runs where id=q.id and expires_at>clock_timestamp()))
      order by q.created_at desc,q.id limit 40) h));
end $$;

alter function public.submit_intelligence_route(uuid,uuid,text,integer,text,jsonb,text,text,uuid,text,text,integer,boolean,integer,integer,integer) set schema private;
revoke all on function private.submit_intelligence_route(uuid,uuid,text,integer,text,jsonb,text,text,uuid,text,text,integer,boolean,integer,integer,integer) from public,anon,authenticated,service_role;
create function public.submit_intelligence_route(p_workspace uuid,p_id uuid,p_prompt text,p_maximum integer,
    p_model text,p_route jsonb,p_binding text,p_evidence text,p_source uuid,p_source_digest text,
    p_decision text,p_seconds integer,p_consent boolean,p_tree_limit integer,p_revision integer,p_hosted_tokens integer,p_delay integer)
returns jsonb language plpgsql security definer set search_path='' as $$
declare result jsonb; j private.durable_jobs%rowtype; due timestamptz; src jsonb;
begin
  if p_delay is null or p_delay not between 0 and 180 or p_seconds-p_delay<30
      or (p_route is null and p_seconds-p_delay<35) then
    raise exception 'Invalid dispatch window' using errcode='22023'; end if;
  result:=private.submit_intelligence_route(p_workspace,p_id,p_prompt,p_maximum,p_model,p_route,
    p_binding,p_evidence,p_source,p_source_digest,p_decision,p_seconds,p_consent,
    p_tree_limit,p_revision,p_hosted_tokens);
  select * into strict j from private.durable_jobs where id=p_id for update;
  due:=j.created_at+make_interval(secs=>p_delay);
  if j.created_at>=transaction_timestamp() then
    if p_source is not null then
      src:=private.workflow_route_evidence(p_workspace,auth.uid(),p_source);
      if src is not null and (src->>'expires_at')::timestamptz<=due+interval '35 seconds' then
        raise exception 'Occurrence expires before dispatch' using errcode='42501'; end if;
    end if;
    if p_delay>0 then
      update private.durable_jobs set available_at=due where id=p_id and state='queued'
        and attempt=0 and deadline>due and cancel_requested_at is null;
      if not found then raise exception 'Invalid dispatch time' using errcode='23505'; end if;
    end if;
    if src is not null or p_delay>0 then
      insert into public.audit_events(actor_user_id,workspace_id,event_type,metadata)
        values(auth.uid(),p_workspace,'route.scheduled',jsonb_build_object('job_id',p_id,
            'source_id',p_source,'after',due,'deadline',j.deadline,'decision',p_decision));
    end if;
  end if;
  return result||jsonb_build_object('available_at',due);
end $$;
revoke all on function public.submit_intelligence_route(uuid,uuid,text,integer,text,jsonb,text,text,uuid,text,text,integer,boolean,integer,integer,integer,integer) from public,anon,authenticated,service_role;
grant execute on function public.submit_intelligence_route(uuid,uuid,text,integer,text,jsonb,text,text,uuid,text,text,integer,boolean,integer,integer,integer,integer) to authenticated;
create or replace function private.halt_workflow_schedule_impl(
    p_workspace uuid,p_id uuid,p_revision integer,p_consent boolean
) returns jsonb language plpgsql security definer set search_path='' as $$
declare
  actor uuid:=auth.uid();
  s private.workflow_schedules%rowtype;
  target uuid;
  requested integer:=0;
  changed boolean;
begin
  if actor is null or p_consent is distinct from true or p_revision is null or p_revision<1
     or private.job_actor_allowed(p_workspace,actor) is not true then
    raise exception 'Forbidden' using errcode='42501';
  end if;
  -- The event, objective, tool and branch dispatchers all take this lock.
  select * into s from private.workflow_schedules
    where id=p_id and workspace_id=p_workspace and actor_id=actor for update;
  if not found then raise exception 'Forbidden' using errcode='42501'; end if;
  changed:=s.state<>'revoked';
  if s.revision<>p_revision and (changed or s.revision<>p_revision::bigint+1) then
    raise exception 'Schedule changed' using errcode='40001';
  end if;
  if changed then
    update private.workflow_schedules set state='revoked',next_at=null,
      revision=revision+1,last_outcome='revoked' where id=s.id returning * into s;
  end if;

  for target in
    with events as (
      select job_id,retained_objective,objective_job,answer_job
      from private.workflow_trigger_receipts where schedule_id=s.id
    ), related as (
      select job_id as id from events
      union all select retained_objective from events where retained_objective=objective_job
      union all select b.retained from events e join private.schedule_branches b
        on b.occurrence=e.job_id and b.retained=b.dispatched
      union all select t.id from events e join private.tool_workflow_runs t
        on t.id=e.answer_job and t.answer_source=e.retained_objective
          and t.workspace_id=p_workspace and t.actor_id=actor
    )
    select j.id from private.durable_jobs j
      where j.id in (select id from related) and j.resource_id=j.id
        and j.actor_id=actor and j.workspace_id=p_workspace
        and j.kind in ('workflow_run','local_chat') and j.state in ('queued','running')
        and j.cancel_requested_at is null order by j.id for update
  loop
    perform private.cancel_durable_job_impl(target,p_workspace);
    requested:=requested+1;
  end loop;
  if changed or requested>0 then
    insert into public.audit_events(actor_user_id,workspace_id,event_type,metadata)
      values(actor,p_workspace,'workflow.schedule.halted',
        jsonb_build_object('schedule_id',s.id,'revision',s.revision,'cancellations',requested));
  end if;
  for target in select t.root_id from private.workflow_trigger_receipts x
    join private.route_decisions d on d.source_id=x.job_id
    join private.route_roots t on t.root_id=d.id
    join private.durable_jobs j on j.id=t.root_id
    where x.schedule_id=s.id and j.actor_id=actor and j.workspace_id=p_workspace
      and t.stopped_at is null and t.expires_at>clock_timestamp() order by t.root_id
  loop
    perform public.stop_route_tree(p_workspace,target,true);
  end loop;
  return private.workflow_schedule_projection(s);
end $$;
commit;
