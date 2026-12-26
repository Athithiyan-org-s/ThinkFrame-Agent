-- A note is advisory until explicitly selected for one pending local prompt.
-- A selection is neither a grant nor a change to the graph or released output.
begin;
create table private.objective_note_choices (
  replay_id uuid not null references private.objective_clarification_replays(id) on delete cascade,
  revision integer not null check (revision between 1 and 8),
  request_id uuid not null unique,
  selected boolean not null,
  created_at timestamptz not null default clock_timestamp(),
  primary key (replay_id,revision),
  check (selected=(revision%2=1))
);
alter table private.objective_note_choices enable row level security;
revoke all on private.objective_note_choices from public,anon,authenticated,service_role;

-- Call only with the current, locked release returned by the intake review.
create function private.local_note_ready(p_root uuid,p_anchor text,p_graph jsonb)
returns boolean language sql stable security definer set search_path='' as $$
  select exists(
    select from private.route_roots t
      cross join lateral jsonb_array_elements(p_graph->'nodes') n
    where t.root_id=p_root and t.graph_digest=p_graph->>'graph_digest'
      and p_graph->>'state'='bound' and n->>'id'=p_anchor and n->>'action'='local'
      and n->>'state'='ready' and n->'ready'='true'::jsonb and n->>'job_id' is null
      and not exists(select from jsonb_array_elements(t.graph_plan->'tasks') d where d->>'action' is distinct from 'local')
      and not exists(select from jsonb_array_elements(t.graph_authorizations) g
                     where g->>'node'=p_anchor and g->>'revoked_at' is null)
      and not exists(select from private.route_legs l where l.root_id=p_root and l.graph_node=p_anchor)
      and private.graph_node_cancelled(p_root,p_anchor) is false)
$$;
revoke all on function private.local_note_ready(uuid,text,jsonb) from public,anon,authenticated,service_role;

alter function public.objective_release_clarifications(uuid,uuid,integer,uuid,text,text,jsonb)
  rename to release_notes_before_selection;
alter function public.release_notes_before_selection(uuid,uuid,integer,uuid,text,text,jsonb) set schema private;
revoke all on function private.release_notes_before_selection(uuid,uuid,integer,uuid,text,text,jsonb)
  from public,anon,authenticated,service_role;
create function public.objective_release_clarifications(
  p_workspace uuid,p_id uuid,p_version integer,p_request uuid,p_anchor text,p_digest text,p_answers jsonb
) returns jsonb language plpgsql security definer set search_path='' as $$
declare
  result jsonb; graph jsonb; saved jsonb;
begin
  result:=private.release_notes_before_selection(p_workspace,p_id,p_version,p_request,p_anchor,p_digest,p_answers);
  if p_request is not null or result->'saved'='[]'::jsonb then return result; end if;
  graph:=public.review_route_graph(p_workspace,p_id,false,null);
  select jsonb_agg(s.note||jsonb_build_object(
      'choice_version',coalesce(last_choice.revision,0),
      'selected',coalesce(last_choice.selected,false),
      'editable',coalesce(last_choice.revision,0)<8 and private.local_note_ready(p_id,s.note->>'anchor',graph))
      order by s.pos) into saved
    from jsonb_array_elements(result->'saved') with ordinality s(note,pos)
    left join lateral (
      select revision,selected from private.objective_note_choices c
      where c.replay_id=(s.note->>'replay_id')::uuid order by revision desc limit 1
    ) last_choice on true;
  return jsonb_set(result,'{saved}',saved);
end $$;
revoke all on function public.objective_release_clarifications(uuid,uuid,integer,uuid,text,text,jsonb)
  from public,anon,authenticated,service_role;
grant execute on function public.objective_release_clarifications(uuid,uuid,integer,uuid,text,text,jsonb) to authenticated;

create function public.choose_objective_note(p_workspace uuid,p_id uuid,p_version integer,p_request uuid,
  p_replay uuid,p_anchor text,p_digest text,p_revision integer,p_selected boolean,p_confirmed boolean)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  current_review jsonb; note jsonb; prior private.objective_note_choices%rowtype;
