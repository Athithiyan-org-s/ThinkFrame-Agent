-- Unit 111. Record an owner's exact rejection without mutating the proposal.
begin;
create table private.graph_neural_proposal_rejections (
  root_id uuid not null references private.route_roots(root_id) on delete cascade,
  proposal_id uuid not null,
  proposal_digest text not null check(proposal_digest ~ '^[a-f0-9]{64}$'),
  rejected_at timestamptz not null default clock_timestamp(),
  primary key (root_id,proposal_id)
);
alter table private.graph_neural_proposal_rejections enable row level security;
alter table private.graph_neural_proposal_rejections force row level security;
revoke all on private.graph_neural_proposal_rejections from public,anon,authenticated,service_role;

create function public.reject_graph_neural_revision(p_workspace uuid,p_root uuid,p_graph_digest text,
  p_proposal uuid,p_proposal_digest text,p_consent boolean)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare actor uuid:=auth.uid(); tree private.route_roots%rowtype; proposal jsonb;
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor) or p_consent is distinct from true then
    raise exception 'Exact proposal rejection required' using errcode='42501';
  end if;
  select r.* into tree from private.route_roots r join private.durable_jobs j on j.id=r.root_id
    where r.root_id=p_root and j.workspace_id=p_workspace and j.actor_id=actor
      and r.graph_digest=p_graph_digest and r.stopped_at is null and r.expires_at>clock_timestamp() for update of r;
  if not found then raise exception 'Current proposal scope unavailable' using errcode='42501'; end if;
  select value into proposal from jsonb_array_elements(tree.graph_proposals) where value->>'id'=p_proposal::text;
  if proposal is null or proposal->>'digest' is distinct from p_proposal_digest
    or proposal->>'previous_graph_digest' is distinct from p_graph_digest
    or proposal->>'payload_erased_at' is not null or (proposal->>'expires_at')::timestamptz<=clock_timestamp()
    or coalesce(proposal->'neural_replacements','{}'::jsonb)='{}'::jsonb
    or exists(select 1 from jsonb_array_elements(tree.graph_revisions) r where r->>'proposal_id'=p_proposal::text)
  then raise exception 'Reviewable neural replacement proposal unavailable' using errcode='40001'; end if;
  insert into private.graph_neural_proposal_rejections(root_id,proposal_id,proposal_digest)
    values(p_root,p_proposal,p_proposal_digest) on conflict(root_id,proposal_id) do nothing;
  if found then
    perform private.record_graph_audit_event(p_workspace,actor,'graph.neural_revision_rejected',
      jsonb_build_object('root_id',p_root,'graph_digest',p_graph_digest,'graph_revision',tree.graph_revision,
        'proposal_id',p_proposal,'proposal_digest',p_proposal_digest));
  end if;
  return jsonb_build_object('workspace_id',p_workspace,'actor_id',actor,'id',p_root,'operation','reject_revision',
    'state','rejected','graph_revision',tree.graph_revision,'graph_digest',tree.graph_digest,
    'proposal_id',p_proposal,'proposal_digest',p_proposal_digest,'execution_authorized',false);
end
$body$;
revoke all on function public.reject_graph_neural_revision(uuid,uuid,text,uuid,text,boolean)
  from public,anon,authenticated,service_role;
grant execute on function public.reject_graph_neural_revision(uuid,uuid,text,uuid,text,boolean) to authenticated;

alter function public.accept_graph_revision(uuid,uuid,text,uuid,text,boolean)
  rename to accept_graph_revision_before_neural_rejection;
alter function public.accept_graph_revision_before_neural_rejection(uuid,uuid,text,uuid,text,boolean) set schema private;
revoke all on function private.accept_graph_revision_before_neural_rejection(uuid,uuid,text,uuid,text,boolean)
  from public,anon,authenticated,service_role;
create function public.accept_graph_revision(p_workspace uuid,p_root uuid,p_graph_digest text,
  p_proposal uuid,p_proposal_digest text,p_consent boolean) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare actor uuid:=auth.uid();
begin
  if actor is not null and private.job_actor_allowed(p_workspace,actor) then
    perform 1 from private.route_roots r join private.durable_jobs j on j.id=r.root_id
      where r.root_id=p_root and j.workspace_id=p_workspace and j.actor_id=actor for update of r;
    if found and exists(select 1 from private.graph_neural_proposal_rejections d
        where d.root_id=p_root and d.proposal_id=p_proposal) then
      raise exception 'Owner rejected this immutable proposal' using errcode='40001';
    end if;
  end if;
  return private.accept_graph_revision_before_neural_rejection(p_workspace,p_root,p_graph_digest,
    p_proposal,p_proposal_digest,p_consent);
