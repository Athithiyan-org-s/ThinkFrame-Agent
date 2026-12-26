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
  if node->'deliverables' is distinct from ids or node->>'action' is distinct from 'local'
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
commit;