begin
  if p_confirmed is not true or p_selected is null or p_request is null or p_replay is null
     or p_revision is null or p_revision not between 0 and 7 or p_selected<>(p_revision%2=0)
     or coalesce(p_anchor,'') !~ '^work_([1-9]|10|11)$' then
    raise exception 'Review the exact note selection' using errcode='22023';
  end if;
  -- Locks the same route root as model authorization, before examining choices.
  current_review:=public.objective_release_clarifications(p_workspace,p_id,p_version,null,null,null,null);
  select value into note from jsonb_array_elements(current_review->'saved')
    where value->>'replay_id'=p_replay::text and value->>'anchor'=p_anchor;
  if not found or current_review->>'released_digest' is distinct from p_digest
    or current_review->>'actor_id' is distinct from auth.uid()::text then
    raise exception 'Release changed' using errcode='23505';
  end if;
  select * into prior from private.objective_note_choices where request_id=p_request;
  if found then
    if prior.replay_id<>p_replay or prior.revision<>p_revision+1 or prior.selected<>p_selected
      or (note->>'choice_version')::int<>prior.revision then
      raise exception 'Selection superseded' using errcode='23505';
    end if;
  else
    if note->'editable' is distinct from 'true'::jsonb or note->'choice_version' is distinct from to_jsonb(p_revision) then
      raise exception 'Review the pending local task again' using errcode='23505';
    end if;
    insert into private.objective_note_choices(replay_id,revision,request_id,selected)
      values(p_replay,p_revision+1,p_request,p_selected);
  end if;
  return (current_review-array['questions','saved'])||jsonb_build_object('request_id',p_request,
    'replay_id',p_replay,'anchor',p_anchor,'choice_version',p_revision+1,'selected',p_selected);
end $$;
revoke all on function public.choose_objective_note(uuid,uuid,integer,uuid,uuid,text,text,integer,boolean,boolean)
  from public,anon,authenticated,service_role;
grant execute on function public.choose_objective_note(uuid,uuid,integer,uuid,uuid,text,text,integer,boolean,boolean)
  to authenticated;

-- Used both for preview and inside the exact review repeated at grant time.
-- Never attach context by node name alone, including after graph replacement.
alter function public.objective_group_input(uuid,uuid,text,text) rename to objective_group_without_notes;
alter function public.objective_group_without_notes(uuid,uuid,text,text) set schema private;
revoke all on function private.objective_group_without_notes(uuid,uuid,text,text)
  from public,anon,authenticated,service_role;
create function public.objective_group_input(p_workspace uuid,p_root uuid,p_graph_digest text,p_node text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  inputs jsonb; item jsonb; answer text; binding jsonb; a uuid:=auth.uid();
  note private.objective_clarification_replays%rowtype; choice private.objective_note_choices%rowtype;
  tree private.route_roots%rowtype;
begin
  inputs:=private.objective_group_without_notes(p_workspace,p_root,p_graph_digest,p_node);
  if coalesce(p_node,'') !~ '^work_([1-9]|10|11)$' then return inputs; end if;
  select * into note from private.objective_clarification_replays where objective_id=p_root and workspace_id=p_workspace
    and actor_id=a and review_graph=p_graph_digest and anchor=p_node and review_request is not null;
  if not found then return inputs; end if;
  select * into tree from private.route_roots where root_id=p_root and graph_digest=p_graph_digest
    and graph_requested and stopped_at is null and expires_at>clock_timestamp() for share;
  if not found then raise exception 'Review current graph' using errcode='42501'; end if;
  select * into choice from private.objective_note_choices where replay_id=note.id order by revision desc limit 1;
  if not found or not choice.selected then return inputs; end if;
  select i.intake->'deliverables'->(substring(p_node from 6)::int) into item
    from private.objective_intakes i join private.objective_plan_revisions p
      on p.objective_id=i.id and p.proposal_id=i.admitted_proposal and p.intake_version=i.version
    where i.id=p_root and i.actor_id=a and i.workspace_id=p_workspace and i.admitted_proposal=note.review_proposal
      and i.version=note.intake_version and i.cancelled_at is null and i.erased_at is null and i.expires_at>clock_timestamp()
      and p.decision='accepted' and p.digest=tree.graph_planner_digest and p.plan->'route_graph'=tree.graph_plan
      and p.plan->'requirements'=i.intake->'deliverables';
  answer:=note.answers->>('optional_'||(item->>'id'));
  if item->'required' is distinct from 'false'::jsonb or answer is null or octet_length(answer) not between 1 and 400
    or inputs is distinct from '{}'::jsonb or private.workspace_feature_allowed(p_workspace,'agents') is not true
    or private.graph_node_cancelled(p_root,p_node) is not false
    or private.intake_graph_current(p_workspace,a,p_root,tree.graph_planner_digest) is not true
    or private.route_source(p_workspace,a,p_root)->>'digest' is distinct from note.released_digest
    or exists(select from jsonb_array_elements(tree.graph_plan->'tasks') d where d->>'action' is distinct from 'local')
    or not exists(select from jsonb_array_elements(tree.graph_plan->'tasks') d where d->>'id'=p_node) then
    raise exception 'Local note binding changed' using errcode='42501';
  end if;
  binding:=jsonb_build_object('root',p_root,'node',p_node,'graph',p_graph_digest,'note',note.id,
    'revision',choice.revision,'released_digest',note.released_digest,'text',answer);
  return jsonb_build_object('optional_context',answer,'context_receipt',private.graph_model_payload_digest(binding));
end $$;
revoke all on function public.objective_group_input(uuid,uuid,text,text) from public,anon,authenticated,service_role;
grant execute on function public.objective_group_input(uuid,uuid,text,text) to authenticated;
commit;