end
$body$;
revoke all on function public.accept_graph_revision(uuid,uuid,text,uuid,text,boolean)
  from public,anon,authenticated,service_role;
grant execute on function public.accept_graph_revision(uuid,uuid,text,uuid,text,boolean) to authenticated;

alter function public.read_graph_adaptation(uuid,uuid) rename to read_graph_adaptation_before_neural_rejection;
alter function public.read_graph_adaptation_before_neural_rejection(uuid,uuid) set schema private;
revoke all on function private.read_graph_adaptation_before_neural_rejection(uuid,uuid)
  from public,anon,authenticated,service_role;
create function public.read_graph_adaptation(p_workspace uuid,p_root uuid) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare snapshot jsonb; proposals jsonb;
begin
  snapshot:=private.read_graph_adaptation_before_neural_rejection(p_workspace,p_root);
  if snapshot->>'state' is distinct from 'bound' then return snapshot; end if;
  select coalesce(jsonb_agg(case when rejection.proposal_id is null then proposal
    else proposal||jsonb_build_object('status','rejected','rejected_at',rejection.rejected_at) end order by ordinal),'[]'::jsonb)
  into proposals from jsonb_array_elements(snapshot->'proposals') with ordinality g(proposal,ordinal)
  left join private.graph_neural_proposal_rejections rejection
    on rejection.root_id=p_root and rejection.proposal_id::text=proposal->>'id';
  return jsonb_set(snapshot,'{proposals}',proposals);
