-- Optional local operations may branch from a released result. Private inputs
-- stay on required specialists and must survive a skipped optional branch.
begin;
-- Keep the citation wrapper from 10200. Its inner grouping step strips only
-- placement metadata, then resolves each complete reference through 09700.
create or replace function private.objective_before_citation_receipts(p_workspace uuid,p_actor uuid,p_sources jsonb,p_prompt text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare batch record;
begin
  if not exists(select from jsonb_array_elements(p_sources) s where s ? 'assigned_to') then
    return private.objective_group_context(p_workspace,p_actor,p_sources,p_prompt);
  end if;
  if p_prompt is null or octet_length(p_prompt)>2000 or jsonb_array_length(p_sources)>12
    or exists(select from jsonb_array_elements(p_sources) s where coalesce(s->>'kind','') not in ('document','memory','image_extraction','audio_extraction','video_extraction')
      or coalesce(s->>'assigned_to','') !~ '^work_([1-9]|10|11)$') then
    raise exception 'Review evidence groups' using errcode='22023'; end if;
  for batch in select jsonb_agg(src-'assigned_to' order by idx) as refs
    from jsonb_array_elements(p_sources) with ordinality f(src,idx) group by src->>'assigned_to' loop
    perform private.objective_group_context(p_workspace,p_actor,batch.refs,'');
  end loop;
  return jsonb_build_object('input',p_prompt,'digest',encode(sha256(convert_to(p_prompt,'UTF8')),'hex'));
end $$;
revoke all on function private.objective_before_citation_receipts(uuid,uuid,jsonb,text) from public,anon,authenticated,service_role;

create or replace function private.validate_intake_groups() returns trigger
language plpgsql security definer set search_path='' as $$
declare
  i jsonb; g jsonb; items jsonb; s jsonb; n jsonb; item jsonb; predicate jsonb;
  idx integer:=0;
begin
  if new.plan->'blockers' is distinct from '[]'::jsonb then return new; end if;
  select intake into i from private.objective_intakes where id=new.objective_id and version=new.intake_version;
  if not exists(select from jsonb_array_elements(i->'sources') src where src ? 'assigned_to') then return new; end if;
  g:=new.plan->'route_graph';
  items:=i->'deliverables';
  if i ? 'interpretation_only' or jsonb_typeof(g->'tasks') is distinct from 'array'
    or jsonb_typeof(items) is distinct from 'array' or jsonb_array_length(items) not between 2 and 12
    or jsonb_array_length(g->'tasks')<>jsonb_array_length(items)
    or new.plan->'requirements' is distinct from items or items->0 ? 'when' then
    raise exception 'Grouped evidence requires a reviewed local graph' using errcode='42501';
  end if;
  for n in select value from jsonb_array_elements(g->'tasks') loop
    idx:=idx+1;
    if n->>'action' is distinct from 'local' or n->>'id' is distinct from
       (case when idx=jsonb_array_length(items) then 'finish' else 'work_'||idx end) then
      raise exception 'Invalid local evidence node' using errcode='42501';
    end if;
    item:=items->idx;
    if item ? 'when' then
      select jsonb_set(item->'when','{node}',to_jsonb('work_'||(p.ordinality-1)::text))
        into predicate from jsonb_array_elements(items) with ordinality p
        where p.ordinality between 2 and idx and p.value->>'id'=item#>>'{when,node}';
      if predicate is null or item->'required' is distinct from 'false'::jsonb
        or (item->'after' ? (item#>>'{when,node}')) is not true
        or (n->'after' ? (predicate->>'node')) is not true
        or n->'when' is distinct from predicate then
        raise exception 'Conditional evidence branch changed' using errcode='42501';
      end if;
    elsif n ? 'when' then
      raise exception 'Unreviewed evidence condition' using errcode='42501';
    end if;
    if item->'required'='true'::jsonb and exists(select from jsonb_array_elements(items) d where d ? 'when')
      and exists(select from jsonb_array_elements(items) d where d->'after' ? (item->>'id'))
      and not exists(select from jsonb_array_elements(items) d
        where d->'required'='true'::jsonb and d->'after' ? (item->>'id')) then
      raise exception 'Required output depends on optional synthesis path' using errcode='42501';
    end if;
  end loop;
  for s in select value from jsonb_array_elements(i->'sources') loop
    if coalesce(s->>'assigned_to','') !~ '^work_([1-9]|10|11)$'
      or coalesce(s->>'kind','') not in ('document','memory','image_extraction','audio_extraction','video_extraction')
      or items->(substring(s->>'assigned_to' from 6)::int)->'required' is distinct from 'true'::jsonb then
      raise exception 'Required evidence group missing' using errcode='42501';
    end if;
  end loop;
  return new;
end $$;
revoke all on function private.validate_intake_groups() from public,anon,authenticated,service_role;
commit;
