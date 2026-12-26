-- Read only the prompt ledger for the still-current reviewed local evidence.
-- No source contents, prompt material, private worker IDs or authorization tokens.
begin;
create function public.objective_evidence_usage(p_workspace uuid,p_id uuid,p_proposal uuid,p_digest text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  a uuid:=auth.uid(); binding jsonb; refs jsonb; root_prompt text; grouped boolean;
  tree private.route_roots%rowtype; stages jsonb; receipts jsonb;
begin
  binding:=public.read_objective_launch(p_workspace,p_id,p_proposal,p_digest);
  refs:=binding#>'{intake,sources}';
  if binding->'admitted' is distinct from 'true'::jsonb or jsonb_typeof(refs) is distinct from 'array'
    or jsonb_array_length(refs) not between 1 and 12
    or private.workspace_feature_allowed(p_workspace,'knowledge') is not true then return '{}'; end if;
  -- The coordinator digest excludes grouped sources. Check their complete
  -- reviewed identities and order before attributing any tokens.
  if jsonb_typeof(binding#>'{plan,sources}') is distinct from 'array' or
    (select jsonb_agg(jsonb_strip_nulls(obs-array['state','suggestion','encoded_bytes','characters']) order by pos)
     from jsonb_array_elements(binding#>'{plan,sources}') with ordinality rows_(obs,pos))
      is distinct from jsonb_strip_nulls(refs) then return '{}'; end if;
  select l.prompt into root_prompt from private.local_ai_runs l join private.durable_jobs j on j.id=l.id
    where l.id=p_id and l.expires_at>clock_timestamp() and j.workspace_id=p_workspace and j.actor_id=a
      and j.kind='local_chat' and j.cancel_requested_at is null and j.state<>'cancelled';
  if not found then return '{}'; end if;
  grouped:=exists(select from jsonb_array_elements(refs) s where s ? 'assigned_to');
  select * into tree from private.route_roots where root_id=p_id;
  if tree.stopped_at is not null or tree.expires_at<=clock_timestamp() then return '{}'; end if;
  if grouped or jsonb_typeof(binding#>'{plan,route_graph}')='object' then
    if tree.graph_planner_digest is distinct from p_digest or tree.graph_plan is distinct from binding#>'{plan,route_graph}'
      or private.workspace_feature_allowed(p_workspace,'agents') is not true then return '{}'; end if;
  end if;
  if private.objective_local_knowledge(p_workspace,a,refs,root_prompt)->>'digest'
    is distinct from binding#>>'{plan,context_digest}' then return '{}'; end if;

  -- Trace only consecutive, digest-verified revisions. A manual source change
  -- breaks attribution even when a later edit puts the same sources back.
  with changes as (
    select r.*,lead(previous_intake,1,binding->'intake') over(order by previous_version) as following
    from private.objective_intake_revisions r where objective_id=p_id
  ), edits as (
    select c.previous_version+1 as version,c.compaction_proposal as proposal
    from changes c where c.compaction_proposal is not null
      and not exists(select from changes later where later.previous_version>=c.previous_version and (
        later.previous_intake is null or later.next_digest is distinct from
          encode(extensions.digest(convert_to(later.following::text,'UTF8'),'sha256'),'hex')
        or (later.compaction_proposal is null and
          later.previous_intake->'sources' is distinct from later.following->'sources')))
  )
  select coalesce(jsonb_agg(jsonb_build_object('applied_version',version,'proposal_id',proposal)
    order by version),'[]'::jsonb) into stages from edits;

  with targets as (
    select coalesce(s->>'assigned_to','root') as target,jsonb_agg(pos order by pos) as positions
    from jsonb_array_elements(refs) with ordinality src(s,pos) group by 1
  ), measured as (
    select case when j.id=p_id then 'root' else l.graph_node end as target,
      jsonb_build_object('state',pr.dispatch_state,'input_tokens',pr.input_tokens,
        'output_reserved',pr.output_tokens,'output_tokens',pr.actual_output_tokens) as usage
    from private.local_prompt_reservations pr
    join private.durable_jobs j on j.id=pr.run_id and j.workspace_id=p_workspace and j.actor_id=a
    join private.local_ai_runs run on run.id=j.id and run.expires_at>clock_timestamp()
    join private.route_decisions d on d.id=j.id
    left join private.route_legs l on l.id=j.id and l.root_id=p_id
    where pr.root_id=p_id and pr.node='answer' and j.kind='local_chat'
      and j.cancel_requested_at is null and j.state<>'cancelled'
      and ((not grouped and j.id=p_id) or (grouped and j.id<>p_id and l.graph_node is not null
        and pr.admission_grant_digest=d.graph_authorization_digest
        and private.graph_node_cancelled(p_id,l.graph_node) is false))
  )
  select jsonb_agg(jsonb_build_object('node',t.target,'positions',t.positions,'prompt',m.usage)
    order by (t.positions->>0)::int) into receipts from targets t left join measured m using(target);
  return jsonb_build_object('workspace_id',p_workspace,'actor_id',a,'id',p_id,'proposal_id',p_proposal,
    'digest',p_digest,'intake_version',binding->'intake_version','edits',stages,'receipts',receipts);
end $$;
revoke all on function public.objective_evidence_usage(uuid,uuid,uuid,text) from public,anon,authenticated,service_role;
grant execute on function public.objective_evidence_usage(uuid,uuid,uuid,text) to authenticated;
commit;
