-- Trace what reached a released synthesis, separately from reserved or settled work.
-- Only operation labels, dependency labels and measured counts leave the database.
begin;
alter function public.objective_evidence_usage(uuid,uuid,uuid,text) rename to evidence_before_release_chain;
alter function public.evidence_before_release_chain(uuid,uuid,uuid,text) set schema private;
revoke all on function private.evidence_before_release_chain(uuid,uuid,uuid,text)
  from public,anon,authenticated,service_role;
create function public.objective_evidence_usage(p_workspace uuid,p_id uuid,p_proposal uuid,p_digest text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  result jsonb; a uuid:=auth.uid(); tree private.route_roots%rowtype;
  refs jsonb; assigned jsonb; definition jsonb; target text; job uuid; authorization jsonb;
  proof jsonb; src jsonb; parent jsonb; prompt jsonb; measured jsonb;
  parents jsonb; released jsonb:='{}'; chain jsonb:='[]'; complete boolean;
begin
  result:=private.evidence_before_release_chain(p_workspace,p_id,p_proposal,p_digest);
  if result->>'actor_id' is distinct from a::text or result->>'id' is distinct from p_id::text
    or result->>'proposal_id' is distinct from p_proposal::text or result->>'digest' is distinct from p_digest
    or result#>>'{receipts,0,node}' is null or result#>>'{receipts,0,node}'='root' then return result; end if;
  select i.intake->'sources' into refs from private.objective_intakes i
    where i.workspace_id=p_workspace and i.actor_id=a and i.id=p_id and i.admitted_proposal=p_proposal
      and i.version=(result->>'intake_version')::integer and i.cancelled_at is null and i.erased_at is null
      and i.expires_at>clock_timestamp() for share;
  if not found then return '{}'; end if;
  select * into tree from private.route_roots where root_id=p_id and graph_planner_digest=p_digest
    and graph_requested and expires_at>clock_timestamp() and stopped_at is null for share;
  if not found or private.intake_graph_current(p_workspace,a,p_id,p_digest) is not true then return '{}'; end if;
  proof:=private.route_source(p_workspace,a,p_id);
  if proof->>'digest' is null then return result; end if;
  released:=jsonb_build_object('planner',jsonb_build_object('id',p_id,'digest',proof->>'digest'));
  for definition in select value from jsonb_array_elements(tree.graph_plan->'tasks') loop
    target:=definition->>'id';
    if definition->>'action' is distinct from 'local' or target is null or target !~ '^(work_([1-9]|10|11)|finish)$'
      then return result; end if;
    if private.graph_node_cancelled(p_id,target) is not false then continue; end if;
    select l.id,private.graph_model_grant(p_id,target,l.id),
      jsonb_build_object('input_tokens',pr.input_tokens,'output_tokens',pr.actual_output_tokens,
                         'state',pr.dispatch_state,'output_reserved',pr.output_tokens)
      into job,authorization,measured
      from private.route_legs l join private.durable_jobs j on j.id=l.id and j.kind='local_chat'
        and j.actor_id=a and j.workspace_id=p_workspace and j.state='succeeded' and j.cancel_requested_at is null
      join private.local_ai_runs run on run.id=l.id and run.expires_at>clock_timestamp()
      join private.route_decisions d on d.id=l.id
      join private.local_prompt_reservations pr on pr.run_id=l.id and pr.root_id=p_id and pr.node='answer'
        and pr.dispatch_state='settled' and pr.admission_grant_digest=d.graph_authorization_digest
        and pr.admission_grant_digest=private.graph_model_grant(p_id,target,l.id)->>'grant_digest'
      where l.root_id=p_id and l.graph_node=target;
    if not found or authorization->>'graph_digest' is distinct from tree.graph_digest
      or authorization->>'workspace_id' is distinct from p_workspace::text
      or authorization->>'actor_id' is distinct from a::text
      or authorization->>'action' is distinct from 'local' or authorization->>'revoked_at' is not null
      or authorization->>'definition_digest' is distinct from encode(sha256(convert_to(definition::text,'UTF8')),'hex')
      or jsonb_typeof(authorization->'sources') is distinct from 'array'
      or jsonb_array_length(authorization->'sources') not between 1 and 14 then continue; end if;
    proof:=private.route_source(p_workspace,a,job);
    if proof->>'digest' is null then continue; end if;
    select jsonb_agg(s-'assigned_to' order by pos) into assigned
      from jsonb_array_elements(refs) with ordinality r(s,pos) where s->>'assigned_to'=target;
    if assigned is not null then
      -- A settled child alone cannot prove it received the reviewed reference group.
      begin
        prompt:=(authorization#>>'{selection,prompt}')::jsonb;
      exception when invalid_text_representation then continue;
      end;
      if prompt->>'group_digest' is distinct from private.graph_model_payload_digest(assigned)
        or prompt->>'assigned_evidence' is distinct from
          private.objective_group_context(p_workspace,a,assigned,'')->>'input' then continue; end if;
    end if;
    parents:='[]'; complete:=true;
    for src in select value from jsonb_array_elements(authorization->'sources') loop
      parent:=released->(src->>'node');
      if parent is null or parent->>'id' is distinct from src->>'id' or parent->>'digest' is distinct from src->>'digest'
        or parents ? (src->>'node')
        or (case when definition->'after'='[]'::jsonb then src->>'node'<>'planner'
                 else not (definition->'after' ? (src->>'node')) end) then
        complete:=false; exit;
      end if;
      parents:=parents||jsonb_build_array(src->>'node');
    end loop;
    if not complete then continue; end if;
    released:=released||jsonb_build_object(target,jsonb_build_object('id',job,'digest',proof->>'digest'));
    chain:=chain||jsonb_build_array(jsonb_build_object('node',target,'parents',parents,'prompt',measured));
  end loop;
  return result||jsonb_build_object('release_chain',chain);
end $$;
revoke all on function public.objective_evidence_usage(uuid,uuid,uuid,text)
  from public,anon,authenticated,service_role;
grant execute on function public.objective_evidence_usage(uuid,uuid,uuid,text) to authenticated;
commit;
