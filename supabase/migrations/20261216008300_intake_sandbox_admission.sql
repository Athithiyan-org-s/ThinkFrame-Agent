-- Enforce retained coverage even on direct RPC submissions and after worker handoff.
begin;
create or replace function private.guard_intake_proposal_coverage() returns trigger
language plpgsql security definer set search_path='' as $body$
declare
  owners jsonb:='{}'; assignments jsonb:='{}'; assignment text; dependency text; scopes jsonb:='{}';
  original jsonb; requirements jsonb:=new.plan->'requirements'; tasks jsonb:=new.plan->'tasks';
  ids jsonb:='[]'; seen jsonb:='[]'; item jsonb; node jsonb; n integer:=0;
  team jsonb:=new.plan->'local_graph'; operation_graph jsonb:=new.plan->'route_graph';
  direct boolean:=new.plan->>'strategy'='direct'; expected jsonb; specialist jsonb;
begin
  select intake->'deliverables' into original from private.objective_intakes
    where id=new.objective_id and version=new.intake_version and admitted_proposal is null;
  if not found or jsonb_typeof(requirements) is distinct from 'array'
    or jsonb_array_length(requirements)<1 or (original<>'[]'::jsonb and original is distinct from requirements)
    or jsonb_array_length(tasks)<>(case when direct then 1 else jsonb_array_length(requirements)+1 end) then
    raise exception 'Objective coverage changed' using errcode='22023';
  end if;
  for item in select value from jsonb_array_elements(requirements) loop
    n:=n+1;
    if coalesce(item->>'id','') !~ '^[a-z][a-z0-9_-]{0,31}$' or ids ? (item->>'id')
      or jsonb_typeof(item->'after') is distinct from 'array'
      or not (ids @> (item->'after')) or nullif(btrim(item->>'outcome'),'') is null
      or nullif(btrim(item->>'completion'),'') is null or jsonb_typeof(item->'required') is distinct from 'boolean' then
      raise exception 'Duplicate, incomplete or out-of-order objective requirement' using errcode='22023';
    end if;
    ids:=ids||jsonb_build_array(item->>'id');
    if direct then continue; end if;
    node:=tasks->(n-1);
    if node->>'id' is distinct from item->>'id' or node->'after' is distinct from item->'after'
      or node->'deliverables' is distinct from jsonb_build_array(item->>'id')
      or node->'required' is distinct from item->'required'
      or node->'criteria' is distinct from jsonb_build_array(item->>'completion') then
      raise exception 'Incomplete specialist coverage' using errcode='22023';
    end if;
    seen:=seen||(item->'after');
    if jsonb_typeof(team)='object' then
      assignment:=node->>'assignment';
      if coalesce(assignment,'') !~ '^part_[1-3]$' or node->>'action' is distinct from 'local' then
        raise exception 'Unknown specialist' using errcode='22023';
      end if;
      expected:='[]'::jsonb;
      for dependency in select value from jsonb_array_elements_text(item->'after') loop
        if not (owners ? dependency) or owners->>dependency >= assignment then
          raise exception 'Missing or cyclic specialist input' using errcode='22023';
        end if;
        if not (expected ? (owners->>dependency)) then
          expected:=expected||jsonb_build_array(owners->>dependency);
        end if;
      end loop;
      if scopes ? assignment and scopes->assignment is distinct from
        jsonb_build_array(item->'required',item->'after') then
        raise exception 'Specialist dependency scope changed' using errcode='22023';
      end if;
      scopes:=scopes||jsonb_build_object(assignment,jsonb_build_array(item->'required',item->'after'));
      owners:=owners||jsonb_build_object(item->>'id',assignment);
      assignments:=assignments||jsonb_build_object(assignment,
        coalesce((assignments->>assignment)||E'\n\n','')||(item->>'outcome')||E'\n'||(item->>'completion'));
      specialist:=team->'tasks'->(right(assignment,1)::integer-1);
      if specialist->>'id' is distinct from assignment or specialist->'after' is distinct from expected
        or coalesce(specialist->>'role','') not in ('analyze','outline','critique','compose') then
        raise exception 'Specialist assignment changed' using errcode='22023';
      end if;
    end if;
  end loop;
  if jsonb_typeof(team)='object' then
    for specialist in select value from jsonb_array_elements(team->'tasks') loop
      assignment:=specialist->>'id';
      if not (assignments ? assignment) or specialist->>'objective' is distinct from assignments->>assignment
        or length(specialist->>'objective')>220 then
        raise exception 'Missing or duplicate specialist coverage' using errcode='22023';
      end if;
      assignments:=assignments-assignment;
    end loop;
    if assignments<>'{}'::jsonb then raise exception 'Unassigned output' using errcode='22023'; end if;
  end if;
  select coalesce(jsonb_agg(value order by ordinality),'[]'::jsonb) into expected
    from jsonb_array_elements_text(ids) with ordinality where not (seen ? value);
  node:=tasks->-1;
  if node->'deliverables' is distinct from ids or node->>'action' is distinct from (case when new.plan ? 'deterministic' then 'tool' else 'local' end)
    or node->'after' is distinct from (case when direct then '[]'::jsonb else expected end)
    or (not direct and ids ? (node->>'id'))
    or (direct and (jsonb_typeof(team)='object' or jsonb_typeof(operation_graph)='object'))
    or (jsonb_typeof(team)='object' and (jsonb_typeof(operation_graph)='object'
        or jsonb_typeof(team->'tasks') is distinct from 'array' or jsonb_array_length(team->'tasks') not between 2 and 3))
    or (jsonb_typeof(operation_graph)='object' and private.reviewable_graph(operation_graph::text) is distinct from operation_graph)
    or (not direct and new.plan->'blockers'='[]'::jsonb and jsonb_typeof(team) is distinct from 'object'
        and jsonb_typeof(operation_graph) is distinct from 'object') then
    raise exception 'Invalid objective completion graph' using errcode='22023';
  end if;
  return new;
