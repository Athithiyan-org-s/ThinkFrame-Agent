-- Unit 104. Use the existing graph revision and media admission transactions.
begin;

-- A confirmed failed execution consumes its attempt and processing budget.
-- This state records settlement without releasing those charges or publishing
-- an artifact. Existing storage erasure remains independently accounted for.
alter table private.route_legs drop constraint route_legs_media_reservation_state_check;
alter table private.route_legs add constraint route_legs_media_reservation_state_check
  check (media_reservation_state in (
    'none','reserved','released','published','unresolved','settled_without_publication'));

create function private.graph_neural_release_evidence(p_job uuid,p_root uuid,p_node text)
returns jsonb language sql stable security definer set search_path='' as $body$
  with dispatches as (
    select h.dispatch_id,h.fence,h.worker_id,h.kind,
      r.binding,r.receipt_id,r.receipt_body::jsonb as primary_body,
      s.invocation_id,s.receipt_id as speech_receipt_id,s.receipt_body::jsonb as speech_body,
      h.released_at as primary_released_at,s.released_at as speech_released_at,
      d.id as decision_id,
      a.attempt as invocation_attempt,c.ordinal,c.input_sha256,c.sha256 as checkpoint_output,
      c.state as checkpoint_state,
      coalesce(a.state='reconciled',c.state in ('published','interrupted'),false) as classified
    from private.neural_compute_holds h
    left join private.neural_supervisor_releases r on r.dispatch_id=h.dispatch_id
    left join private.neural_delegated_speech_holds s on s.dispatch_id=h.dispatch_id
    left join private.neural_release_decisions d on d.dispatch_id=h.dispatch_id and d.decision='confirm_release'
      and d.job_id=h.job_id and d.fence=h.fence and d.device=h.device
      and d.primary_receipt_id=r.receipt_id and d.speech_receipt_id is not distinct from s.receipt_id
    left join private.neural_invocation_attempts a on a.dispatch_id=h.dispatch_id and a.job_id=h.job_id
      and a.fence=h.fence and a.worker_id=h.worker_id
    left join private.neural_media_chunk_attempts c on c.id=h.dispatch_id and c.job_id=h.job_id
      and c.fence=h.fence and c.worker_id=h.worker_id
    where h.job_id=p_job
  )
  select case when count(*) between 1 and 60 and bool_and(coalesce(
      classified and primary_released_at is not null and receipt_id is not null
      and (decision_id is not null or checkpoint_state='published')
      and binding->>'root_id'=p_root::text and binding->>'node'=p_node
      and binding->>'job_id'=p_job::text and binding->>'worker_id'=worker_id::text
      and binding->>'fence'=fence::text and binding->>'dispatch_id'=dispatch_id::text
      and (kind<>'checkpoint' or (binding#>>'{allocation,checkpoint,ordinal}'=ordinal::text
        and binding#>>'{allocation,checkpoint,input_sha256}'=input_sha256))
      and ((invocation_id is null and binding#>'{allocation,speech}' is null)
        or (invocation_id is not null and speech_receipt_id is not null and speech_released_at is not null))
      and not exists(select 1 from private.neural_media_chunk_attempts c
        where c.job_id=p_job and not exists(select 1 from private.neural_compute_holds h where h.dispatch_id=c.id))
      and not exists(select 1 from private.neural_invocation_attempts a
        where a.job_id=p_job and not exists(select 1 from private.neural_compute_holds h where h.dispatch_id=a.dispatch_id))
      and (checkpoint_state is distinct from 'published'
        or primary_body->>'output_sha256'=checkpoint_output),false))
    then jsonb_agg(jsonb_build_object(
      'dispatch_id',dispatch_id,'fence',fence,'attempt',binding->'attempt',
      'ordinal',ordinal,'input_sha256',input_sha256,'request_sha256',binding->>'request_sha256',
      'graph_digest',binding->>'graph_digest','graph_revision',binding->'graph_revision',
      'receipt_id',receipt_id,'speech_receipt_id',speech_receipt_id,'decision_id',decision_id,
      'outcome',primary_body->>'outcome','speech_outcome',speech_body->>'outcome',
      'checkpoint_state',checkpoint_state,'checkpoint_output_sha256',checkpoint_output)
      order by ordinal nulls first,dispatch_id) end
  from dispatches
$body$;
revoke all on function private.graph_neural_release_evidence(uuid,uuid,text)
  from public,anon,authenticated,service_role;

-- Keep settlement out of the receipt import transaction. The existing root
-- reconciler owns the budget lock and applies its established storage rules.
alter function private.reconcile_graph_media_holds(uuid) rename to reconcile_graph_media_before_neural_release;
revoke all on function private.reconcile_graph_media_before_neural_release(uuid)
  from public,anon,authenticated,service_role;
create function private.reconcile_graph_media_holds(p_root uuid) returns void
language plpgsql security definer set search_path='' as $body$
begin
  perform private.reconcile_graph_media_before_neural_release(p_root);
  update private.route_legs l
    set media_reservation_state='settled_without_publication',
      media_settlement_fence=j.fence,media_settled_at=coalesce(l.media_settled_at,clock_timestamp())
    from private.durable_jobs j
    where l.root_id=p_root and j.id=l.id and j.kind='neural_media'
      and j.state in ('failed','cancelled','reconciliation_required') and j.finished_at is not null
      and j.result is null and l.media_reservation_state='unresolved' and l.media_receipt_sha256 is null
      and not exists(select 1 from private.neural_media n where n.id=l.id and n.artifact is not null)
      and private.graph_neural_release_evidence(l.id,p_root,l.graph_node) is not null;
end
$body$;
revoke all on function private.reconcile_graph_media_holds(uuid) from public,anon,authenticated,service_role;

create function private.preserve_graph_neural_settlement() returns trigger
language plpgsql set search_path='' as $body$
begin
  if old.media_reservation_state='settled_without_publication' then
    if new.media_receipt_sha256 is not null or new.media_output_bytes is distinct from old.media_output_bytes then
      raise exception 'Settled failed media cannot publish' using errcode='23505';
    end if;
    -- Storage erasure may update its own timestamp after settlement.
    new.media_reservation_state:=old.media_reservation_state;
    new.media_settled_at:=old.media_settled_at;
    new.media_settlement_fence:=old.media_settlement_fence;
  end if;
  return new;
end
$body$;
revoke all on function private.preserve_graph_neural_settlement() from public,anon,authenticated,service_role;
create trigger preserve_graph_neural_settlement before update on private.route_legs
  for each row execute function private.preserve_graph_neural_settlement();

-- Read the actual retained grant, operation, reservations and evidence. Never
-- include the source path, prompt, signed payload or raw artifact in previews.
create function private.graph_neural_replacement_evidence(p_root uuid,p_node text,p_workspace uuid,p_actor uuid)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare root private.route_roots%rowtype; leg private.route_legs%rowtype;
  prior private.durable_jobs%rowtype; media private.neural_media%rowtype;
  grant_row jsonb; definition jsonb; source_snapshot jsonb; evidence jsonb; reservation jsonb;
  capacity jsonb; completion integer;
begin
  select r.* into root from private.route_roots r join private.durable_jobs j on j.id=r.root_id
    where r.root_id=p_root and j.workspace_id=p_workspace and j.actor_id=p_actor
      and r.graph_requested and r.stopped_at is null and r.expires_at>clock_timestamp();
  if root.root_id is null or root.revision>=16 or not private.job_actor_allowed(p_workspace,p_actor) then return null; end if;
  select * into leg from private.route_legs where root_id=p_root and graph_node=p_node;
  select * into prior from private.durable_jobs where id=leg.id and workspace_id=p_workspace and actor_id=p_actor
    and kind='neural_media' and state in ('failed','cancelled','reconciliation_required') and result is null;
  select * into media from private.neural_media where id=prior.id and expires_at>clock_timestamp() and artifact is null;
  if media.id is null or leg.media_reservation_state not in ('settled_without_publication','released')
    or not private.entitlement_job_allowed(p_workspace,'neural_media',prior.id,true) then return null; end if;
  grant_row:=private.graph_media_grant(p_root,p_node,prior.id);
  select value into definition from jsonb_array_elements(root.graph_plan->'tasks') where value->>'id'=p_node;
  reservation:=grant_row->'resource_reservation';
  completion:=coalesce((grant_row->>'completion_seconds')::integer,(grant_row->>'seconds')::integer);
  if definition->>'action' is distinct from 'media' or grant_row->>'payload_erased_at' is not null
    or grant_row->>'graph_digest' is distinct from root.graph_digest or reservation is null
    or completion is null or root.expires_at<=clock_timestamp()+make_interval(secs=>completion)
    or root.graph_media_requests_reserved+1>root.graph_media_request_limit
    or root.graph_media_wall_seconds_reserved+(reservation->>'wall_seconds')::integer>root.graph_media_wall_seconds_limit
    or root.graph_media_cpu_seconds_reserved+(reservation->>'cpu_seconds')::integer>root.graph_media_cpu_seconds_limit
    or root.graph_media_storage_bytes_reserved+(reservation->>'storage_bytes')::integer>root.graph_media_storage_bytes_limit
    or grant_row#>'{selection,route}' is distinct from media.route then return null; end if;
  if leg.media_reservation_state='released' then
    if prior.effect_started_at is not null or exists(select 1 from private.neural_compute_holds where job_id=prior.id)
      or exists(select 1 from private.neural_media_chunk_attempts where job_id=prior.id) then return null; end if;
    evidence:='[]'::jsonb;
  else
    evidence:=private.graph_neural_release_evidence(prior.id,p_root,p_node);
    if evidence is null or exists(select 1 from jsonb_array_elements(evidence) item
      where item->>'graph_digest' is distinct from root.graph_digest
        or item->>'graph_revision' is distinct from root.graph_revision::text
        or item->>'checkpoint_state'='published') then return null; end if;
  end if;
  begin
    source_snapshot:=private.graph_media_sources(p_workspace,p_actor,definition,grant_row->>'source_token',
      grant_row->>'caption_source_token');
  exception when sqlstate '42501' or sqlstate '22023' then return null;
  end;
  if source_snapshot->'source' is distinct from grant_row#>'{selection,source}'
    or source_snapshot->'caption_source' is distinct from grant_row#>'{selection,caption}' then return null; end if;
  capacity:=public.compute_availability(p_workspace);
  if capacity->'denied' ? 'neural_media' or not exists(
    select 1 from jsonb_array_elements(capacity->'listeners') listener
    where listener->'route'=media.route and listener->'policy_allowed'='true'::jsonb
      and listener->'available'='true'::jsonb) then return null; end if;
  if media.route->>'family' in ('speech-caption-srt','speech-caption-vtt','video-understanding')
    and (exists(select 1 from private.neural_delegated_speech_holds h where h.released_at is null)
      or exists(select 1 from private.neural_compute_holds h where h.device='cpu' and h.released_at is null)
      or exists(select 1 from private.compute_allocations c join private.durable_jobs j on j.id=c.job_id
        and j.fence=c.fence where c.device='cpu' and j.state='running' and j.lease_until>clock_timestamp())
      or exists(select 1 from private.durable_jobs j where j.kind='local_speech' and j.state='running')) then
    return null;
  end if;
  return jsonb_build_object('previous_job',prior.id,'previous_attempt',prior.attempt,
    'previous_fence',prior.fence,'previous_state',prior.state,'previous_graph_revision',root.graph_revision,
    'previous_graph_digest',root.graph_digest,'previous_node',p_node,
    'previous_grant_digest',grant_row->>'grant_digest','previous_review_digest',grant_row->>'review_digest',
    'definition_digest',private.graph_media_payload_digest(definition-'id'),
    'selection_digest',private.graph_media_payload_digest(grant_row->'selection'),
    'source_sha256',grant_row#>'{selection,source_sha256}',
    'caption_sha256',grant_row#>'{selection,caption_sha256}',
    'resource_reservation',reservation,'completion_seconds',completion,'dispatches',evidence,
    'reservation_state',leg.media_reservation_state);
end
$body$;
revoke all on function private.graph_neural_replacement_evidence(uuid,text,uuid,uuid)
  from public,anon,authenticated,service_role;

create or replace function private.graph_revision_job_unresolved(p_id uuid)
returns boolean language sql stable security definer set search_path='' as $body$
  select exists(select 1 from private.neural_compute_holds h where h.job_id=p_id
      and private.neural_hold_requires_reconciliation(h.dispatch_id))
    or exists(select 1 from private.durable_jobs j where j.id=p_id and (
    j.state='reconciliation_required' and not exists(select 1 from private.route_legs l
      where l.id=j.id and l.media_reservation_state='settled_without_publication')
    or exists(select 1 from private.local_prompt_reservations p where p.run_id=j.id and (
      p.dispatch_state='uncertain' or p.dispatch_state='dispatched' and (
        j.state not in ('queued','running') or (p.worker_id,p.fence) is distinct from (j.worker_id,j.fence))))
    or private.graph_gemini_request_unresolved(j.id)
    or exists(select 1 from private.gemini_chat_runs g where g.objective_root_id=j.id
      and private.graph_gemini_request_unresolved(g.id))
    or exists(select 1 from private.objective_dispatches d where d.root=j.id
      and private.graph_gemini_request_unresolved(d.child))
    or exists(select 1 from private.route_legs l where l.id=j.id and (
      l.media_reservation_state='unresolved'
      or l.media_reservation_state='reserved' and j.state not in ('queued','running')))
    or exists(select 1 from private.neural_media_chunk_attempts a where a.job_id=j.id
      and a.process_released_at is null and not exists(select 1 from private.route_legs l
        where l.id=j.id and l.media_reservation_state='settled_without_publication') and (
        a.state='interrupted' or j.state not in ('queued','running')
        or (a.worker_id,a.fence) is distinct from (j.worker_id,j.fence)))))
$body$;
revoke all on function private.graph_revision_job_unresolved(uuid) from public,anon,authenticated,service_role;


alter function private.graph_adaptation_observation(uuid,uuid,uuid,jsonb)
  rename to graph_adaptation_before_neural_replacement;
revoke all on function private.graph_adaptation_before_neural_replacement(uuid,uuid,uuid,jsonb)
  from public,anon,authenticated,service_role;
create function private.graph_adaptation_observation(p_workspace uuid,p_actor uuid,p_root uuid,p_graph jsonb)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare result jsonb; eligible jsonb;
begin
  result:=private.graph_adaptation_before_neural_replacement(p_workspace,p_actor,p_root,p_graph);
  select jsonb_object_agg(n->>'id',evidence) into eligible
    from jsonb_array_elements(p_graph->'nodes') n
    cross join lateral (select private.graph_neural_replacement_evidence(p_root,n->>'id',p_workspace,p_actor) as evidence) e
    where n->>'action'='media' and n->>'job_id' is not null and evidence is not null;
  if eligible is null then return result; end if;
  result:=(result-'digest')||jsonb_build_object('neural_replacements',eligible);
  return result||jsonb_build_object('digest',private.graph_model_payload_digest(result));
end
$body$;
revoke all on function private.graph_adaptation_observation(uuid,uuid,uuid,jsonb)
  from public,anon,authenticated,service_role;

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
  prior_final_after jsonb; new_final_after jsonb; replacement record; next_node jsonb;
  prior_neural jsonb; neural_replacements jsonb:='{}'::jsonb;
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
  if graph->>'synthesis_output_limited'='true' then
    if p_reason<>'owner_revision' or new_final_id=prior_final_id
      or p_replacements<>jsonb_build_object(prior_final_id,new_final_id)
      or (p_plan->'tasks')-(-1) is distinct from (tree.graph_plan->'tasks')-(-1)
      or (p_plan->'tasks'-> -1)-array['id','max_output'] is distinct from
         (tree.graph_plan->'tasks'-> -1)-array['id','max_output']
      or observation->'activation_blockers'<>'[]'::jsonb then
      raise exception 'Only an explicit final continuation is available' using errcode='42501';
    end if;
  elsif p_replacements ? prior_final_id then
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
  for replacement in select key,value from jsonb_each_text(p_replacements) loop
    select value into previous from jsonb_array_elements(tree.graph_plan->'tasks') where value->>'id'=replacement.key;
    select value into next_node from jsonb_array_elements(p_plan->'tasks') where value->>'id'=replacement.value;
    if previous->>'action'='media' and exists(select 1 from private.route_legs l
        where l.root_id=p_root and l.graph_node=replacement.key) then
      prior_neural:=observation#>array['neural_replacements',replacement.key];
      if p_reason<>'owner_revision' or prior_neural is null
        or (previous-'id') is distinct from (next_node-'id') then
        raise exception 'Exact owner-reviewed media successor and authenticated release required' using errcode='42501';
      end if;
      neural_replacements:=neural_replacements||jsonb_build_object(replacement.value,
        prior_neural||jsonb_build_object('successor_node',replacement.value,'successor_revision',p_revision+1,
          'reason',p_reason));
    elsif previous->>'action'='media' and exists(select 1 from jsonb_array_elements(tree.graph_attempt_tombstones) t
        where t->>'node'=replacement.key) then
      raise exception 'Erased media cannot be used as a replacement source' using errcode='42501';
    end if;
  end loop;
  -- An equivalent fresh media node cannot bypass successor lineage by
  -- omitting a mapping to a retained attempted definition.
  if exists(select 1 from jsonb_array_elements(p_plan->'tasks') n
    cross join lateral jsonb_array_elements(tree.graph_revisions) revision
    cross join lateral jsonb_array_elements(revision->'plan'->'tasks') old
    where added ? (n->>'id') and n->>'action'='media' and old->>'action'='media'
      and (n->'family',n->'prompt',n->'seed')=(old->'family',old->'prompt',old->'seed')
      and (exists(select 1 from private.route_legs l where l.root_id=p_root and l.graph_node=old->>'id')
        or exists(select 1 from jsonb_array_elements(tree.graph_attempt_tombstones) t where t->>'node'=old->>'id'))
      and not neural_replacements ? (n->>'id')) then
    raise exception 'Reviewed media replacement lineage required' using errcode='42501';
  end if;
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
  if graph->>'synthesis_output_limited'='true' then
    proposal:=proposal||jsonb_build_object('continuation',jsonb_build_object(
      'node',prior_final_id,'receipt',private.synthesis_part(p_workspace,actor,p_root,prior_final_id)-'text',
      'limit',tree.graph_plan->'tasks'-> -1->'max_output','classification','partially_completed',
      'successor',new_final_id,'identity',proposal_id));
  end if;
  if neural_replacements<>'{}'::jsonb then
    proposal:=proposal||jsonb_build_object('neural_replacements',neural_replacements);
  end if;
  proposal_digest:=private.graph_model_payload_digest(proposal);
  proposal:=proposal||jsonb_build_object('digest',proposal_digest);
  if octet_length((tree.graph_proposals||jsonb_build_array(proposal))::text)>524288 then
    raise exception 'Objective proposal storage capacity reached' using errcode='22023'; end if;
  update private.route_roots set graph_proposals=graph_proposals||jsonb_build_array(proposal) where root_id=p_root;
  return proposal||jsonb_build_object('status','review_required');
end
$body$;

-- Tie fresh operation review to the accepted successor and original inputs.
-- The existing grant/admission checks still own current authority, resource
-- ceilings, deadlines and the atomic attempt/reservation creation.
create function private.check_graph_neural_successor_grant() returns trigger
language plpgsql security definer set search_path='' as $body$
declare grant_row jsonb; lineage jsonb;
begin
  for grant_row in select value from jsonb_array_elements(new.graph_authorizations) g
    where g->>'action'='media' and g->>'graph_digest'=new.graph_digest
      and g->>'revoked_at' is null and g->>'payload_erased_at' is null
      and not exists(select 1 from jsonb_array_elements(old.graph_authorizations) prior
        where prior->>'request_id'=g->>'request_id' and prior->>'grant_digest'=g->>'grant_digest')
  loop
    select r#>array['neural_replacements',grant_row->>'node'] into lineage
      from jsonb_array_elements(new.graph_revisions) r
      where r->'neural_replacements' ? (grant_row->>'node');
    if lineage is not null and (
      grant_row->>'request_id'=lineage->>'previous_job'
      or grant_row->>'grant_digest'=lineage->>'previous_grant_digest'
      or private.graph_media_payload_digest(grant_row->'selection') is distinct from lineage->>'selection_digest'
      or grant_row->'resource_reservation' is distinct from lineage->'resource_reservation'
      or coalesce(grant_row->'completion_seconds',grant_row->'seconds') is distinct from lineage->'completion_seconds') then
      raise exception 'Fresh exact media successor authorization required' using errcode='42501';
    end if;
  end loop;
  return new;
end
$body$;
revoke all on function private.check_graph_neural_successor_grant() from public,anon,authenticated,service_role;
create trigger graph_neural_successor_grant before update of graph_authorizations on private.route_roots
  for each row when (old.graph_authorizations is distinct from new.graph_authorizations)
  execute function private.check_graph_neural_successor_grant();

-- Admission lineage survives retention of either job. Unique successor and
-- predecessor bindings prevent concurrent duplicate reservations.
create table private.graph_neural_successor_attempts (
  successor_job uuid primary key,
  previous_job uuid not null unique,
  root_id uuid not null,
  graph_revision integer not null,
  successor_node text not null,
  grant_digest text not null,
  successor_reservation jsonb not null,
  admitted_at timestamptz not null default clock_timestamp(),
  unique (root_id, successor_node),
  check (successor_job<>previous_job)
);
alter table private.graph_neural_successor_attempts enable row level security;
alter table private.graph_neural_successor_attempts force row level security;
revoke all on private.graph_neural_successor_attempts from public,anon,authenticated,service_role;
create function private.record_graph_neural_successor_admission() returns trigger
language plpgsql security definer set search_path='' as $body$
declare tree private.route_roots%rowtype; lineage jsonb; grant_row jsonb; decision_digest text;
begin
  if new.media_reservation_state<>'reserved' or new.graph_node is null then return new; end if;
  if tg_op='UPDATE' and old.media_reservation_state='reserved' then return new; end if;
  select * into tree from private.route_roots where root_id=new.root_id for update;
  select r#>array['neural_replacements',new.graph_node] into lineage
    from jsonb_array_elements(tree.graph_revisions) r where r->'neural_replacements' ? new.graph_node;
  if lineage is null then return new; end if;
  grant_row:=private.graph_media_grant(new.root_id,new.graph_node,new.id);
  select graph_authorization_digest into decision_digest from private.route_decisions where id=new.id;
  if grant_row is null or grant_row->>'graph_digest' is distinct from tree.graph_digest
    or grant_row->>'grant_digest' is distinct from decision_digest
    or private.graph_media_payload_digest(grant_row->'selection') is distinct from lineage->>'selection_digest'
    or grant_row->'resource_reservation' is distinct from lineage->'resource_reservation'
    or private.graph_node_unresolved(new.root_id,lineage->>'previous_node',(lineage->>'previous_job')::uuid)
    or exists(select 1 from private.neural_compute_holds h where h.job_id=(lineage->>'previous_job')::uuid
      and h.released_at is null)
    or exists(select 1 from private.neural_delegated_speech_holds h where h.job_id=(lineage->>'previous_job')::uuid
      and h.released_at is null) then
    raise exception 'Media successor admission evidence changed' using errcode='42501';
  end if;
  insert into private.graph_neural_successor_attempts
    (successor_job,previous_job,root_id,graph_revision,successor_node,grant_digest,successor_reservation)
  values (new.id,(lineage->>'previous_job')::uuid,new.root_id,tree.graph_revision,new.graph_node,decision_digest,
    grant_row->'resource_reservation');
  return new;
end
$body$;
revoke all on function private.record_graph_neural_successor_admission() from public,anon,authenticated,service_role;
create trigger record_graph_neural_successor_admission after insert or update of media_reservation_state on private.route_legs
  for each row execute function private.record_graph_neural_successor_admission();

-- Historical operator decisions also take effect on first scoped review.
-- Settle under the existing root lock before producing the observation digest.
alter function public.read_graph_adaptation(uuid,uuid) rename to read_graph_adaptation_before_neural_release;
alter function public.read_graph_adaptation_before_neural_release(uuid,uuid) set schema private;
revoke all on function private.read_graph_adaptation_before_neural_release(uuid,uuid)
  from public,anon,authenticated,service_role;
create function public.read_graph_adaptation(p_workspace uuid,p_root uuid) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare actor uuid:=auth.uid();
begin
  if actor is not null and private.job_actor_allowed(p_workspace,actor) and exists(
    select 1 from private.durable_jobs root_job join private.route_legs l on l.root_id=root_job.id
    where root_job.id=p_root and root_job.workspace_id=p_workspace and root_job.actor_id=actor
      and l.media_reservation_state in ('reserved','unresolved')
      and private.graph_neural_release_evidence(l.id,p_root,l.graph_node) is not null
  ) then perform private.reconcile_graph_media_holds(p_root); end if;
  return private.read_graph_adaptation_before_neural_release(p_workspace,p_root);
end
$body$;
revoke all on function public.read_graph_adaptation(uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function public.read_graph_adaptation(uuid,uuid) to authenticated;

commit;
