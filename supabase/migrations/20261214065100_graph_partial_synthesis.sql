-- Final synthesis may proceed with released evidence after terminal branch
-- failures or condition skips; unresolved/running dependencies still block it.
begin;
create or replace function public.review_route_graph(
  p_workspace uuid,p_root uuid,p_bind boolean default false,p_digest text default null
) returns jsonb language plpgsql security definer set search_path='' as $fn$
declare
  actor uuid:=auth.uid();
  t private.route_roots%rowtype;
  q private.durable_jobs%rowtype;
  src jsonb;
  plan jsonb;
  digest text;
  status text;
  nodes jsonb:='[]';
  node jsonb;
  leg uuid;
  leg_state text;
  deps text[];
  dep text;
  dep_leg uuid;
  dep_state text;
  dep_src jsonb;
  sources jsonb;
  skipped jsonb;
  unavailable jsonb;
  node_states jsonb:='{}'::jsonb;
  node_ready boolean;
  final_node boolean;
  node_state text;
  dependencies_ready boolean;
  dependencies_blocked boolean;
  dependencies_skipped boolean;
  condition jsonb;
  condition_source jsonb;
  condition_value text;
  condition_met boolean;
  first_source uuid;
begin
  if actor is null or p_bind is null or not private.job_actor_allowed(p_workspace,actor)
    then raise exception 'Forbidden' using errcode='42501'; end if;
  select j.* into q from private.durable_jobs j join private.route_roots r on r.root_id=j.id
    where j.id=p_root and j.workspace_id=p_workspace and j.actor_id=actor and j.kind='local_chat'
      and r.graph_requested;
  if not found then raise exception 'Graph unavailable' using errcode='42501'; end if;
  if p_bind then
    select * into strict t from private.route_roots where root_id=p_root for update;
  else
    select * into strict t from private.route_roots where root_id=p_root;
  end if;
  src:=private.route_source(p_workspace,actor,p_root);
  if t.stopped_at is not null or t.expires_at<=clock_timestamp() then
    status:='closed';
  elsif src is null then
    status:=case when q.state in ('queued','running') then 'planning' else 'unavailable' end;
  else
    digest:=src->>'digest';
    if t.graph_plan is not null then
      if t.graph_digest is distinct from digest then status:='unavailable';
      else plan:=t.graph_plan; status:='bound'; end if;
    else
      plan:=private.reviewable_graph(q.result->>'text');
      if plan is not null and exists(
        select 1 from jsonb_array_elements(plan->'tasks') n where n->>'action'='gemini'
      ) and not exists(select 1 from private.local_ai_runs r where r.id=p_root
        and left(r.prompt,128) like E'THINKFRAME PRIVATE GRAPH PLAN:\nAllowed actions: local, gemini%') then
        plan:=null;
      end if;
      if plan is not null and exists(
        select 1 from jsonb_array_elements(plan->'tasks') n where n->>'action'='tool'
      ) and not exists(select 1 from private.local_ai_runs r where r.id=p_root
        and left(r.prompt,128) like E'THINKFRAME PRIVATE GRAPH PLAN:\nAllowed actions: %tool%') then
        plan:=null;
      end if;
      if plan is not null and exists(
        select 1 from jsonb_array_elements(plan->'tasks') n where n->>'action'='knowledge'
      ) and not exists(select 1 from private.local_ai_runs r where r.id=p_root
        and left(r.prompt,128) like E'THINKFRAME PRIVATE GRAPH PLAN:\nAllowed actions: %knowledge%') then
        plan:=null;
      end if;
      if plan is not null and exists(
        select 1 from jsonb_array_elements(plan->'tasks') n where n->>'action'='media'
      ) and not exists(select 1 from private.local_ai_runs r where r.id=p_root
        and left(r.prompt,128) like E'THINKFRAME PRIVATE GRAPH PLAN:\nAllowed actions: %media%') then
        plan:=null;
      end if;
      status:=case when plan is null then 'invalid' else 'review' end;
    end if;
  end if;
  if p_bind then
    if status not in ('review','bound') or p_digest is null or p_digest is distinct from digest
      or (status='review' and t.revision<>1) then
      raise exception 'Plan changed or unavailable' using errcode='23505';
    end if;
    if status='review' then
      update private.route_roots set graph_plan=plan,graph_digest=digest where root_id=p_root;
      status:='bound';
    end if;
  end if;

  if status in ('review','bound') then
    for node in select value from jsonb_array_elements(plan->'tasks') loop
      select coalesce(array_agg(value),'{}'::text[]) into deps
        from jsonb_array_elements_text(node->'after');
      sources:='[]'::jsonb;
      skipped:='[]'::jsonb;
      unavailable:='[]'::jsonb;
      dependencies_ready:=true;
      dependencies_blocked:=false;
      dependencies_skipped:=false;

      if cardinality(deps)=0 then
        dep_src:=private.route_source(p_workspace,actor,p_root);
        if dep_src is null then
          dependencies_ready:=false;
        else
          sources:=jsonb_build_array(jsonb_build_object('node','planner','id',p_root,
            'digest',dep_src->>'digest','kind',dep_src->>'kind','excerpt',left(dep_src->>'excerpt',240)));
        end if;
      else
        foreach dep in array deps loop
          dep_state:=node_states->>dep;
          if dep_state='released' then
            select l.id into dep_leg from private.route_legs l
              where l.root_id=p_root and l.graph_node=dep;
            dep_src:=case when dep_leg is null then null
              else private.route_source(p_workspace,actor,dep_leg) end;
            if dep_src is null then
              dependencies_blocked:=true;
            else
              sources:=sources||jsonb_build_array(jsonb_build_object('node',dep,'id',dep_leg,
                'digest',dep_src->>'digest','kind',dep_src->>'kind','excerpt',left(dep_src->>'excerpt',240)));
            end if;
          elsif dep_state='skipped' then
            dependencies_skipped:=true;
            skipped:=skipped||jsonb_build_array(dep);
          elsif dep_state in ('failed','blocked','unavailable','closed') then
            if node->>'id'='finish' then
              unavailable:=unavailable||jsonb_build_array(dep);
            else
              dependencies_blocked:=true;
            end if;
          else
            dependencies_ready:=false;
          end if;
          dep_leg:=null;
        end loop;
      end if;

      condition_met:=true;
      condition:=node->'when';
      if condition is not null then
        select value into condition_source from jsonb_array_elements(sources)
          where value->>'node'=condition->>'node';
        if condition_source is null then
          condition_met:=false;
        elsif condition->>'op'='exists' then
          condition_met:=true;
        else
          condition_value:=case when condition->>'field'='kind'
            then condition_source->>'kind' else condition_source->>'excerpt' end;
          condition_met:=case condition->>'op'
            when 'equals' then condition_value=condition->>'value'
            when 'not_equals' then condition_value is distinct from condition->>'value'
            when 'contains' then position(condition->>'value' in coalesce(condition_value,''))>0
            when 'not_contains' then position(condition->>'value' in coalesce(condition_value,''))=0
            else false end;
        end if;
      end if;

      select l.id,j.state into leg,leg_state from private.route_legs l
        left join private.durable_jobs j on j.id=l.id and j.workspace_id=p_workspace and j.actor_id=actor
        where l.root_id=p_root and l.graph_node=node->>'id';
      final_node:=node->>'id'='finish';
      if leg is not null then
        if private.route_source(p_workspace,actor,leg) is not null then
          node_state:='released';
        elsif leg_state in ('failed','cancelled','reconciliation_required') then
          node_state:=case when leg_state='reconciliation_required' then 'blocked' else 'failed' end;
        elsif leg_state in ('queued','running') then
          node_state:=leg_state;
        else
          node_state:='unavailable';
        end if;
        node_ready:=false;
      elsif dependencies_blocked and not final_node then
        node_state:='blocked';
        node_ready:=false;
      elsif not dependencies_ready then
        node_state:='waiting';
        node_ready:=false;
      elsif not condition_met or (dependencies_skipped and not final_node) then
        node_state:='skipped';
        node_ready:=false;
      elsif final_node and (dependencies_skipped or jsonb_array_length(unavailable)>0)
          and jsonb_array_length(sources)=0 then
        dep_src:=private.route_source(p_workspace,actor,p_root);
        if dep_src is null then
          node_state:='blocked';
          node_ready:=false;
        else
          sources:=jsonb_build_array(jsonb_build_object('node','planner','id',p_root,
            'digest',dep_src->>'digest','kind',dep_src->>'kind','excerpt',left(dep_src->>'excerpt',240)));
          node_state:='ready';
          node_ready:=status='bound';
        end if;
      else
        node_state:='ready';
        node_ready:=status='bound';
      end if;

      first_source:=case when jsonb_array_length(sources)>0
        then (sources->0->>'id')::uuid else null end;
      nodes:=nodes||jsonb_build_array(node||jsonb_build_object(
        'job_id',leg,'state',node_state,'ready',node_ready,'source_id',first_source,
        'dependency_sources',sources,'skipped_dependencies',skipped,
        'unavailable_dependencies',unavailable,
        'join_released',jsonb_array_length(sources)>1));
      node_states:=node_states||jsonb_build_object(node->>'id',node_state);
    end loop;
  end if;
  return jsonb_build_object('workspace_id',p_workspace,'actor_id',actor,'id',p_root,
    'state',status,'graph_digest',case when status in ('review','bound') then digest end,'nodes',nodes);
end
$fn$;

commit;
