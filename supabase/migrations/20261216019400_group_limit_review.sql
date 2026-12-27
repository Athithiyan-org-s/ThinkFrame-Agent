-- Recover a reviewable scope when the evidence resolver cannot form a
-- complete prompt. Admission continues to call the strict private resolver.
begin;
create or replace function public.preview_objective_knowledge(p_workspace uuid,p_id uuid,p_version integer,p_prompt text)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare
  actor uuid:=auth.uid();
  intake private.objective_intakes%rowtype;
  scope jsonb;
  sources jsonb;
  batch record;
  ref jsonb;
  result jsonb;
  limits jsonb:='{}';
begin
  if actor is null or private.job_actor_allowed(p_workspace,actor) is not true then
    raise exception 'Objective scope unavailable' using errcode='42501';
  end if;
  select * into intake from private.objective_intakes where id=p_id and workspace_id=p_workspace
    and actor_id=actor and version=p_version and cancelled_at is null and erased_at is null
    and expires_at>clock_timestamp() and admitted_proposal is null for share;
  if not found then raise exception 'Current objective revision unavailable' using errcode='23505'; end if;
  sources:=intake.intake->'sources';
  scope:=jsonb_build_object('id',p_id,'workspace_id',p_workspace,'actor_id',actor);
  begin
    return private.objective_local_knowledge(p_workspace,actor,sources,p_prompt)||scope;
  exception when sqlstate '22023' then
    if sqlerrm not in ('Evidence too large','Full evidence exceeds context limit')
      or jsonb_array_length(sources) not between 1 and 12
      or exists(select from jsonb_array_elements(sources) s
          where coalesce(s->>'assigned_to','') !~ '^work_([1-9]|10|11)$'
            or coalesce(s->>'kind','') not in ('document','memory')) then
      raise;
    end if;
  end;
  -- Re-resolve every group, even those after the first failure. Keep the
  -- global source order when mapping the group-local positions back.
  for batch in select src->>'assigned_to' as target, jsonb_agg(idx order by idx) as positions,
      jsonb_agg(src order by idx) as refs
    from jsonb_array_elements(sources) with ordinality f(src,idx)
    group by src->>'assigned_to' order by min(idx) loop
    begin
      result:=private.objective_local_knowledge(p_workspace,actor,batch.refs,p_prompt);
      result:=jsonb_build_object('bytes',result->'assigned_groups'->batch.target->'bytes');
    exception when sqlstate '22023' then
      if sqlerrm not in ('Evidence too large','Full evidence exceeds context limit') then raise; end if;
      -- A mixed group can fail on an oversized full reference before the
      -- last excerpt is checked. Propagate permission and integrity errors.
      for ref in select value from jsonb_array_elements(batch.refs) loop
        begin
          perform private.objective_local_knowledge(p_workspace,actor,jsonb_build_array(ref),p_prompt);
        exception when sqlstate '22023' then
          if sqlerrm not in ('Evidence too large','Full evidence exceeds context limit') then raise; end if;
        end;
      end loop;
      result:=jsonb_build_object('oversized',true);
    end;
    limits:=limits||jsonb_build_object(batch.target,result||jsonb_build_object('positions',batch.positions));
  end loop;
  -- No input or digest. These measurements cannot be used for a launch.
  return scope||jsonb_build_object('blocked_groups',limits);
end
$body$;
revoke all on function public.preview_objective_knowledge(uuid,uuid,integer,text)
  from public,anon,authenticated,service_role;
grant execute on function public.preview_objective_knowledge(uuid,uuid,integer,text) to authenticated;
commit;
