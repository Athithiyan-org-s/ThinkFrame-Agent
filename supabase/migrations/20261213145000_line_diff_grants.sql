begin;
alter table private.local_tool_activity drop constraint local_tool_activity_tool_check,
  add constraint local_tool_activity_tool_check check(tool in ('sha256','text_stats','line_diff'));
-- Conditions inspect a named field on a prior result. No expressions or dynamic tools.
create or replace function private.validate_tool_workflow_plan(p_plan jsonb)
returns void language plpgsql security invoker set search_path='' as $$
declare node jsonb; identifiers text[]:=array[]::text[]; node_id text; dependency text; condition jsonb;
begin
  if p_plan is null or jsonb_typeof(p_plan)<>'array'
    or octet_length(p_plan::text)>32768 then
    raise exception 'Invalid workflow' using errcode='22023';
  end if;
  if jsonb_array_length(p_plan) not between 1 and 8 then
    raise exception 'Invalid workflow length' using errcode='22023';
  end if;
  -- A workflow is an ordered DAG: references may only point to prior nodes.
  for node in select value from jsonb_array_elements(p_plan) loop
    if jsonb_typeof(node)<>'object' then
      raise exception 'Invalid workflow node' using errcode='22023';
    end if;
    node_id:=node->>'id';
    dependency:=node->>'from_node';
    if jsonb_typeof(node->'id') is distinct from 'string'
      or node_id !~ '^[a-z][a-z0-9_-]{0,39}$' or node_id=any(identifiers)
      or jsonb_typeof(node->'tool') is distinct from 'string'
      or node->>'tool' not in ('text_stats','sha256','json_keys','media_info','line_diff')
      or (node-'id'-'tool'-'input'-'from_node'-'when')<>'{}'::jsonb then
      raise exception 'Invalid workflow node' using errcode='22023';
    end if;
    if node ? 'input' then
      if node ? 'from_node' or jsonb_typeof(node->'input') is distinct from 'string'
        or octet_length(node->>'input')>8192 then
        raise exception 'Invalid workflow input' using errcode='22023';
      end if;
    elsif jsonb_typeof(node->'from_node') is distinct from 'string'
      or not dependency=any(identifiers) then
      raise exception 'Invalid workflow dependency' using errcode='22023';
    end if;
    if node->>'tool' = 'media_info' and (
      not (node ? 'input') or node->>'input' !~ '^[0-9a-f]+$'
      or length(node->>'input') not between 16 and 8192 or length(node->>'input') % 2 <> 0
    ) then
      raise exception 'Invalid media sample' using errcode='22023';
    end if;
    if node ? 'when' then
      condition := node->'when';
      if jsonb_typeof(condition) is distinct from 'object'
        or jsonb_typeof(condition->'node') is distinct from 'string'
        or not (condition->>'node' = any(identifiers))
        or jsonb_typeof(condition->'field') is distinct from 'string'
        or condition->>'field' !~ '^[a-z][a-z0-9_]{0,39}$'
        or (condition ? 'matches' and not (
          (jsonb_typeof(condition->'matches')='string' and octet_length(condition->>'matches')<=256)
          or (jsonb_typeof(condition->'matches')='number' and condition->>'matches' ~ '^[0-9]{1,16}$'
              and (condition->>'matches')::numeric<=9007199254740991)))
        or (condition-'node'-'field'-'matches') <> '{}'::jsonb then
        raise exception 'Invalid workflow condition' using errcode='22023';
      end if;
    end if;
    identifiers:=array_append(identifiers,node_id);
  end loop;
end $$;

commit;
