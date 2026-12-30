-- Record a review note against an unstarted optional node, never change a bound graph.
begin;
alter table private.objective_clarification_replays
  add column review_request uuid,
  add column review_proposal uuid,
  add column review_graph text;
revoke insert, update, delete, truncate on private.objective_clarification_replays from public, anon, authenticated;
create unique index objective_release_request on private.objective_clarification_replays(objective_id,review_request)
  where review_request is not null;
create unique index objective_release_target on private.objective_clarification_replays(objective_id,review_graph,anchor)
  where review_request is not null;

create function private.erase_release_clarifications() returns trigger
language plpgsql security definer set search_path='' as $$
begin
  delete from private.objective_clarification_replays where objective_id=new.id and review_request is not null;
  return new;
end $$;
revoke all on function private.erase_release_clarifications() from public,anon,authenticated,service_role;
create trigger erase_release_clarifications after update of erased_at on private.objective_intakes
  for each row when (new.erased_at is not null and old.erased_at is null)
  execute function private.erase_release_clarifications();

create function public.objective_release_clarifications(
  p_workspace uuid,p_id uuid,p_version integer,p_request uuid,p_anchor text,p_digest text,p_answers jsonb
) returns jsonb language plpgsql security definer set search_path='' as $$
declare
  a uuid:=auth.uid();
  i private.objective_intakes%rowtype;
  tree private.route_roots%rowtype;
  proposal private.objective_plan_revisions%rowtype;
  receipt private.objective_clarification_replays%rowtype;
  scope jsonb;
  graph jsonb;
  node jsonb;
  item jsonb;
  target text;
  question text;
  digest text;
  questions jsonb:='[]';
  saved jsonb;
