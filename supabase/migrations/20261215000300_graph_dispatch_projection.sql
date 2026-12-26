-- Read-only scheduling projection. Uncertain and running ancestors cannot
-- become implicit terminal failures that authorize a partial synthesis.
begin;

alter table private.route_legs drop constraint route_legs_graph_node_check;
alter table private.route_legs add constraint route_legs_graph_node_check
  check(graph_node is null or graph_node ~ '^[a-z][a-z0-9_-]{0,15}$');

alter function public.review_route_graph(uuid,uuid,boolean,text)
  rename to review_route_graph_before_dispatch_guards;
alter function public.review_route_graph_before_dispatch_guards(uuid,uuid,boolean,text) set schema private;
revoke all on function private.review_route_graph_before_dispatch_guards(uuid,uuid,boolean,text)
  from public,anon,authenticated,service_role;

create function public.review_route_graph(
  p_workspace uuid,p_root uuid,p_bind boolean default false,p_digest text default null
) returns jsonb language plpgsql security definer set search_path='' as $body$
declare
  report jsonb; node jsonb; nodes jsonb:='[]'; observed jsonb:='{}'; flags jsonb;
  pending jsonb; uncertain jsonb; own_pending boolean; own_uncertain boolean;
  dep text; job_id uuid; j private.durable_jobs%rowtype; state text; reason text;
  final_node jsonb; running boolean:=false; unresolved boolean:=false; ready boolean:=false;
begin
  report:=private.review_route_graph_before_dispatch_guards(p_workspace,p_root,p_bind,p_digest);
  if report->>'state' not in ('review','bound') then
    return report||jsonb_build_object('objective_state',report->>'state'); end if;
  for node in select value from jsonb_array_elements(report->'nodes') loop
    pending:='[]'; uncertain:='[]'; job_id:=(node->>'job_id')::uuid;
    foreach dep in array array(select jsonb_array_elements_text(node->'after')) loop
      flags:=observed->dep;
      if flags is null then raise exception 'Graph order is invalid' using errcode='22023'; end if;
      pending:=pending||coalesce(flags->'pending','[]'::jsonb);
      uncertain:=uncertain||coalesce(flags->'uncertain','[]'::jsonb);
    end loop;
    select * into j from private.durable_jobs where id=job_id
      and workspace_id=p_workspace and actor_id=auth.uid();
    own_pending:=j.id is not null and j.state in ('queued','running');
    own_uncertain:=j.id is not null and (
      j.state='reconciliation_required'
      or exists(select from private.local_prompt_reservations pr where pr.run_id=j.id
        and (pr.dispatch_state='uncertain' or pr.dispatch_state='dispatched' and not own_pending))
      or exists(select from public.ai_free_quota_reservations q
        join private.gemini_chat_runs g on g.id=q.request_id
        where (g.id=j.id or g.objective_root_id=j.id)
          and (q.execution_state='ambiguous' or q.execution_state='claimed' and not own_pending)));
    select coalesce(jsonb_agg(v order by v),'[]') into pending
      from (select distinct jsonb_array_elements_text(pending) v) unique_items;
    select coalesce(jsonb_agg(v order by v),'[]') into uncertain
      from (select distinct jsonb_array_elements_text(uncertain) v) unique_items;
    state:=node->>'state'; reason:=null;
    if own_uncertain or jsonb_array_length(uncertain)>0 then
      node:=node||jsonb_build_object('ready',false,'state','blocked');
      reason:='UNCERTAIN_EXECUTION_REQUIRES_RECONCILIATION';
      unresolved:=true;
    elsif own_pending then
      node:=node||jsonb_build_object('ready',false,'state',j.state);
      reason:='EXECUTION_IN_PROGRESS';
      running:=true;
    elsif j.id is null and jsonb_array_length(pending)>0 then
      node:=node||jsonb_build_object('ready',false,'state','waiting');
      reason:='DEPENDENCIES_PENDING';
    elsif j.state='cancelled' then
      node:=node||jsonb_build_object('ready',false,'state','cancelled');
      reason:='NODE_CANCELLED';
    elsif state='unavailable' then
      reason:='RETAINED_EVIDENCE_UNAVAILABLE';
    elsif state='blocked' then
      reason:='DEPENDENCY_BLOCKED';
    elsif state='failed' then
      reason:='NODE_FAILED';
    end if;
    node:=node||jsonb_build_object('execution_state',coalesce(j.state,'not_dispatched'),
      'blocked_reason',reason,'pending_dependencies',pending,'uncertain_dependencies',uncertain,
      'authorization_required',(node->>'ready'='true' and j.id is null));
    ready:=ready or node->>'ready'='true';
    if own_pending or (j.id is null and node->>'state' in ('ready','waiting')) then
      pending:=pending||jsonb_build_array(node->>'id'); end if;
    if own_uncertain then uncertain:=uncertain||jsonb_build_array(node->>'id'); end if;
    observed:=observed||jsonb_build_object(node->>'id',jsonb_build_object('pending',pending,'uncertain',uncertain));
    nodes:=nodes||jsonb_build_array(node);
    if node->>'id'='finish' then final_node:=node; end if;
  end loop;
  return report||jsonb_build_object('nodes',nodes,'objective_state',case
    when final_node->>'state'='released' and not unresolved then case
      when jsonb_array_length(coalesce(final_node->'unavailable_dependencies','[]'::jsonb))>0 then 'partial'
      else 'completed' end
    when unresolved then 'awaiting_reconciliation'
    when running then 'running'
    when report->>'state'='review' then 'review_required'
    when ready then 'awaiting_authorization'
    else 'blocked' end);
end
$body$;
revoke all on function public.review_route_graph(uuid,uuid,boolean,text) from public,anon,authenticated,service_role;
grant execute on function public.review_route_graph(uuid,uuid,boolean,text) to authenticated;

-- The existing public knowledge RPC is SECURITY INVOKER; its fenced private
-- implementation needs the same narrow worker grant as other workflow RPCs.
grant execute on function private.search_bound_knowledge_impl(uuid,uuid,bigint,text) to service_role;

commit;
