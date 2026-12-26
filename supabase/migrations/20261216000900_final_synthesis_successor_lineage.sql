-- Allow an immutable successor for a settled failed or cancelled terminal
-- synthesis node without mutating attempted definitions, reopening released
-- final work, or bypassing exact tokenizer review and authorization.
begin;

create function private.graph_final_node_id(p_plan jsonb)
returns text language sql immutable strict set search_path='' as $body$
  select case
    when jsonb_typeof(p_plan)='object' and jsonb_typeof(p_plan->'tasks')='array'
      and jsonb_array_length(p_plan->'tasks')>=2
    then coalesce(p_plan->'tasks'->(jsonb_array_length(p_plan->'tasks')-1)->>'id','finish')
    else 'finish'
  end
$body$;
revoke all on function private.graph_final_node_id(jsonb) from public,anon,authenticated,service_role;

create function private.graph_historical_final_node_ids(p_revisions jsonb)
returns text[] language sql immutable set search_path='' as $body$
  select array_append(coalesce((
    select array_agg(distinct private.graph_final_node_id(h->'plan'))
    from jsonb_array_elements(coalesce(p_revisions,'[]'::jsonb)) h
    where jsonb_typeof(h->'plan')='object'
  ),'{}'::text[]),'finish')
$body$;
revoke all on function private.graph_historical_final_node_ids(jsonb) from public,anon,authenticated,service_role;

create function private.reviewable_graph_revision(
  p_plan jsonb,p_prior_plan jsonb,p_replacements jsonb,p_revisions jsonb
) returns jsonb language plpgsql immutable set search_path='' as $fn$
declare
  node jsonb; ids text[]:='{}'; referenced text[]:='{}';
  expected_sinks text[]; node_id text; deps text[];
  condition jsonb; tool_name text; input_text text;
  n integer; i integer:=0; cap integer; local_reserved integer:=0;
  prior_final_id text:=private.graph_final_node_id(p_prior_plan);
  historical_finals text[]:=private.graph_historical_final_node_ids(p_revisions);
begin
  if p_plan is null or octet_length(p_plan::text)>16384 or jsonb_typeof(p_plan) is distinct from 'object'
    or p_plan-array['version','tasks']<>'{}'::jsonb
    or p_plan->'version' is distinct from '1'::jsonb
    or jsonb_typeof(p_plan->'tasks') is distinct from 'array' then return null; end if;
  n:=jsonb_array_length(p_plan->'tasks');
  if n not between 2 and 15 then return null; end if;

  for node in select value from jsonb_array_elements(p_plan->'tasks') loop
    i:=i+1;
    node_id:=node->>'id';
    if jsonb_typeof(node) is distinct from 'object'
      or not(node ?& array['id','action','objective','max_output','after'])
      or node-array['id','action','objective','max_output','after','when','tool','input','family','prompt','seed']<>'{}'::jsonb
      or jsonb_typeof(node->'id') is distinct from 'string'
      or coalesce(node_id,'') !~ '^[a-z][a-z0-9_-]{0,15}$' or node_id=any(ids)
      or jsonb_typeof(node->'objective') is distinct from 'string'
      or octet_length(btrim(node->>'objective')) not between 1 and 240
      or jsonb_typeof(node->'max_output') is distinct from 'number'
      or coalesce(node->>'max_output','') !~ '^[0-9]{1,3}$'
      or jsonb_typeof(node->'after') is distinct from 'array'
      or jsonb_array_length(node->'after')>14 then return null; end if;

    cap:=(node->>'max_output')::integer;
    select coalesce(array_agg(value),'{}'::text[]) into deps
      from jsonb_array_elements_text(node->'after');
    if cardinality(deps)<>jsonb_array_length(node->'after')
      or cardinality(deps)<>cardinality(array(select distinct unnest(deps)))
      or exists(select from unnest(deps) d where not d=any(ids)) then return null; end if;

    if node ? 'when' then
      condition:=node->'when';
      if i=n or jsonb_typeof(condition) is distinct from 'object'
        or not(condition ?& array['node','field','op'])
        or condition-array['node','field','op','value']<>'{}'::jsonb
        or jsonb_typeof(condition->'node') is distinct from 'string'
        or not (condition->>'node'=any(deps))
        or coalesce(condition->>'field','') not in ('kind','text')
        or coalesce(condition->>'op','') not in
          ('exists','equals','not_equals','contains','not_contains')
        or (condition->>'op'='exists' and condition ? 'value')
        or (condition->>'op'<>'exists' and (
          jsonb_typeof(condition->'value') is distinct from 'string'
          or octet_length(condition->>'value')>256)) then return null; end if;
    end if;

    if i<n then
      if node_id='finish' or node_id=prior_final_id or node_id=any(historical_finals) then return null; end if;
      case node->>'action'
        when 'local' then
          if cap not between 1 and 160 or node ? 'tool' or node ? 'input' then return null; end if;
          local_reserved:=local_reserved+768+cap;
        when 'gemini' then
          if cap not between 1 and 160 or node ? 'tool' or node ? 'input' then return null; end if;
        when 'tool' then
          tool_name:=node->>'tool'; input_text:=node->>'input';
          if cap<>0 or tool_name not in ('text_stats','sha256','json_keys','line_diff','media_info')
            or jsonb_typeof(node->'tool') is distinct from 'string'
            or jsonb_typeof(node->'input') is distinct from 'string'
            or octet_length(input_text)>8192 then return null; end if;
          if tool_name='media_info' and (
            input_text !~ '^[0-9a-f]+$' or length(input_text) not between 16 and 8192
            or length(input_text)%2<>0) then return null; end if;
        when 'knowledge' then
          tool_name:=node->>'tool'; input_text:=node->>'input';
          if cap<>0 or tool_name is distinct from 'knowledge_search'
            or jsonb_typeof(node->'input') is distinct from 'string'
            or octet_length(input_text)>512 or node ? 'family' or node ? 'prompt' or node ? 'seed' then return null; end if;
          begin
            condition:=input_text::jsonb;
          exception when invalid_text_representation then return null;
          end;
          if jsonb_typeof(condition) is distinct from 'object'
            or not(condition ? 'query') or condition-'query'<>'{}'::jsonb
            or jsonb_typeof(condition->'query') is distinct from 'string'
            or length(btrim(condition->>'query')) not between 1 and 256 then return null; end if;
        when 'media' then
          if cap<>0 or node ? 'tool' or node ? 'input'
            or jsonb_typeof(node->'family') is distinct from 'string'
            or node->>'family' not in ('speech-caption-srt','speech-caption-vtt','video-understanding',
              'blip-vqa','stable-edit','image-filter','audio-filter','video-frame','video-clip',
              'stable-diffusion','vits','musicgen','text-to-video')
            or jsonb_typeof(node->'prompt') is distinct from 'string'
            or octet_length(node->>'prompt') not between 1 and 256
            or jsonb_typeof(node->'seed') is distinct from 'number'
            or coalesce(node->>'seed','') !~ '^[0-9]{1,10}$'
            or (node->>'seed')::bigint>2147483647 then return null; end if;
        else
          return null;
      end case;
      ids:=array_append(ids,node_id);
      referenced:=referenced||deps;
    else
      expected_sinks:=array(select value from unnest(ids) with ordinality x(value,ordinal)
        where not value=any(referenced) order by ordinal);
      if node->>'action' is distinct from 'local'
        or cap not between 1 and 256 or deps is distinct from expected_sinks
        or node ? 'tool' or node ? 'input' then return null; end if;
      if node_id is distinct from prior_final_id then
        if node_id='finish' or node_id=any(historical_finals)
          or not(coalesce(p_replacements,'{}'::jsonb) ? prior_final_id)
          or (p_replacements->>prior_final_id) is distinct from node_id then return null; end if;
      end if;
      local_reserved:=local_reserved+768+cap;
      if local_reserved>5120 then return null; end if;
    end if;
  end loop;
  return p_plan;