end
$body$;
revoke all on function public.read_graph_adaptation(uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function public.read_graph_adaptation(uuid,uuid) to authenticated;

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
      and (p->>'expires_at')::timestamptz>stamp
      and not exists(select 1 from private.graph_neural_proposal_rejections d
        where d.root_id=p_root and d.proposal_id::text=p->>'id') limit 1;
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

create or replace function private.neural_replacement_blocker(p_job uuid)
returns text language plpgsql security definer set search_path='' as $body$
declare j private.durable_jobs%rowtype; n private.neural_media%rowtype;
  l private.route_legs%rowtype; root private.route_roots%rowtype;
  g jsonb; resources jsonb; definition jsonb; sources jsonb;
  known_binding boolean; expected_device text;
begin
  select * into j from private.durable_jobs where id=p_job and kind='neural_media';
  if j.id is not null and j.state not in ('failed','cancelled','reconciliation_required') then return null; end if;
  if exists(select 1 from private.neural_replacement_lineage where previous_job=p_job)
    or exists(select 1 from private.graph_neural_successor_attempts where previous_job=p_job) then return null; end if;
  if exists(select 1 from private.neural_compute_holds h
    left join private.neural_supervisor_releases r using(dispatch_id)
    where h.job_id=p_job and r.receipt_id is null and (r.dispatch_id is null or h.released_at is not null)) then
    return 'missing_release_receipt';
  end if;
  if exists(select 1 from private.neural_compute_holds where job_id=p_job and released_at is null) then
    return 'primary_hold';
  end if;
  if exists(select 1 from private.neural_delegated_speech_holds where job_id=p_job and released_at is null) then
    return 'delegated_hold';
  end if;
  if j.id is null then return 'evaluation_unavailable'; end if;
  select * into n from private.neural_media where id=p_job and expires_at>clock_timestamp() and artifact is null;
  if n.id is null then return 'source_not_retained'; end if;
  if not private.job_actor_allowed(j.workspace_id,j.actor_id)
    or not private.entitlement_job_allowed(j.workspace_id,'neural_media',p_job,true) then
    return 'entitlement_restricted';
  end if;
  select * into l from private.route_legs where id=p_job and graph_node is not null;
  select exists(select 1 from private.neural_supervisor_releases where binding->>'job_id'=p_job::text
      and binding->>'root_id' is not null) into known_binding;
  if l.id is not null then
    select * into root from private.route_roots where root_id=l.root_id;
    g:=private.graph_media_grant(l.root_id,l.graph_node,p_job);
    if root.root_id is null or root.graph_digest is distinct from g->>'graph_digest' then
      return 'stale_graph_revision';
    end if;
    if root.stopped_at is not null or g->>'payload_erased_at' is not null then return 'authorization_unavailable'; end if;
    if l.media_reservation_state not in ('settled_without_publication','released')
      and private.graph_neural_release_evidence(p_job,l.root_id,l.graph_node) is null then
      return 'uncertain_execution';
    end if;
    if g->'resource_reservation' is null then return 'evaluation_unavailable'; end if;
    resources:=g->'resource_reservation';
    if root.revision>=16 or root.graph_media_requests_reserved+1>root.graph_media_request_limit
      or root.graph_media_wall_seconds_reserved+(resources->>'wall_seconds')::integer>root.graph_media_wall_seconds_limit
      or root.graph_media_cpu_seconds_reserved+(resources->>'cpu_seconds')::integer>root.graph_media_cpu_seconds_limit
      or root.graph_media_storage_bytes_reserved+(resources->>'storage_bytes')::integer>root.graph_media_storage_bytes_limit then
      return 'insufficient_budget';
    end if;
    if root.expires_at<=clock_timestamp()+make_interval(secs=>coalesce(
        (g->>'completion_seconds')::integer,(g->>'seconds')::integer)) then
      return 'authorization_unavailable';
    end if;
    select value into definition from jsonb_array_elements(root.graph_plan->'tasks') where value->>'id'=l.graph_node;
    if definition is null then return 'stale_graph_revision'; end if;
    begin
      sources:=private.graph_media_sources(j.workspace_id,j.actor_id,definition,g->>'source_token',g->>'caption_source_token');
    exception when sqlstate '42501' or sqlstate '22023' then return 'source_not_retained';
    end;
    if sources->'source' is distinct from g#>'{selection,source}'
      or sources->'caption_source' is distinct from g#>'{selection,caption}' then return 'source_not_retained'; end if;
  elsif known_binding then
    return 'stale_graph_revision';
  else
    if not exists(select 1 from private.neural_invocation_attempts a join private.neural_release_decisions d
      on d.dispatch_id=a.dispatch_id and d.decision='confirm_release'
      where a.job_id=p_job and a.state='reconciled') then return 'uncertain_execution'; end if;
    if (n.source is not null and not exists(select 1 from private.vision_sources(j.workspace_id,j.actor_id) s where s=n.source))
      or (n.caption_source is not null and not exists(select 1 from private.vision_sources(j.workspace_id,j.actor_id) s where s=n.caption_source)) then
      return 'source_not_retained';
    end if;
  end if;
  expected_device:=n.route->>'device';
  if expected_device is null then return 'evaluation_unavailable'; end if;
  if not exists(select 1 from private.compute_listeners c where c.route=n.route and c.device=expected_device
    and j.workspace_id=any(c.workspaces) and c.seen_at>clock_timestamp()-interval '45 seconds'
    and private.compute_free(c.device,c.identity,c.slots)) then return 'device_unavailable'; end if;
  if n.route->>'family' in ('speech-caption-srt','speech-caption-vtt','video-understanding')
    and (exists(select 1 from private.neural_delegated_speech_holds where released_at is null)
      or exists(select 1 from private.neural_compute_holds where device='cpu' and released_at is null)
      or exists(select 1 from private.compute_allocations a join private.durable_jobs running
        on running.id=a.job_id and running.fence=a.fence where a.device='cpu' and running.state='running'
          and running.lease_until>clock_timestamp())
      or exists(select 1 from private.durable_jobs running where running.kind='local_speech' and running.state='running')) then
    return 'device_unavailable';
  end if;
  if l.id is null then
    if private.neural_replacement_allowed(j.id,j.workspace_id,j.actor_id) then return 'awaiting_review'; end if;
    return 'evaluation_unavailable';
  end if;
  if exists(select 1 from jsonb_array_elements(root.graph_proposals) proposal
    cross join lateral jsonb_each(coalesce(proposal->'neural_replacements','{}'::jsonb)) replacement
    where replacement.value->>'previous_job'=p_job::text and proposal->>'previous_graph_digest'=root.graph_digest
      and not exists(select 1 from private.graph_neural_proposal_rejections d
        where d.root_id=root.root_id and d.proposal_id::text=proposal->>'id')
      and proposal->>'payload_erased_at' is null and (proposal->>'expires_at')::timestamptz>clock_timestamp()) then
    return 'awaiting_review';
  end if;
  -- A private observer has no caller-scoped operation review. Never promote
  -- its lower-level facts to graph execution eligibility.
  return 'evaluation_unavailable';
end
$body$;

commit;
