-- Extend the reviewed mixed local/Gemini graph with bounded sequential chains.
-- Keep the existing fan-out/fan-in path, per-node approvals, route ledger and budgets.
begin;

create or replace function private.reviewable_graph(p_text text) returns jsonb
language plpgsql immutable set search_path='' as $$
declare
  plan jsonb; node jsonb; ids text[]:='{}'; referenced text[]:='{}';
  node_id text; n integer; i integer:=0; cap integer; branch_local integer:=1280;
  deps text[]; leaves text[];
begin
  if p_text is null or octet_length(p_text)>2048 then return null; end if;
  plan:=p_text::jsonb;
  if jsonb_typeof(plan) is distinct from 'object' or plan-array['version','tasks']<>'{}'::jsonb
    or plan->'version' is distinct from '1'::jsonb
    or jsonb_typeof(plan->'tasks') is distinct from 'array' then return null; end if;
  n:=jsonb_array_length(plan->'tasks');
  if n not between 2 and 4 then return null; end if;
  for node in select value from jsonb_array_elements(plan->'tasks') loop
    i:=i+1; node_id:=node->>'id';
    if jsonb_typeof(node) is distinct from 'object'
      or not(node ?& array['id','action','objective','max_output','after'])
      or node-array['id','action','objective','max_output','after']<>'{}'::jsonb
      or jsonb_typeof(node->'id') is distinct from 'string'
      or coalesce(node_id,'') !~ '^[a-z][a-z0-9_]{0,15}$' or node_id=any(ids)
      or jsonb_typeof(node->'objective') is distinct from 'string'
      or octet_length(btrim(node->>'objective')) not between 1 and 400
      or jsonb_typeof(node->'max_output') is distinct from 'number'
      or coalesce(node->>'max_output','') !~ '^[0-9]{1,3}$'
      or jsonb_typeof(node->'after') is distinct from 'array' then return null; end if;
    cap:=(node->>'max_output')::integer;
    if cap<1 then return null; end if;
    select coalesce(array_agg(value),'{}'::text[]) into deps
      from jsonb_array_elements_text(node->'after');
    if cardinality(deps)<>jsonb_array_length(node->'after')
      or cardinality(deps)<>cardinality(array(select distinct unnest(deps)))
      or exists(select from unnest(deps) d where not d=any(ids)) then return null; end if;
    if i<n then
      if node_id='finish' or coalesce(node->>'action','') not in ('local','gemini')
        or cardinality(deps)>1 or cap>160 then return null; end if;
      ids:=array_append(ids,node_id);
      referenced:=referenced||deps;
      if node->>'action'='local' then branch_local:=branch_local+768+cap; end if;
    else
      select coalesce(array_agg(x order by ord),'{}'::text[]) into leaves
        from unnest(ids) with ordinality u(x,ord)
        where not x=any(referenced);
      if node_id<>'finish' or node->>'action' is distinct from 'local' or cap>256
        or deps is distinct from leaves or branch_local+768+cap>5120 then return null; end if;
      -- Preserve the existing sibling fan-in contract for parallel branches.
      -- Sequential chains terminate in one leaf and require no sibling join.
      if cardinality(leaves)>1 and cardinality(referenced)>0 then return null; end if;
    end if;
  end loop;
  return plan;
exception when invalid_text_representation or numeric_value_out_of_range then return null;
end $$;

create or replace function public.review_route_graph(p_workspace uuid,p_root uuid,p_bind boolean default false,p_digest text default null)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  actor uuid:=auth.uid(); t private.route_roots%rowtype; q private.durable_jobs%rowtype;
  src jsonb; plan jsonb; digest text; status text; nodes jsonb:='[]'; node jsonb;
  leg uuid; leg_state text; node_ready boolean; node_state text;
  deps text[]; dep text; dep_leg uuid; dep_src jsonb; dependency_sources jsonb;
  dependencies_ready boolean; first_source uuid; join_released boolean;
