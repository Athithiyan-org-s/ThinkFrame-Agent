-- AAI-02/03. Initial identity is the accepted proposal. Evidence always comes from real jobs.
begin;
create function private.bind_intake_graph(w uuid,r uuid,d text,b jsonb)
returns void language plpgsql security definer set search_path='' as $body$
declare
  g jsonb:=private.reviewable_graph((b#>'{plan,route_graph}')::text);
  items jsonb:=b#>'{intake,deliverables}';
  n jsonb; k integer:=0; item jsonb; deps jsonb;
begin
  if b#>>'{plan,strategy}'='direct' or jsonb_typeof(items) is distinct from 'array'
    or g is null or g is distinct from b#>'{plan,route_graph}' or jsonb_array_length(items) not between 2 and 5
    or jsonb_array_length(g->'tasks')<>jsonb_array_length(items)
    or not private.workspace_feature_allowed(w,'agents') then
    raise exception 'Invalid reviewed operation graph' using errcode='42501';
  end if;
  for n in select value from jsonb_array_elements(g->'tasks') loop
    k:=k+1;
    if n->>'id'='finish' then exit; end if;
    item:=items->k;
    select coalesce(jsonb_agg('work_'||(a.ordinality-1)::text order by dep.ordinality),'[]'::jsonb)
      into deps from jsonb_array_elements_text(item->'after') with ordinality dep
      join jsonb_array_elements(items) with ordinality a on a.value->>'id'=dep.value and a.ordinality>1;
    if n->>'id' is distinct from 'work_'||k::text or n->'after' is distinct from deps
      or n->>'objective' is distinct from (item->>'outcome')||E'\n'||(item->>'completion')
      or n->>'action' not in ('local','knowledge')
      or (n->>'action'='knowledge' and (not private.workspace_feature_allowed(w,'knowledge')
        or (n->>'input')::jsonb->>'query' is distinct from
          substring(btrim(item->>'outcome') from '(?i)^search (?:workspace )?knowledge for (.+)$'))) then
      raise exception 'Operation coverage changed' using errcode='23505';
    end if;
  end loop;
  update private.route_roots set graph_requested=true,graph_digest=d,graph_plan=g,
    expires_at=least(expires_at,(b->>'expires_at')::timestamptz)
    where root_id=r and revision=1 and graph_plan is null and stopped_at is null;
  if not found then raise exception 'Graph already admitted' using errcode='23505'; end if;
  perform private.record_graph_audit_event(w,auth.uid(),'graph.plan_bound',
    jsonb_build_object('root_id',r,'graph_digest',d,'graph_revision',1,'node_count',k));
end
$body$;
revoke all on function private.bind_intake_graph(uuid,uuid,text,jsonb) from public,anon,authenticated,service_role;

create function private.intake_graph_current(w uuid,a uuid,r uuid,d text) returns boolean
language plpgsql security definer set search_path='' as $body$
declare sources jsonb; prompt text; expected text;
begin
  select i.intake->'sources',l.prompt,p.plan->>'context_digest' into sources,prompt,expected
    from private.objective_intakes i join private.objective_plan_revisions p
      on p.objective_id=i.id and p.proposal_id=i.admitted_proposal and p.intake_version=i.version
    join private.local_ai_runs l on l.id=i.id
    where i.id=r and i.workspace_id=w and i.actor_id=a and i.cancelled_at is null and i.erased_at is null
      and i.expires_at>clock_timestamp() and p.decision='accepted' and p.digest=d
      and jsonb_typeof(p.plan->'route_graph')='object';
  if not found or not private.job_actor_allowed(w,a) then return false; end if;
  if sources='[]'::jsonb then return true; end if;
  return (private.objective_local_knowledge(w,a,sources,prompt)->>'digest') is not distinct from expected;
end
$body$;
revoke all on function private.intake_graph_current(uuid,uuid,uuid,text) from public,anon,authenticated,service_role;
create or replace function private.bind_reviewed_local_team() returns trigger
language plpgsql security definer set search_path='' as $body$
declare proposal jsonb; workspace uuid;
begin
  select p.plan,i.workspace_id into proposal,workspace from private.objective_intakes i
   join private.objective_plan_revisions p on p.objective_id=i.id and p.proposal_id=i.admitted_proposal
   where i.id=new.id;
  if proposal is not null and jsonb_typeof(proposal->'route_graph') is distinct from 'object' and proposal->>'strategy' is distinct from 'direct' then
    if not private.workspace_feature_allowed(workspace,'agents')
      or jsonb_typeof(proposal->'local_policy') is distinct from 'object'
      or jsonb_typeof(proposal->'local_graph'->'tasks') is distinct from 'array' then
      raise exception 'Reviewed team is unavailable' using errcode='42501';
    end if;
    if jsonb_array_length(proposal->'local_graph'->'tasks') not between 2 and 3 then
      raise exception 'Invalid reviewed team size' using errcode='22023';
    end if;
    new.agent_policy:=proposal->'local_policy';
  end if;
  return new;
end
$body$;
revoke all on function private.bind_reviewed_local_team() from public,anon,authenticated,service_role;

create or replace function private.bind_intake_prompt_budget() returns trigger
language plpgsql security definer set search_path='' as $body$
declare
  intake private.objective_intakes%rowtype;
  job private.durable_jobs%rowtype;
  contract jsonb;
  input_limit_value integer;
  output_limit_value integer;
  required_output integer;
  expected jsonb; graph jsonb;
begin
  select * into intake from private.objective_intakes where id=new.id and admitted_proposal is not null;
  if not found then return new; end if;
  select * into job from private.durable_jobs where id=new.id;
  if not found or job.kind is distinct from 'local_chat'
    or (job.workspace_id,job.actor_id) is distinct from (intake.workspace_id,intake.actor_id)
    or intake.intake is null then
    raise exception 'Intake and durable job identity changed' using errcode='42501';
  end if;
  contract:=intake.intake;
  select plan->'route_graph' into graph from private.objective_plan_revisions
    where objective_id=new.id and proposal_id=intake.admitted_proposal;
  if coalesce(contract->'models','[]'::jsonb)<>'[]'::jsonb
    and not ((contract->'models') ? (new.model_route->>'alias')) then
    raise exception 'Deployment is excluded by the objective' using errcode='42501';
  end if;
  if contract#>>'{ceilings,cpu_millis}' is not null or contract#>>'{ceilings,gpu_millis}' is not null
    or contract#>>'{ceilings,artifact_bytes}' is not null then
    raise exception 'Physical and storage ceilings require separate reviewed admission' using errcode='42501';
  end if;
  if coalesce(contract->'deliverables','[]'::jsonb)='[]'::jsonb
    and coalesce(contract->'constraints','[]'::jsonb)='[]'::jsonb
    and coalesce(contract->'exclusions','[]'::jsonb)='[]'::jsonb and intake.answers='{}'::jsonb then
    if new.prompt is distinct from contract->>'instructions' then
      raise exception 'Original objective changed' using errcode='23505';
    end if;
  else
    expected:=jsonb_build_object('objective',contract->>'instructions','deliverables',contract->'deliverables',
      'constraints',contract->'constraints','exclusions',contract->'exclusions','clarification',intake.answers);
    if jsonb_typeof(graph)='object' then
      expected:=expected||jsonb_build_object('assignment','Complete only the first deliverable. Preserve its evidence for downstream tasks.');
    end if;
    if new.prompt::jsonb is distinct from expected then
      raise exception 'Objective requirements or clarification changed' using errcode='23505';
    end if;
  end if;
  input_limit_value:=coalesce((contract#>>'{ceilings,local_input_tokens}')::integer,65536);
  required_output:=new.max_output+coalesce((new.agent_policy->>'support_tokens')::integer,0);
  if jsonb_typeof(graph)='object' then
    required_output:=required_output+(select sum((n->>'max_output')::integer) from jsonb_array_elements(graph->'tasks') n);
  end if;
  output_limit_value:=coalesce((contract#>>'{ceilings,local_output_tokens}')::integer,required_output);
  if required_output>output_limit_value then
    raise exception 'Local team exceeds the declared output ceiling' using errcode='23505';
  end if;

  insert into private.local_prompt_budgets(root_id,workspace_id,actor_id,input_limit,output_limit)
    values(new.id,job.workspace_id,job.actor_id,input_limit_value,output_limit_value)
    on conflict(root_id) do nothing;
  if not exists(select 1 from private.local_prompt_budgets b where b.root_id=new.id
    and (b.workspace_id,b.actor_id,b.input_limit,b.output_limit) is not distinct from
        (job.workspace_id,job.actor_id,input_limit_value,output_limit_value)) then
    raise exception 'Existing root budget cannot be replaced' using errcode='23505';
  end if;
  return new;
end
$body$;
revoke all on function private.bind_intake_prompt_budget() from public,anon,authenticated,service_role;
create or replace function public.read_objective_launch(p_workspace uuid,p_id uuid,p_proposal uuid,p_digest text)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare actor uuid:=auth.uid(); intake private.objective_intakes%rowtype; proposal private.objective_plan_revisions%rowtype;
begin
  if actor is null or private.job_actor_allowed(p_workspace,actor) is not true then
    raise exception 'Objective scope unavailable' using errcode='42501';
  end if;
  select * into intake from private.objective_intakes where id=p_id and workspace_id=p_workspace and actor_id=actor;
  if not found or intake.erased_at is not null or intake.cancelled_at is not null
    or intake.expires_at<=clock_timestamp() or (intake.admitted_proposal is not null
      and intake.admitted_proposal is distinct from p_proposal) then
    raise exception 'Current objective launch unavailable' using errcode='42501';
  end if;
  select * into proposal from private.objective_plan_revisions where objective_id=p_id
    order by revision desc limit 1;
  if not found or proposal.proposal_id is distinct from p_proposal or proposal.digest is distinct from p_digest
    or proposal.intake_version<>intake.version or proposal.decision is distinct from 'accepted'
    or proposal.plan->'blockers' is distinct from '[]'::jsonb
    or (proposal.plan->>'strategy' is distinct from 'direct' and (
      (jsonb_typeof(proposal.plan->'local_graph'->'tasks') is distinct from 'array'
        and jsonb_typeof(proposal.plan->'route_graph') is distinct from 'object')
      or not private.workspace_feature_allowed(p_workspace,'agents')))
    
    or (intake.intake->'sources' is distinct from '[]'::jsonb and (
      coalesce(proposal.plan->>'context_digest','') !~ '^[a-f0-9]{64}$'
      or not private.workspace_feature_allowed(p_workspace,'knowledge')))
    or not (intake.answers ?& intake.clarification_ids) then
    raise exception 'Exact accepted local proposal required' using errcode='23505';
  end if;
  return jsonb_build_object('id',p_id,'actor_id',actor,'workspace_id',p_workspace,
    'proposal_id',proposal.proposal_id,'digest',proposal.digest,'plan',proposal.plan,'intake',intake.intake,
    'answers',intake.answers,'intake_version',intake.version,'expires_at',intake.expires_at,'admitted',intake.admitted_proposal is not null,
    'job',(select jsonb_build_object('id',j.id,'state',j.state,'deadline',j.deadline,'decision',d.decision)
      from private.durable_jobs j join private.route_decisions d on d.id=j.id
      where intake.admitted_proposal is not null and j.id=p_id));
end
$body$;

create or replace function public.launch_objective_intake(p_workspace uuid,p_id uuid,p_proposal uuid,p_digest text,
    p_prompt text,p_maximum integer,p_model text,p_route jsonb,p_context integer,p_context_profile jsonb,
    p_decision text,p_seconds integer,p_consent boolean)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare current_plan jsonb; result jsonb; knowledge jsonb;
begin
  if p_id is null or p_consent is distinct from true or p_decision is null or p_decision !~ '^[a-f0-9]{64}$'
    or p_seconds is null or p_seconds not between 30 and 300 or p_context_profile is null then
    raise exception 'Confirm the exact local execution route' using errcode='42501';
  end if;
  perform pg_advisory_xact_lock(hashtextextended(p_id::text,0));
  perform 1 from private.objective_intakes where id=p_id and workspace_id=p_workspace and actor_id=auth.uid() for update;
  current_plan:=public.read_objective_launch(p_workspace,p_id,p_proposal,p_digest);
  if p_prompt is null or encode(extensions.digest(convert_to(p_prompt,'UTF8'),'sha256'),'hex')
      is distinct from current_plan->'plan'->>'prompt_digest'
    or (current_plan->>'expires_at')::timestamptz < clock_timestamp()+make_interval(secs=>p_seconds)
    or not exists (select 1 from jsonb_array_elements(current_plan->'plan'->'routes') candidate
       where candidate->>'state'='eligible' and candidate->>'model'=p_model
         and candidate->'deployment'=p_route and candidate->'output_ceiling'=to_jsonb(p_maximum)) then
    raise exception 'Approved input, deployment or deadline changed' using errcode='23505';
  end if;
  if current_plan->'admitted'='true'::jsonb then
    select jsonb_build_object('id',j.id,'workspace_id',j.workspace_id,'actor_id',j.actor_id,
        'kind',j.kind,'state',j.state,'deadline',j.deadline,'decision',d.decision) into result
      from private.durable_jobs j join private.route_decisions d on d.id=j.id
      where j.id=p_id and d.decision=p_decision;
    if not found then raise exception 'Objective already admitted' using errcode='23505'; end if;
    return result||jsonb_build_object('proposal_id',p_proposal,'reused',true);
  end if;
  if current_plan->'intake'->'sources' is distinct from '[]'::jsonb then
    knowledge:=private.objective_local_knowledge(p_workspace,auth.uid(),current_plan->'intake'->'sources',p_prompt);
    if knowledge->>'digest' is distinct from current_plan->'plan'->>'context_digest' then
      raise exception 'The reviewed knowledge input changed' using errcode='23505';
    end if;
  end if;
  if exists(select 1 from private.durable_jobs where id=p_id) then
    raise exception 'Objective identity already used' using errcode='23505';
  end if;
  update private.objective_intakes set admitted_proposal=p_proposal where id=p_id and admitted_proposal is null;
  result:=public.submit_intelligence_route(p_workspace,p_id,p_prompt,p_maximum,p_model,p_route,
    null,null,null,null,p_decision,p_seconds,true,4001280,0,0,0,p_context,'[]'::jsonb,p_context_profile);
  update private.local_ai_runs set agent_policy='{"roles":[],"support_tokens":0,"parallelism":1}'::jsonb, knowledge_refs=knowledge->'references'
    where id=p_id and objective_checkpoint_version=0;
  if not found then raise exception 'Direct objective policy could not be bound' using errcode='40001'; end if;
  if jsonb_typeof(current_plan#>'{plan,route_graph}')='object' then
    perform private.bind_intake_graph(p_workspace,p_id,p_digest,current_plan);
  end if;
  return result||jsonb_build_object('proposal_id',p_proposal,'reused',false);
end
$body$;
create or replace function public.read_local_ai_context(p_id uuid,p_worker uuid,p_fence bigint) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare context jsonb; proposal jsonb; has_sources boolean; bound boolean;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode='42501';
  end if;
  context:=private.read_local_context_before_intake_team(p_id,p_worker,p_fence);
  select p.plan,i.intake->'sources' is distinct from '[]'::jsonb into proposal,has_sources from private.objective_intakes i
   join private.objective_plan_revisions p on p.objective_id=i.id and p.proposal_id=i.admitted_proposal
   where i.id=p_id and i.workspace_id=(context->>'workspace_id')::uuid and i.actor_id=(context->>'actor_id')::uuid;
  bound:=found;
  if bound and has_sources and not private.workspace_feature_allowed((context->>'workspace_id')::uuid,'knowledge') then
    raise exception 'Objective knowledge authority changed' using errcode='42501';
  end if;
  if bound and jsonb_typeof(proposal->'route_graph') is distinct from 'object' and (proposal is null or proposal->>'strategy' is distinct from 'direct') then
    if not private.workspace_feature_allowed((context->>'workspace_id')::uuid,'agents')
      or jsonb_typeof(proposal->'local_graph') is distinct from 'object'
      or proposal->'local_policy' is distinct from context->'policy' then
      raise exception 'Reviewed team authority changed' using errcode='42501';
    end if;
    context:=context||jsonb_build_object('reviewed_plan',proposal->'local_graph');
  end if;
  return context;
end
$body$;

create or replace function private.review_route_graph_before_dispatch_guards(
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
  final_id text:='finish';
  node_state text;
  dependencies_ready boolean;
  dependencies_blocked boolean;
  dependencies_skipped boolean;
  condition jsonb;
  condition_source jsonb;
  condition_value text;
  condition_met boolean;
  first_source uuid;
  erased_attempt jsonb;
  history_gap boolean;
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
  elsif exists(select 1 from private.objective_intakes where id=p_root and admitted_proposal is not null) then
    if private.intake_graph_current(p_workspace,actor,p_root,t.graph_planner_digest) then
      plan:=t.graph_plan; digest:=t.graph_digest; status:='bound';
    else status:='unavailable'; end if;
  elsif src is null then
    status:=case when q.state in ('queued','running') then 'planning' else 'unavailable' end;
  else
    digest:=src->>'digest';
    if t.graph_plan is not null then
      if t.graph_planner_digest is distinct from digest then status:='unavailable';
      else plan:=t.graph_plan; digest:=t.graph_digest; status:='bound'; end if;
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
    final_id:=private.graph_final_node_id(plan);
    history_gap:=t.revision<>(select count(*) from (
      select l.id from private.route_legs l where l.root_id=p_root and l.revision>0
      union select (erased->>'id')::uuid from jsonb_array_elements(t.graph_attempt_tombstones) erased
    ) known_attempts);
    for node in select value from jsonb_array_elements(plan->'tasks') loop
      select coalesce(array_agg(value),'{}'::text[]) into deps
        from jsonb_array_elements_text(node->'after');
      sources:='[]'::jsonb;
      skipped:='[]'::jsonb;
      unavailable:='[]'::jsonb;
      dependencies_ready:=true;
      dependencies_blocked:=false;
      dependencies_skipped:=false;
      final_node:=(node->>'id'=final_id);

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
          elsif dep_state in ('failed','blocked','unavailable','closed','cancelled') then
            if final_node then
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
      select value into erased_attempt from jsonb_array_elements(t.graph_attempt_tombstones)
        where value->>'node'=node->>'id'
        order by (value->>'revision')::integer desc nulls last,value->>'id' limit 1;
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
      elsif private.graph_node_cancelled(p_root,node->>'id') then
        node_state:='cancelled';
        node_ready:=false;
      elsif erased_attempt is not null then
        node_state:='unavailable';
        node_ready:=false;
      elsif history_gap then
        node_state:='blocked';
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
        'attempt_erased',leg is null and erased_attempt is not null,
        'erased_attempt_state',case when leg is null then erased_attempt->>'state' end,
        'dependency_sources',sources,'skipped_dependencies',skipped,
        'unavailable_dependencies',unavailable,
        'join_released',jsonb_array_length(sources)>1));
      node_states:=node_states||jsonb_build_object(node->>'id',node_state);
    end loop;
  end if;
  return jsonb_build_object('workspace_id',p_workspace,'actor_id',actor,'id',p_root,
    'state',status,'graph_digest',case when status in ('review','bound') then digest end,
    'final_node_id',case when status in ('review','bound') then final_id end,'nodes',nodes);
end
$fn$;
revoke all on function private.review_route_graph_before_dispatch_guards(uuid,uuid,boolean,text)
  from public,anon,authenticated,service_role;

commit;
