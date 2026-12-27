-- Measure each group's JSON contribution while resolving the references
-- already required by the coordinator preview. Keep their text private.
begin;
create or replace function private.objective_before_citation_receipts(p_workspace uuid,p_actor uuid,p_sources jsonb,p_prompt text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare batch record; sizes jsonb:='{}'; context jsonb; fragment jsonb;
begin
  if not exists(select from jsonb_array_elements(p_sources) s where s ? 'assigned_to') then
    return private.objective_group_context(p_workspace,p_actor,p_sources,p_prompt);
  end if;
  if p_prompt is null or octet_length(p_prompt)>2000 or jsonb_array_length(p_sources)>12
    or exists(select from jsonb_array_elements(p_sources) s where coalesce(s->>'kind','') not in ('document','memory','image_extraction','audio_extraction','video_extraction')
      or coalesce(s->>'assigned_to','') !~ '^work_([1-9]|10|11)$') then
    raise exception 'Review evidence groups' using errcode='22023'; end if;
  for batch in select src->>'assigned_to' as target, jsonb_agg(idx order by idx) as positions,
      jsonb_agg(src-'assigned_to' order by idx) as refs
    from jsonb_array_elements(p_sources) with ordinality f(src,idx)
    group by src->>'assigned_to' order by min(idx) loop
    context:=private.objective_group_context(p_workspace,p_actor,batch.refs,'');
    -- Match objective_group_without_notes. The separate review and
    -- dispatch checks will still bind the actual released dependencies.
    fragment:=jsonb_build_object('assigned_evidence',context->>'input',
      'group_digest',private.graph_model_payload_digest(batch.refs));
    sizes:=sizes||jsonb_build_object(batch.target,jsonb_build_object('positions',batch.positions,
      'bytes',octet_length(private.graph_model_canonical_json(fragment))));
  end loop;
  return jsonb_build_object('input',p_prompt,'digest',encode(sha256(convert_to(p_prompt,'UTF8')),'hex'),
    'assigned_groups',sizes);
end $$;
revoke all on function private.objective_before_citation_receipts(uuid,uuid,jsonb,text)
  from public,anon,authenticated,service_role;
commit;