begin
  if a is null or private.job_actor_allowed(p_workspace,a) is not true
    or private.workspace_feature_allowed(p_workspace,'agents') is not true then
    raise exception 'Workspace unavailable' using errcode='42501';
  end if;
  select * into i from private.objective_intakes where id=p_id and actor_id=a and workspace_id=p_workspace
    and version=p_version and admitted_proposal is not null and expires_at>clock_timestamp()
    and erased_at is null and cancelled_at is null for share;
  if not found then raise exception 'Review current objective' using errcode='23505'; end if;
  select * into proposal from private.objective_plan_revisions where objective_id=p_id
    and proposal_id=i.admitted_proposal and intake_version=p_version and decision='accepted' for share;
  if not found then raise exception 'Accepted plan unavailable' using errcode='23505'; end if;
  select * into tree from private.route_roots where root_id=p_id and graph_requested
    and graph_planner_digest=proposal.digest and graph_plan=proposal.plan->'route_graph'
    and stopped_at is null and expires_at>clock_timestamp() for update;
  if not found or private.intake_graph_current(p_workspace,a,p_id,proposal.digest) is not true then
    raise exception 'Current graph required' using errcode='23505';
  end if;
  digest:=private.route_source(p_workspace,a,p_id)->>'digest';
  if digest is null or digest !~ '^[a-f0-9]{64}$' then
    raise exception 'Current release required' using errcode='23505';
  end if;
  scope:=jsonb_build_object('id',p_id,'workspace_id',p_workspace,'actor_id',a,'intake_version',p_version,
    'proposal_id',i.admitted_proposal,'released_digest',digest,'execution_authorized',false,'released_preserved',true);
  if p_request is not null then
    if digest is distinct from p_digest or p_anchor is null or p_anchor !~ '^work_([1-9]|10|11)$'
       or jsonb_typeof(p_answers) is distinct from 'object' or octet_length(p_answers::text)>2048 then
      raise exception 'Release or target changed' using errcode='23505';
    end if;
    select * into receipt from private.objective_clarification_replays where objective_id=p_id and review_request=p_request;
    if found then
      if receipt.answers is distinct from p_answers or receipt.anchor is distinct from p_anchor
         or receipt.released_digest is distinct from digest or receipt.review_graph is distinct from tree.graph_digest
         or receipt.review_proposal is distinct from i.admitted_proposal then
        raise exception 'Clarification request already bound' using errcode='23505';
      end if;
      return scope||jsonb_build_object('request_id',p_request,'replay_id',receipt.id,'anchor',p_anchor);
    end if;
  elsif p_anchor is not null or p_answers is not null or p_digest is not null then
    raise exception 'Request ID required' using errcode='22023';
  end if;
  graph:=public.review_route_graph(p_workspace,p_id,false,null);
  if graph->>'state' is distinct from 'bound' or graph->>'graph_digest' is distinct from tree.graph_digest
     or graph->>'workspace_id' is distinct from p_workspace::text or graph->>'actor_id' is distinct from a::text
     or graph->>'id' is distinct from p_id::text then
    raise exception 'Current graph required' using errcode='23505';
  end if;
  for node in select value from jsonb_array_elements(graph->'nodes') loop
    target:=node->>'id';
    if target is null or target !~ '^work_([1-9]|10|11)$' or node->>'job_id' is not null
       or node->>'state' is distinct from 'ready' or node->'ready' is distinct from 'true'::jsonb
       or exists(select from jsonb_array_elements(tree.graph_authorizations) g
                 where g->>'node'=target and g->>'revoked_at' is null)
       or exists(select from private.route_legs l where l.root_id=p_id and l.graph_node=target)
       or exists(select from private.objective_clarification_replays r where r.objective_id=p_id
                 and r.anchor=target and r.review_graph=tree.graph_digest and r.review_request is not null)
       then continue; end if;
    item:=i.intake->'deliverables'->(substring(target from 6)::int);
    if item->'required' is distinct from 'false'::jsonb or item->>'id' is null
       or item is distinct from proposal.plan->'requirements'->(substring(target from 6)::int) then continue; end if;
    question:='optional_'||(item->>'id');
    if p_request is null then
      questions:=questions||jsonb_build_array(jsonb_build_object('anchor',target,'key',question,'outcome',item->>'outcome'));
    elsif target=p_anchor then
      if jsonb_typeof(p_answers->question) is distinct from 'string' or p_answers-question<>'{}'::jsonb
         or length(btrim(p_answers->>question))=0 or octet_length(p_answers->>question)>400 then
        raise exception 'Clarify only the reviewed optional output' using errcode='22023';
      end if;
      insert into private.objective_clarification_replays(workspace_id,actor_id,objective_id,intake_version,anchor,
        answers,released_digest,review_request,review_proposal,review_graph)
        values(p_workspace,a,p_id,p_version,p_anchor,p_answers,digest,p_request,i.admitted_proposal,tree.graph_digest)
        returning * into receipt;
      return scope||jsonb_build_object('request_id',p_request,'replay_id',receipt.id,'anchor',p_anchor);
    end if;
  end loop;
  if p_request is not null then raise exception 'Optional target unavailable' using errcode='23505'; end if;
  select coalesce(jsonb_agg(jsonb_build_object('anchor',r.anchor,'answers',r.answers,
    'replay_id',r.id,'created_at',r.created_at) order by r.created_at,r.id),'[]'::jsonb) into saved
    from private.objective_clarification_replays r where r.objective_id=p_id and r.actor_id=a and r.workspace_id=p_workspace
    and r.review_graph=tree.graph_digest and r.review_proposal=i.admitted_proposal and r.intake_version=p_version
    and r.released_digest=digest and r.review_request is not null;
  return scope||jsonb_build_object('questions',questions,'saved',saved);
end $$;
revoke all on function public.objective_release_clarifications(uuid,uuid,integer,uuid,text,text,jsonb)
  from public,anon,authenticated,service_role;
grant execute on function public.objective_release_clarifications(uuid,uuid,integer,uuid,text,text,jsonb) to authenticated;
commit;