end
$body$;
revoke all on function private.guard_intake_proposal_coverage() from public,anon,authenticated,service_role;
create or replace function private.intake_operation_contract() returns trigger
language plpgsql security definer set search_path='' as $body$
declare k integer:=0; item jsonb; op jsonb;
begin
  if new.plan ? 'deterministic' then
    if new.plan->>'strategy' is distinct from 'direct' or jsonb_array_length(new.plan->'requirements')<>1
      or new.plan#>'{requirements,0,operation}' is distinct from new.plan->'deterministic'
      or new.plan#>>'{deterministic,action}' is distinct from 'tool'
      or new.plan->'routes' is distinct from '[]'::jsonb or new.plan->'hosted_routes' is distinct from '[]'::jsonb then
      raise exception 'Invalid sandbox-only objective' using errcode='22023';
    end if;
    return new;
  end if;
  if new.plan->'blockers' is distinct from '[]'::jsonb then return new; end if;
  for item in select value from jsonb_array_elements(new.plan->'requirements') loop
    if item ? 'operation' then
      op:=new.plan->'route_graph'->'tasks'->(k-1);
      if k=0 or item->'operation' is distinct from (op-array['id','objective','max_output','after'])
        or coalesce(op->>'action','') not in ('tool','media') then
        raise exception 'Missing exact operation' using errcode='22023';
      end if;
    end if;
    k:=k+1;
  end loop;
  return new;
end
$body$;
revoke all on function private.intake_operation_contract() from public,anon,authenticated,service_role;
create function public.launch_objective_tool(p_workspace uuid,p_id uuid,p_proposal uuid,p_digest text,p_decision text,p_consent boolean)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare a uuid:=auth.uid(); b jsonb; op jsonb; i jsonb; job private.durable_jobs%rowtype;
begin
  if a is null or p_consent is not true or p_decision is distinct from encode(sha256(convert_to('sandbox-v1:'||p_digest,'UTF8')),'hex')
    or private.workspace_feature_allowed(p_workspace,'tools') is not true
    or private.workspace_feature_allowed(p_workspace,'workflows') is not true then
    raise exception 'Review current sandbox permissions' using errcode='42501';
  end if;
  perform pg_advisory_xact_lock(hashtextextended(p_id::text,0));
  perform 1 from private.objective_intakes where id=p_id and workspace_id=p_workspace and actor_id=a for update;
  b:=public.read_objective_launch(p_workspace,p_id,p_proposal,p_digest);
  i:=b->'intake'; op:=b#>'{plan,deterministic}';
  if op is distinct from i#>'{deliverables,0,operation}' or op->>'action' is distinct from 'tool'
    or coalesce(op->>'tool','') not in ('text_stats','sha256','line_diff','json_keys','media_info')
    or i->'models' is distinct from '[]'::jsonb or i->'sources' is distinct from '[]'::jsonb
    or i->'constraints' is distinct from '[]'::jsonb or i->'exclusions' is distinct from '[]'::jsonb
    or b->'answers' is distinct from '{}'::jsonb or i#>>'{ceilings,cpu_millis}' is not null
    or i#>>'{ceilings,gpu_millis}' is not null then
    raise exception 'Unsupported sandbox objective' using errcode='42501';
  end if;
  if b->'admitted'='true'::jsonb then
    if b#>>'{job,decision}' is distinct from p_decision then raise exception 'Already admitted' using errcode='23505'; end if;
  else
    if exists(select from private.durable_jobs where id=p_id) then raise exception 'Identity conflict' using errcode='23505'; end if;
    update private.objective_intakes set admitted_proposal=p_proposal where id=p_id and admitted_proposal is null;
    if not found then raise exception 'Admission conflict' using errcode='23505'; end if;
    perform public.submit_tool_workflow(p_id,p_workspace,jsonb_build_array(jsonb_build_object(
        'id','result','tool',op->>'tool','input',op->>'input')));
    insert into private.route_decisions(id,model,decision,grouped) values(p_id,'tool:'||(op->>'tool'),p_decision,true);
    insert into private.route_roots(root_id,hosted_limit,expires_at,revision)
      values(p_id,coalesce((i#>>'{ceilings,hosted_tokens}')::integer,4001280),
        least(clock_timestamp()+interval '1 hour',(b->>'expires_at')::timestamptz),1);
    insert into private.route_legs(id,root_id,revision,hosted_tokens,local_output) values(p_id,p_id,1,0,0);
  end if;
  select * into strict job from private.durable_jobs where id=p_id and actor_id=a and workspace_id=p_workspace
    and kind='workflow_run' and deadline<=(b->>'expires_at')::timestamptz;
  return jsonb_build_object('id',job.id,'workspace_id',p_workspace,'actor_id',a,'decision',p_decision,
    'state',job.state,'kind',job.kind,'deadline',job.deadline);
end
$body$;
revoke all on function public.launch_objective_tool(uuid,uuid,uuid,text,text,boolean) from public,anon,authenticated,service_role;
grant execute on function public.launch_objective_tool(uuid,uuid,uuid,text,text,boolean) to authenticated;
commit;
