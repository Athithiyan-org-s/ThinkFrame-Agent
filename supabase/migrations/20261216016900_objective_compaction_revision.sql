-- Attach a proposal to a normal intake edit. The original source list and
-- clarification receipts share the existing retention and erasure boundary.
begin;
alter table private.objective_intake_revisions add column compaction_proposal uuid;
create unique index objective_compaction_revision on private.objective_intake_revisions(objective_id,compaction_proposal)
  where compaction_proposal is not null;

create function public.objective_apply_compaction(p_workspace uuid,p_id uuid,p_version integer,p_proposal uuid,
  p_digest text,p_request uuid,p_sources jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  a uuid:=auth.uid();
  i private.objective_intakes%rowtype;
  p private.objective_plan_revisions%rowtype;
  receipt private.objective_intake_revisions%rowtype;
  method text;
  result jsonb;
  src jsonb;
  observed jsonb;
  expected jsonb;
  target text;
  pos integer:=0;
begin
  if a is null or private.job_actor_allowed(p_workspace,a) is not true
     or private.workspace_feature_allowed(p_workspace,'knowledge') is not true then
    raise exception 'Workspace unavailable' using errcode='42501';
  end if;
  select * into i from private.objective_intakes where id=p_id and workspace_id=p_workspace and actor_id=a for update;
  if not found or i.cancelled_at is not null or i.erased_at is not null or i.expires_at<=clock_timestamp()
     or i.admitted_proposal is not null or p_request is null then
    raise exception 'Objective unavailable' using errcode='23505';
  end if;
  select * into p from private.objective_plan_revisions where objective_id=p_id and proposal_id=p_proposal
    and intake_version=p_version and digest=p_digest and decision is null and plan is not null;
  if not found then raise exception 'Review current proposal' using errcode='23505'; end if;
  select * into receipt from private.objective_intake_revisions where objective_id=p_id and request_id=p_request;
  if found then
    if receipt.compaction_proposal is distinct from p_proposal or receipt.previous_version<>p_version
       or i.version<>p_version+1 or (p_sources is not null and p_sources is distinct from i.intake->'sources') then
      raise exception 'Revision identity changed' using errcode='23505';
    end if;
    result:=public.objective_intake(p_workspace,p_id,'read',null,null,null);
  else
    method:=p.plan#>>'{compaction,method}';
    -- A source change resets answers. Leave room to clarify them together.
    if i.version<>p_version or (i.version>=14 and cardinality(i.clarification_ids)>0) or p.revision>=8 or exists(select from private.objective_plan_revisions newer
        where newer.objective_id=p_id and newer.revision>p.revision)
      or p.plan#>'{compaction,requires_revision}' is distinct from 'true'::jsonb
      or coalesce(method,'') not in ('complete_local_groups_v1','utf8_prefix_review_v1')
      or jsonb_typeof(p_sources) is distinct from 'array' or jsonb_array_length(p_sources) not between 1 and 12
      or jsonb_array_length(p_sources) is distinct from jsonb_array_length(i.intake->'sources')
      or jsonb_array_length(p_sources) is distinct from jsonb_array_length(p.plan->'sources')
      or p_sources=i.intake->'sources' then
      raise exception 'Stale or incomplete source revision' using errcode='23505';
    end if;
    for src in select value from jsonb_array_elements(i.intake->'sources') loop
      observed:=p.plan->'sources'->pos;
      if coalesce(src->>'kind','') not in ('document','memory')
        or observed->>'state' is distinct from 'retained_exact_reference'
        or jsonb_strip_nulls(observed-array['state','suggestion','encoded_bytes','characters']) is distinct from src then
        raise exception 'Source identity changed' using errcode='23505';
      end if;
      expected:=src;
      if method='complete_local_groups_v1' then
        target:=(select g->>'assigned_to' from jsonb_array_elements(p.plan#>'{compaction,groups}') g
                 where g->'positions' @> jsonb_build_array(pos+1));
        if src ?| array['assigned_to','excerpt'] or coalesce(target,'') !~ '^work_([1-9]|10|11)$'
          or i.intake->'deliverables'->(substring(target from 6)::int)->'required' is distinct from 'true'::jsonb then
          raise exception 'Missing required local output' using errcode='23505';
        end if;
        expected:=src||jsonb_build_object('assigned_to',target);
      elsif observed ? 'suggestion' then
        if src ? 'excerpt' or observed#>'{suggestion,start}' is distinct from '0'::jsonb
          or coalesce(observed#>>'{suggestion,end}','') !~ '^[1-9][0-9]{0,3}$'
          or (observed#>>'{suggestion,end}')::integer>1050
          or (observed#>>'{suggestion,end}')::integer>=coalesce((observed->>'characters')::integer,0)
          or coalesce(observed#>>'{suggestion,digest}','') !~ '^[0-9a-f]{64}$' then
          raise exception 'Invalid excerpt' using errcode='22023';
        end if;
        expected:=src||jsonb_build_object('excerpt',observed->'suggestion');
      end if;
      if p_sources->pos is distinct from expected then raise exception 'Evidence edit changed' using errcode='23505'; end if;
      pos:=pos+1;
    end loop;
    result:=public.objective_intake(p_workspace,p_id,'revise',
      jsonb_set(i.intake,'{sources}',p_sources),p_request,p_version);
    update private.objective_intake_revisions set compaction_proposal=p_proposal
      where objective_id=p_id and request_id=p_request and previous_version=p_version;
    if not found then raise exception 'Revision receipt unavailable' using errcode='23505'; end if;
  end if;
  return result||jsonb_build_object('compaction_proposal',p_proposal,'compaction_request',p_request,
                                    'execution_authorized',false);
end $$;
revoke all on function public.objective_apply_compaction(uuid,uuid,integer,uuid,text,uuid,jsonb)
  from public,anon,authenticated,service_role;
grant execute on function public.objective_apply_compaction(uuid,uuid,integer,uuid,text,uuid,jsonb) to authenticated;

-- Project receipt metadata only while the caller can see the original plan.
alter function public.objective_plan_review(uuid,uuid,text,uuid,integer,jsonb,text) rename to objective_review_before_compaction;
alter function public.objective_review_before_compaction(uuid,uuid,text,uuid,integer,jsonb,text) set schema private;
revoke all on function private.objective_review_before_compaction(uuid,uuid,text,uuid,integer,jsonb,text)
  from public,anon,authenticated,service_role;
create function public.objective_plan_review(p_workspace uuid,p_id uuid,p_operation text,p_proposal uuid,
  p_version integer,p_plan jsonb,p_digest text) returns jsonb language plpgsql security definer set search_path='' as $$
declare result jsonb; entries jsonb; editable boolean;
begin
  result:=private.objective_review_before_compaction(p_workspace,p_id,p_operation,p_proposal,p_version,p_plan,p_digest);
  select i.version<15 and (i.version<14 or cardinality(i.clarification_ids)=0) and i.admitted_proposal is null and i.cancelled_at is null and i.erased_at is null
    and i.expires_at>clock_timestamp() and private.workspace_feature_allowed(p_workspace,'knowledge')
    and (select count(*) from private.objective_intake_revisions where objective_id=p_id)<6
    into editable from private.objective_intakes i where i.id=p_id and i.workspace_id=p_workspace and i.actor_id=auth.uid();
  select coalesce(jsonb_agg(e.value||case
      when e.value->'plan'->'compaction' is null then '{}'::jsonb
      when r.request_id is not null then jsonb_build_object('applied_version',r.previous_version+1)
      when editable and e.value->>'state'='awaiting_review' and (e.value->>'revision')::integer<8
        then '{"can_compact":true}'::jsonb
      else '{}'::jsonb end order by e.ordinality),'[]'::jsonb)
    into entries from jsonb_array_elements(result->'proposals') with ordinality e
    left join private.objective_intake_revisions r on r.objective_id=p_id and r.compaction_proposal=(e.value->>'id')::uuid;
  return jsonb_set(result,'{proposals}',entries);
end $$;
revoke all on function public.objective_plan_review(uuid,uuid,text,uuid,integer,jsonb,text)
  from public,anon,authenticated,service_role;
grant execute on function public.objective_plan_review(uuid,uuid,text,uuid,integer,jsonb,text) to authenticated;
commit;