begin
  if actor is null or p_bind is null or not private.job_actor_allowed(p_workspace,actor)
    then raise exception 'Forbidden' using errcode='42501'; end if;
  select j.* into q from private.durable_jobs j join private.route_roots r on r.root_id=j.id
    where j.id=p_root and j.workspace_id=p_workspace and j.actor_id=actor and j.kind='local_chat'
      and r.graph_requested;
  if not found then raise exception 'Graph unavailable' using errcode='42501'; end if;
  if p_bind then
    select * into strict t from private.route_roots where root_id=p_root for update;
  else select * into strict t from private.route_roots where root_id=p_root; end if;
  src:=private.route_source(p_workspace,actor,p_root);
  if t.stopped_at is not null or t.expires_at<=clock_timestamp() then status:='closed';
  elsif src is null then status:=case when q.state in ('queued','running') then 'planning' else 'unavailable' end;
  else
    digest:=src->>'digest';
    if t.graph_plan is not null then
      if t.graph_digest is distinct from digest then status:='unavailable';
      else plan:=t.graph_plan; status:='bound'; end if;
    else
      plan:=private.reviewable_graph(q.result->>'text');
      if plan is not null and exists(select 1 from jsonb_array_elements(plan->'tasks') n where n->>'action'='gemini')
        and not exists(select 1 from private.local_ai_runs r where r.id=p_root
          and left(r.prompt,62)=E'THINKFRAME PRIVATE GRAPH PLAN:\nAllowed actions: local, gemini.') then
        plan:=null;
      end if;
      status:=case when plan is null then 'invalid' else 'review' end;
    end if;
  end if;
  if p_bind then
    if status not in ('review','bound') or p_digest is null or p_digest is distinct from digest
      or (status='review' and t.revision<>1)
      then raise exception 'Plan changed or unavailable' using errcode='23505'; end if;
    if status='review' then
      update private.route_roots set graph_plan=plan,graph_digest=digest where root_id=p_root;
      status:='bound';
    end if;
  end if;
  if status in ('review','bound') then
    for node in select value from jsonb_array_elements(plan->'tasks') loop
      select coalesce(array_agg(value),'{}'::text[]) into deps
        from jsonb_array_elements_text(node->'after');
      dependency_sources:='[]'::jsonb;
      dependencies_ready:=true;
      if cardinality(deps)=0 then
        if src is null then dependencies_ready:=false;
        else
          dependency_sources:=jsonb_build_array(jsonb_build_object(
            'id',p_root,'digest',src->>'digest','kind',src->>'kind','excerpt',src->>'excerpt'));
        end if;
      else
        foreach dep in array deps loop
          select l.id into dep_leg from private.route_legs l
            where l.root_id=p_root and l.graph_node=dep;
          if dep_leg is null then
            dependencies_ready:=false;
          else
            dep_src:=private.route_source(p_workspace,actor,dep_leg);
            if dep_src is null then
              dependencies_ready:=false;
            else
              dependency_sources:=dependency_sources||jsonb_build_array(jsonb_build_object(
                'id',dep_leg,'digest',dep_src->>'digest','kind',dep_src->>'kind','excerpt',dep_src->>'excerpt'));
            end if;
          end if;
          dep_leg:=null;
        end loop;
      end if;
      select l.id,j.state into leg,leg_state from private.route_legs l
        left join private.durable_jobs j on j.id=l.id and j.workspace_id=p_workspace and j.actor_id=actor
        where l.root_id=p_root and l.graph_node=node->>'id';
      node_ready:=status='bound' and leg is null and dependencies_ready;
      node_state:=case when leg is null then case when node_ready then 'ready' else 'waiting' end
        when private.route_source(p_workspace,actor,leg) is not null then 'released'
        when leg_state='succeeded' then 'unavailable'
        else coalesce(leg_state,'unavailable') end;
      first_source:=null;
      if jsonb_array_length(dependency_sources)>0 then
        first_source:=(dependency_sources->0->>'id')::uuid;
      end if;
      join_released:=jsonb_array_length(dependency_sources)>1;
      nodes:=nodes||jsonb_build_array(node||jsonb_build_object('job_id',leg,'state',node_state,
        'ready',node_ready,'source_id',first_source,'dependency_sources',dependency_sources,
        'join_released',join_released));
    end loop;
  end if;
  return jsonb_build_object('workspace_id',p_workspace,'actor_id',actor,'id',p_root,
    'state',status,'graph_digest',case when status in ('review','bound') then digest end,'nodes',nodes);
end $$;

commit;