exception when invalid_text_representation or numeric_value_out_of_range then return null;
end
$fn$;
revoke all on function private.reviewable_graph_revision(jsonb,jsonb,jsonb,jsonb)
  from public,anon,authenticated,service_role;

create or replace function private.graph_revision_activation_blockers(p_root uuid)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare
  tree private.route_roots%rowtype; root_job private.durable_jobs%rowtype;
  result jsonb:='[]'::jsonb; final_id text; final_leg_id uuid; final_job_state text;
  final_erased jsonb;
begin
  select * into tree from private.route_roots where root_id=p_root;
  if tree.root_id is null then return jsonb_build_array('OBJECTIVE_UNAVAILABLE'); end if;
  select * into root_job from private.durable_jobs where id=p_root;
  if tree.stopped_at is not null then result:=result||jsonb_build_array('OBJECTIVE_CANCELLED'); end if;
  if tree.expires_at<=clock_timestamp() then result:=result||jsonb_build_array('OBJECTIVE_EXPIRED'); end if;
  if tree.graph_revision>=8 then result:=result||jsonb_build_array('PLAN_REVISION_LIMIT'); end if;
  if tree.revision>=16 then result:=result||jsonb_build_array('OBJECTIVE_ATTEMPT_LIMIT'); end if;
  if exists(select 1 from private.route_legs l join private.durable_jobs j on j.id=l.id
      where l.root_id=p_root and j.state in ('queued','running')) then
    result:=result||jsonb_build_array('ACTIVE_ATTEMPTS_REQUIRE_QUIESCENCE'); end if;
  if private.graph_root_unresolved(p_root) then
    result:=result||jsonb_build_array('UNCERTAIN_EFFECT_REQUIRES_RECONCILIATION'); end if;
  final_id:=private.graph_final_node_id(tree.graph_plan);
  select l.id,j.state into final_leg_id,final_job_state
    from private.route_legs l left join private.durable_jobs j on j.id=l.id
    where l.root_id=p_root and l.graph_node=final_id;
  if final_leg_id is not null then
    if private.route_source(root_job.workspace_id,root_job.actor_id,final_leg_id) is not null
      or coalesce(final_job_state,'') not in ('failed','cancelled') then
      result:=result||jsonb_build_array('FINAL_ATTEMPT_ALREADY_BOUND');
    end if;
  else
    select value into final_erased from jsonb_array_elements(tree.graph_attempt_tombstones)
      where value->>'node'=final_id
      order by (value->>'revision')::integer desc nulls last,value->>'id' limit 1;
    if final_erased is not null and coalesce(final_erased->>'state','') not in ('failed','cancelled') then
      result:=result||jsonb_build_array('FINAL_ATTEMPT_ALREADY_BOUND');
    end if;
  end if;
  return result;
end
$body$;
revoke all on function private.graph_revision_activation_blockers(uuid) from public,anon,authenticated,service_role;

create or replace function private.propose_graph_revision_impl(
  p_workspace uuid,p_root uuid,p_graph_digest text,p_revision integer,p_observation_digest text,
  p_plan jsonb,p_reason text,p_replacements jsonb,p_alternatives jsonb,p_agent jsonb
) returns jsonb language plpgsql security definer set search_path='' as $body$
declare actor uuid:=auth.uid(); tree private.route_roots%rowtype; graph jsonb; observation jsonb;
  validated jsonb; node jsonb; previous jsonb; added jsonb:='[]'::jsonb; changed jsonb:='[]'::jsonb;
  removed jsonb:='[]'::jsonb; dependencies jsonb:='[]'::jsonb; proposal jsonb; prior jsonb;
  allowed_actions text[]; new_digest text; proposal_digest text; new_count integer:=0; output_sum integer:=0;
  stamp timestamptz:=clock_timestamp(); proposal_id uuid:=gen_random_uuid(); partial_result boolean;
  prior_final_id text; new_final_id text; prev_final_leg uuid; prev_final_state text;
  prior_final_after jsonb; new_final_after jsonb;
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor)
    or p_revision is null or p_revision not between 1 and 7
    or coalesce(p_graph_digest,'') !~ '^[a-f0-9]{64}$'
    or coalesce(p_observation_digest,'') !~ '^[a-f0-9]{64}$'
    or p_reason is null or p_reason not in ('specialist_failure','capability_unavailable','dependency_failure',
      'context_changed','resource_changed','budget_changed','partial_results','owner_revision')
    or jsonb_typeof(p_replacements) is distinct from 'object' or octet_length(p_replacements::text)>2048
    or jsonb_typeof(p_alternatives) is distinct from 'array' or jsonb_array_length(p_alternatives)>15
    or octet_length(p_alternatives::text)>8192 or jsonb_typeof(p_agent) is distinct from 'object' then
    raise exception 'Invalid graph revision proposal' using errcode='22023'; end if;
  select r.* into tree from private.route_roots r join private.durable_jobs j on j.id=r.root_id
    where r.root_id=p_root and j.workspace_id=p_workspace and j.actor_id=actor
      and r.graph_requested and r.graph_digest=p_graph_digest and r.graph_revision=p_revision
      and r.stopped_at is null and r.expires_at>stamp for update of r;
  if not found then raise exception 'Graph revision changed or unavailable' using errcode='40001'; end if;
  validated:=private.reviewable_graph_revision(p_plan,tree.graph_plan,p_replacements,tree.graph_revisions);
  if validated is null or validated is distinct from p_plan or p_plan=tree.graph_plan then
    raise exception 'Bounded alternative graph required' using errcode='22023'; end if;
  graph:=public.review_route_graph(p_workspace,p_root,false,null);
  if graph->>'state' is distinct from 'bound' then raise exception 'Retained planner unavailable' using errcode='40001'; end if;
  observation:=private.graph_adaptation_observation(p_workspace,actor,p_root,graph);
  if observation->>'digest' is distinct from p_observation_digest then
    raise exception 'Objective observation changed' using errcode='40001'; end if;
  select array_agg(distinct value->>'action') into allowed_actions
    from jsonb_array_elements(tree.graph_revisions->0->'plan'->'tasks');
  allowed_actions:=array_append(coalesce(allowed_actions,'{}'::text[]),'local');
  if exists(select 1 from jsonb_array_elements(p_plan->'tasks') n where not n->>'action'=any(allowed_actions)) then
    raise exception 'Revision expands the original capability policy' using errcode='42501'; end if;
  prior_final_id:=private.graph_final_node_id(tree.graph_plan);
  new_final_id:=private.graph_final_node_id(p_plan);
  if p_replacements ? prior_final_id then
    select l.id,j.state into prev_final_leg,prev_final_state
      from private.route_legs l left join private.durable_jobs j on j.id=l.id
      where l.root_id=p_root and l.graph_node=prior_final_id;
    if prev_final_leg is not null and (
      private.route_source(p_workspace,actor,prev_final_leg) is not null
      or coalesce(prev_final_state,'') in ('queued','running')
      or private.graph_node_unresolved(p_root,prior_final_id,prev_final_leg)
    ) then
      raise exception 'Released or unresolved final synthesis cannot be replaced' using errcode='23505';
    end if;
    if (p_replacements->>prior_final_id) is distinct from new_final_id then
      raise exception 'Invalid final synthesis successor lineage' using errcode='22023';
    end if;
  end if;
  for node in select value from jsonb_array_elements(p_plan->'tasks') loop
    select value into previous from jsonb_array_elements(tree.graph_plan->'tasks') where value->>'id'=node->>'id';
    if previous is null then
      if exists(select 1 from private.route_legs l where l.root_id=p_root and l.graph_node=node->>'id')
        or exists(select 1 from jsonb_array_elements(tree.graph_attempt_tombstones) erased where erased->>'node'=node->>'id')
        or exists(select 1 from jsonb_array_elements(tree.graph_revisions) h,
          lateral jsonb_array_elements_text(h->'added_nodes') historical_id where historical_id=node->>'id') then
        raise exception 'Replacement requires a new immutable node identity' using errcode='23505'; end if;
      added:=added||jsonb_build_array(node->>'id');
    elsif previous is distinct from node then
      if (exists(select 1 from private.route_legs l where l.root_id=p_root and l.graph_node=node->>'id')
        or exists(select 1 from jsonb_array_elements(tree.graph_attempt_tombstones) erased
          where erased->>'node'=node->>'id')) then
        raise exception 'Attempted node definitions are immutable' using errcode='23505'; end if;
      changed:=changed||jsonb_build_array(node->>'id');
    end if;
    dependencies:=dependencies||jsonb_build_array(jsonb_build_object('node',node->>'id','after',node->'after'));
    if not exists(select 1 from private.route_legs l where l.root_id=p_root and l.graph_node=node->>'id')
      and not exists(select 1 from jsonb_array_elements(tree.graph_attempt_tombstones) erased where erased->>'node'=node->>'id') then
      new_count:=new_count+1;
      if node->>'action'='local' then output_sum:=output_sum+(node->>'max_output')::integer; end if;
      if node->>'action'='gemini' and (observation->'budget'->>'hosted_tokens_remaining')::integer<=0 then
        raise exception 'Objective hosted budget exhausted' using errcode='22023'; end if;
    end if;
  end loop;
  for previous in select value from jsonb_array_elements(tree.graph_plan->'tasks') loop
    if not exists(select 1 from jsonb_array_elements(p_plan->'tasks') n where n->>'id'=previous->>'id') then
      removed:=removed||jsonb_build_array(previous->>'id');
    end if;
  end loop;
  if new_count>(observation->'budget'->>'remaining_attempts')::integer
    or output_sum>(observation->'budget'->>'local_output_remaining')::integer
    or output_sum>0 and (observation->'budget'->>'local_input_remaining')::integer<=0 then
    raise exception 'Alternative plan exceeds remaining root resources' using errcode='22023'; end if;
  if exists(select 1 from jsonb_each(p_replacements) r where jsonb_typeof(r.value)<>'string'
    or not removed ? r.key or not added ? (r.value#>>'{}'))
    or exists(select 1 from jsonb_each_text(p_replacements) r group by r.value having count(*)>1) then
    raise exception 'Invalid specialist replacement lineage' using errcode='22023'; end if;
  if exists(select 1 from jsonb_array_elements(p_alternatives) a where
    jsonb_typeof(a) is distinct from 'object' or a-array['node','action','model','device','reason']<>'{}'::jsonb
    or not exists(select 1 from jsonb_array_elements(p_plan->'tasks') n where n->>'id'=a->>'node')
    or coalesce(a->>'action','') not in ('local','gemini')
    or length(coalesce(a->>'model','')) not between 1 and 160
    or length(coalesce(a->>'reason','')) not between 1 and 120
    or (a->>'action'='local' and not exists(select 1 from jsonb_array_elements(observation->'capabilities'->'local') c
      where c->'route'->>'alias'=a->>'model' and c->>'device'=a->>'device'))
    or (a->>'action'='gemini' and not exists(select 1 from jsonb_array_elements(observation->'capabilities'->'gemini') c
      where c->>'model_id'=a->>'model'))) then
    raise exception 'Invalid alternative capability metadata' using errcode='22023'; end if;
  prior_final_after:=tree.graph_plan->'tasks'->(jsonb_array_length(tree.graph_plan->'tasks')-1)->'after';
  new_final_after:=p_plan->'tasks'->(jsonb_array_length(p_plan->'tasks')-1)->'after';
  partial_result:=exists(select 1 from jsonb_array_elements_text(removed) r where not p_replacements ? r)
    or exists(select 1 from jsonb_array_elements_text(prior_final_after) d
      where not (new_final_after ? d)
        and not (p_replacements ? d and new_final_after ? (p_replacements->>d)));
  new_digest:=private.graph_model_payload_digest(jsonb_build_object('root_id',p_root,
    'revision',p_revision+1,'previous_graph_digest',p_graph_digest,'plan',p_plan));
  select p into prior from jsonb_array_elements(tree.graph_proposals) p
    where p->>'previous_graph_digest'=p_graph_digest and p->>'new_graph_digest'=new_digest
      and p->>'observation_digest'=p_observation_digest and p->>'reason'=p_reason
      and p->'replacements'=p_replacements and p->>'payload_erased_at' is null
      and (p->>'expires_at')::timestamptz>stamp limit 1;
  if prior is not null then return prior||jsonb_build_object('status','review_required'); end if;
  if jsonb_array_length(tree.graph_proposals)>=16 then raise exception 'Objective proposal limit reached' using errcode='22023'; end if;
  proposal:=jsonb_build_object('schema','thinkframe.graph-proposal.v1','id',proposal_id,
    'root_id',p_root,'workspace_id',p_workspace,'actor_id',actor,
    'previous_revision',p_revision,'revision',p_revision+1,'previous_graph_digest',p_graph_digest,
    'new_graph_digest',new_digest,'plan_digest',private.graph_model_payload_digest(p_plan),'plan',p_plan,
    'reason',p_reason,'proposing_agent',p_agent,'changed_nodes',changed,'added_nodes',added,
    'removed_nodes',removed,'replacements',p_replacements,
    'replacement_attempts',(select coalesce(jsonb_agg(jsonb_build_object('previous_node',r.key,'replacement_node',r.value,
      'previous_attempt_id',coalesce(l.id,(erased->>'id')::uuid),
      'attempt',coalesce(j.attempt,(erased->>'attempt')::integer),
      'fence',coalesce(j.fence,(erased->>'fence')::bigint),
      'state',coalesce(j.state,erased->>'state')) order by r.key),'[]'::jsonb)
      from jsonb_each_text(p_replacements) r left join private.route_legs l on l.root_id=p_root and l.graph_node=r.key
        left join private.durable_jobs j on j.id=l.id
        left join lateral (select value as erased from jsonb_array_elements(tree.graph_attempt_tombstones)
          where value->>'node'=r.key
          order by (value->>'revision')::integer desc nulls last,value->>'id' limit 1) retained on true),
    'dependencies',dependencies,
    'capability_requirements',private.graph_revision_capabilities(p_plan),'alternatives',p_alternatives,
    'released_evidence',observation->'released_evidence','observation_digest',p_observation_digest,
    'observation',observation,'partial_result',partial_result,
    'authorization_state',jsonb_build_object('plan_only',true,'carried_grants','[]'::jsonb,
      'renewal_required',(select jsonb_agg(n->>'id') from jsonb_array_elements(p_plan->'tasks') n
        where not exists(select 1 from private.route_legs l where l.root_id=p_root and l.graph_node=n->>'id')
          and not exists(select 1 from jsonb_array_elements(tree.graph_attempt_tombstones) erased where erased->>'node'=n->>'id'))),
    'created_at',stamp,'expires_at',least(tree.expires_at,stamp+interval '30 minutes'));
  proposal_digest:=private.graph_model_payload_digest(proposal);
  proposal:=proposal||jsonb_build_object('digest',proposal_digest);
  if octet_length((tree.graph_proposals||jsonb_build_array(proposal))::text)>524288 then
    raise exception 'Objective proposal storage capacity reached' using errcode='22023'; end if;
  update private.route_roots set graph_proposals=graph_proposals||jsonb_build_array(proposal) where root_id=p_root;
  return proposal||jsonb_build_object('status','review_required');
end
$body$;
revoke all on function private.propose_graph_revision_impl(uuid,uuid,text,integer,text,jsonb,text,jsonb,jsonb,jsonb)
  from public,anon,authenticated,service_role;

create or replace function private.cancel_reviewed_graph_before_audit(
  p_workspace uuid,p_root uuid,p_graph_digest text,p_node text,p_branch boolean,p_consent boolean
) returns jsonb language plpgsql security definer set search_path='' as $body$
declare
  actor uuid:=auth.uid(); tree private.route_roots%rowtype; node jsonb; changed boolean;
  targets text[]:=array[p_node]; cancellations jsonb; receipts jsonb:='[]'::jsonb;
  job private.durable_jobs%rowtype; outcome text; stamp timestamptz:=clock_timestamp();
  final_id text;
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor)
    or p_consent is distinct from true or p_branch is null
    or coalesce(p_node,'') !~ '^[a-z][a-z0-9_-]{0,15}$'
    or coalesce(p_graph_digest,'') !~ '^[a-f0-9]{64}$' then
    raise exception 'Invalid graph cancellation' using errcode='22023'; end if;
  select r.* into tree from private.route_roots r join private.durable_jobs j on j.id=r.root_id
    where r.root_id=p_root and j.workspace_id=p_workspace and j.actor_id=actor
      and r.graph_requested and r.graph_digest=p_graph_digest for update of r;
  if not found or not exists(select 1 from jsonb_array_elements(tree.graph_plan->'tasks') n where n->>'id'=p_node) then
    raise exception 'Graph node unavailable' using errcode='42501'; end if;
  final_id:=private.graph_final_node_id(tree.graph_plan);
  if p_branch then
    loop
      changed:=false;
      for node in select value from jsonb_array_elements(tree.graph_plan->'tasks') loop
        if not(node->>'id'=any(targets)) and exists(
          select 1 from jsonb_array_elements_text(node->'after') dependency where dependency=any(targets)) then
          targets:=array_append(targets,node->>'id'); changed:=true;
        end if;
      end loop;
      exit when not changed;
    end loop;
    if p_node<>final_id then targets:=array_remove(targets,final_id); end if;
  end if;
  cancellations:=tree.graph_cancellations;
  for node in select value from jsonb_array_elements(tree.graph_plan->'tasks') with ordinality ordered(value,position)
      where value->>'id'=any(targets) order by position desc loop
    if not exists(select 1 from jsonb_array_elements(cancellations) c
        where c->>'graph_digest'=p_graph_digest and c->>'node'=node->>'id') then
      cancellations:=cancellations||jsonb_build_array(jsonb_build_object(
        'graph_digest',p_graph_digest,'node',node->>'id','actor_id',actor,'workspace_id',p_workspace,
        'requested_at',stamp,'branch_root',p_node));
    end if;
    perform public.revoke_graph_node_authorization(p_workspace,p_root,p_graph_digest,node->>'id',true);
    select j.* into job from private.route_legs l join private.durable_jobs j on j.id=l.id
      where l.root_id=p_root and l.graph_node=node->>'id' and j.workspace_id=p_workspace and j.actor_id=actor;
    if found then
      if job.state in ('queued','running') then outcome:=public.cancel_durable_job(job.id,p_workspace);
      else outcome:=upper(job.state); end if;
      receipts:=receipts||jsonb_build_array(jsonb_build_object('node',node->>'id','job_id',job.id,'state',outcome));
    end if;
  end loop;
  update private.route_roots set graph_cancellations=cancellations where root_id=p_root;
  return jsonb_build_object('workspace_id',p_workspace,'actor_id',actor,'id',p_root,
    'graph_node',p_node,'graph_digest',p_graph_digest,
    'operation',case when p_branch then 'cancel_branch' else 'cancel_node' end,
    'state','cancel_requested','cancelled_nodes',to_jsonb(targets),'cancellations',receipts,
    'signal','Node admission is stopped. In-flight work still requires fenced settlement or reconciliation.');
end
$body$;
revoke all on function private.cancel_reviewed_graph_before_audit(uuid,uuid,text,text,boolean,boolean)
  from public,anon,authenticated,service_role;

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

create or replace function private.review_route_graph_before_auto_advance(
  p_workspace uuid,p_root uuid,p_bind boolean default false,p_digest text default null
) returns jsonb language plpgsql security definer set search_path='' as $body$
declare
  report jsonb; node jsonb; nodes jsonb:='[]'; observed jsonb:='{}'; flags jsonb;
  pending jsonb; uncertain jsonb; own_pending boolean; own_uncertain boolean;
  dep text; job_id uuid; j private.durable_jobs%rowtype; state text; reason text;
  final_node jsonb; running boolean:=false; unresolved boolean:=false; ready boolean:=false;
  total_nodes integer; ordinal integer:=0;
begin
  report:=private.review_route_graph_before_dispatch_guards(p_workspace,p_root,p_bind,p_digest);
  if report->>'state' not in ('review','bound') then
    return report||jsonb_build_object('objective_state',report->>'state'); end if;
  total_nodes:=jsonb_array_length(report->'nodes');
  for node in select value from jsonb_array_elements(report->'nodes') loop
    ordinal:=ordinal+1;
    pending:='[]'; uncertain:='[]'; job_id:=(node->>'job_id')::uuid;
    foreach dep in array array(select jsonb_array_elements_text(node->'after')) loop
      flags:=observed->dep;
      if flags is null then raise exception 'Graph order is invalid' using errcode='22023'; end if;
      pending:=pending||coalesce(flags->'pending','[]'::jsonb);
      uncertain:=uncertain||coalesce(flags->'uncertain','[]'::jsonb);
    end loop;
    select * into j from private.durable_jobs where id=job_id
      and workspace_id=p_workspace and actor_id=auth.uid();
    own_pending:=j.id is not null and j.state in ('queued','running');
    own_uncertain:=private.graph_node_unresolved(p_root,node->>'id',j.id);
    select coalesce(jsonb_agg(v order by v),'[]') into pending
      from (select distinct jsonb_array_elements_text(pending) v) unique_items;
    select coalesce(jsonb_agg(v order by v),'[]') into uncertain
      from (select distinct jsonb_array_elements_text(uncertain) v) unique_items;
    state:=node->>'state'; reason:=null;
    if own_uncertain or jsonb_array_length(uncertain)>0 then
      node:=node||jsonb_build_object('ready',false,'state','blocked');
      reason:='UNCERTAIN_EXECUTION_REQUIRES_RECONCILIATION';
      unresolved:=true;
    elsif own_pending then
      node:=node||jsonb_build_object('ready',false,'state',j.state);
      reason:='EXECUTION_IN_PROGRESS';
      running:=true;
    elsif j.id is null and jsonb_array_length(pending)>0 then
      node:=node||jsonb_build_object('ready',false,'state','waiting');
      reason:='DEPENDENCIES_PENDING';
    elsif j.state='cancelled' then
      node:=node||jsonb_build_object('ready',false,'state','cancelled');
      reason:='NODE_CANCELLED';
    elsif state='unavailable' then
      reason:='RETAINED_EVIDENCE_UNAVAILABLE';
    elsif state='blocked' then
      reason:='DEPENDENCY_BLOCKED';
    elsif state='failed' then
      reason:='NODE_FAILED';
    end if;
    node:=node||jsonb_build_object('execution_state',case when j.id is null and node->'attempt_erased'='true'::jsonb
        then coalesce(node->>'erased_attempt_state','history_erased') else coalesce(j.state,'not_dispatched') end,
      'blocked_reason',reason,'pending_dependencies',pending,'uncertain_dependencies',uncertain,
      'authorization_required',(node->>'ready'='true' and j.id is null));
    ready:=ready or node->>'ready'='true';
    if own_pending or (j.id is null and node->>'state' in ('ready','waiting')) then
      pending:=pending||jsonb_build_array(node->>'id'); end if;
    if own_uncertain then uncertain:=uncertain||jsonb_build_array(node->>'id'); end if;
    observed:=observed||jsonb_build_object(node->>'id',jsonb_build_object('pending',pending,'uncertain',uncertain));
    nodes:=nodes||jsonb_build_array(node);
    if ordinal=total_nodes then final_node:=node; end if;
  end loop;
  return report||jsonb_build_object('nodes',nodes,'objective_state',case
    when final_node->>'state'='released' and not unresolved then case
      when jsonb_array_length(coalesce(final_node->'unavailable_dependencies','[]'::jsonb))>0 then 'partial'
      else 'completed' end
    when unresolved then 'awaiting_reconciliation'
    when running then 'running'
    when report->>'state'='review' then 'review_required'
    when ready then 'awaiting_authorization'
    else 'blocked' end);
end
$body$;
revoke all on function private.review_route_graph_before_auto_advance(uuid,uuid,boolean,text)
  from public,anon,authenticated,service_role;

create or replace function private.review_route_graph_before_control_lifecycle(
  p_workspace uuid,p_root uuid,p_bind boolean default false,p_digest text default null
) returns jsonb language plpgsql security definer set search_path='' as $body$
declare
  report jsonb; tree private.route_roots%rowtype; node jsonb; nodes jsonb:='[]'::jsonb;
  active integer; recent integer; reason text; partial boolean:=false; unresolved boolean:=false;
  final_state text; running boolean:=false; total_nodes integer; ordinal integer:=0;
begin
  report:=private.review_route_graph_before_auto_advance(p_workspace,p_root,p_bind,p_digest);
  if report->>'state' not in ('review','bound') then return report; end if;
  select r.* into strict tree from private.route_roots r join private.durable_jobs j on j.id=r.root_id
    where r.root_id=p_root and j.workspace_id=p_workspace and j.actor_id=auth.uid();
  select count(*) into active from private.durable_jobs
    where workspace_id=p_workspace and actor_id=auth.uid() and kind='workflow_run' and state in ('queued','running');
  select count(*) into recent from private.tool_workflow_runs w
    where w.workspace_id=p_workspace and w.actor_id=auth.uid() and w.created_at>clock_timestamp()-interval '1 hour'
      and not exists(select 1 from jsonb_array_elements(w.plan) step where step->>'tool'='graph_advance');
  total_nodes:=jsonb_array_length(report->'nodes');
  for node in select value from jsonb_array_elements(report->'nodes') loop
    ordinal:=ordinal+1;
    reason:=null;
    if private.graph_node_cancelled(p_root,node->>'id') then
      node:=node||jsonb_build_object('ready',false,'cancellation_requested',true,
        'blocked_reason','NODE_CANCELLATION_REQUESTED');
      if node->>'job_id' is null then node:=node||jsonb_build_object('state','cancelled'); end if;
    elsif tree.stopped_at is not null or tree.expires_at<=clock_timestamp() then
      node:=node||jsonb_build_object('ready',false,'blocked_reason',case
        when tree.stopped_at is not null then 'OBJECTIVE_CANCELLED' else 'OBJECTIVE_EXPIRED' end);
    elsif node->>'ready'='true' and node->>'auto_authorized'='true' and node->>'action' in ('tool','knowledge') then
      if recent>=20 then reason:='WORKFLOW_RATE_LIMIT';
      elsif active>=3 then reason:='WORKFLOW_PROCESS_CAPACITY'; end if;
    end if;
    node:=node||jsonb_build_object('resource_wait_reason',reason);
    nodes:=nodes||jsonb_build_array(node);
    partial:=partial or coalesce(node->>'state' in ('failed','cancelled','unavailable'),false);
    unresolved:=unresolved or coalesce(node->>'execution_state'='reconciliation_required',false)
      or jsonb_array_length(coalesce(node->'uncertain_dependencies','[]'::jsonb))>0;
    running:=running or coalesce(node->>'execution_state' in ('queued','running'),false);
    if ordinal=total_nodes then final_state:=node->>'state'; end if;
  end loop;
  return report||jsonb_build_object('nodes',nodes,'objective_state',case
    when unresolved then 'reconciliation_required'
    when final_state='released' then case when partial then 'partially_completed' else 'completed' end
    when tree.stopped_at is not null then 'cancelled'
    when tree.expires_at<=clock_timestamp() then 'expired'
    when running then 'running'
    when final_state='cancelled' then 'cancelled'
    else report->>'objective_state' end);
end
$body$;
revoke all on function private.review_route_graph_before_control_lifecycle(uuid,uuid,boolean,text)
  from public,anon,authenticated,service_role;

create or replace function private.review_graph_before_entitlements(
  p_workspace uuid,p_root uuid,p_bind boolean default false,p_digest text default null
) returns jsonb language plpgsql security definer set search_path='' as $body$
declare report jsonb; tree private.route_roots%rowtype; node jsonb; nodes jsonb:='[]'::jsonb;
  final_node jsonb; outcome text; omitted boolean; unresolved boolean;
  total_nodes integer; ordinal integer:=0;
begin
  report:=private.review_route_graph_before_adaptive_revisions(p_workspace,p_root,p_bind,p_digest);
  select r.* into tree from private.route_roots r join private.durable_jobs j on j.id=r.root_id
    where r.root_id=p_root and j.workspace_id=p_workspace and j.actor_id=auth.uid();
  if not found then return report; end if;
  total_nodes:=jsonb_array_length(coalesce(report->'nodes','[]'::jsonb));
  for node in select value from jsonb_array_elements(coalesce(report->'nodes','[]'::jsonb)) loop
    ordinal:=ordinal+1;
    if private.graph_node_unresolved(p_root,node->>'id',(node->>'job_id')::uuid) then
      node:=node||jsonb_build_object('ready',false,'state','blocked',
        'authorization_required',false,'blocked_reason','UNCERTAIN_EXECUTION_REQUIRES_RECONCILIATION');
    end if;
    nodes:=nodes||jsonb_build_array(node);
    if ordinal=total_nodes then final_node:=node; end if;
  end loop;
  omitted:=exists(select 1 from jsonb_array_elements(tree.graph_revisions) h where h->>'partial_result'='true')
    or jsonb_array_length(coalesce(final_node->'unavailable_dependencies','[]'::jsonb))>0;
  unresolved:=private.graph_root_unresolved(p_root);
  outcome:=case
    when unresolved then 'reconciliation_required'
    when tree.stopped_at is not null then 'cancelled'
    when tree.expires_at<=clock_timestamp() then 'expired'
    when final_node->>'state'='released' and omitted then 'partially_completed'
    when final_node->>'state'='failed' then 'failed'
    when report->>'objective_state' in ('partial','partially_completed') then 'partially_completed'
    when report->>'objective_state'='awaiting_reconciliation' then 'reconciliation_required'
    else report->>'objective_state' end;
  return report||jsonb_build_object('nodes',nodes,'graph_revision',tree.graph_revision,'objective_state',outcome,
    'omitted_work',omitted,'revision_proposal_count',jsonb_array_length(tree.graph_proposals),
    'plan_authorization_is_execution_authorization',false,
    'final_node_id',coalesce(final_node->>'id',private.graph_final_node_id(tree.graph_plan)),
    'reconciliation_reason',case when tree.graph_history_unresolved then 'RETAINED_EXECUTION_HISTORY_UNAVAILABLE'
      when tree.graph_media_history_uncertain then 'MEDIA_HISTORY_UNAVAILABLE'
      when unresolved then 'UNSETTLED_EXECUTION_REQUIRES_RECONCILIATION' else null end,
    'execution_history_erased',jsonb_array_length(tree.graph_attempt_tombstones)>0);
end
$body$;
revoke all on function private.review_graph_before_entitlements(uuid,uuid,boolean,text)
  from public,anon,authenticated,service_role;

create or replace function private.review_route_graph_before_audit(
  p_workspace uuid,p_root uuid,p_bind boolean default false,p_digest text default null
) returns jsonb language plpgsql security definer set search_path='' as $body$
declare report jsonb; node jsonb; nodes jsonb:='[]'::jsonb; reason text; blocked boolean:=false;
  active boolean:=false; unresolved boolean:=false; final_released boolean:=false; policy jsonb;
  total_nodes integer; ordinal integer:=0;
begin
  report:=private.review_graph_before_entitlements(p_workspace,p_root,p_bind,p_digest);
  if report->>'state' is distinct from 'bound' then return report; end if;
  policy:=private.entitlement_subscription(p_workspace);
  total_nodes:=jsonb_array_length(report->'nodes');
  for node in select value from jsonb_array_elements(report->'nodes') loop
    ordinal:=ordinal+1;
    reason:=null;
    if node->>'job_id' is null and node->>'state' not in ('released','cancelled','skipped','unavailable')
      and node->>'blocked_reason' is distinct from 'OBJECTIVE_CANCELLED'
      and node->>'blocked_reason' is distinct from 'OBJECTIVE_EXPIRED' then
      reason:=private.graph_entitlement_blocker(p_root,node);
    end if;
    if reason is not null then
      blocked:=true;
      node:=node||jsonb_build_object('ready',false,'state','blocked','blocked_reason',reason,
        'entitlement_blocked_reason',reason,
        'resource_wait_reason',case when reason like '%CAPACITY' then reason else null end);
    end if;
    nodes:=nodes||jsonb_build_array(node);
    active:=active or coalesce(node->>'execution_state' in ('queued','running'),false);
    unresolved:=unresolved or node->>'execution_state'='reconciliation_required'
      or jsonb_array_length(coalesce(node->'uncertain_dependencies','[]'::jsonb))>0;
    final_released:=final_released or (ordinal=total_nodes and node->>'state'='released');
  end loop;
  return report||jsonb_build_object('nodes',nodes,
    'workspace_entitlement_state',private.entitlement_effective_state(policy,clock_timestamp()),
    'objective_state',case when blocked and not active and not coalesce(unresolved,false) and not coalesce(final_released,false)
      and report->>'objective_state' not in ('cancelled','expired','completed','partially_completed','reconciliation_required')
      then 'blocked' else report->>'objective_state' end);
end
$body$;
revoke all on function private.review_route_graph_before_audit(uuid,uuid,boolean,text)
  from public,anon,authenticated,service_role;

commit;
