begin;

-- A single coordinator-owned model call must not leave a start marker
-- without the reservation needed to prove whether dispatch was possible.
create function public.reserve_local_checkpoint(
  p_id uuid,p_worker uuid,p_fence bigint,p_expected integer,p_snapshot jsonb,
  p_node text,p_prompt_digest text,p_input_tokens integer,p_output_tokens integer,
  p_route jsonb,p_profile jsonb
) returns jsonb language plpgsql security definer set search_path='' as $fn$
declare
  prior jsonb;
  reservation jsonb;
  checkpoint jsonb;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Worker access required' using errcode='42501';
  end if;
  perform private.read_local_ai_context_impl(p_id,p_worker,p_fence);
  select objective_checkpoint into prior from private.local_ai_runs
    where id=p_id and objective_checkpoint_version=p_expected and expires_at>clock_timestamp()
      and tool_grant is null and explicit_plan is null
    for update;
  if not found or p_expected not between 0 and 14
      or public.read_graph_model_authorization(p_id,p_worker,p_fence) is not null
      or exists(select from private.local_prompt_reservations where run_id=p_id and node=p_node)
      or exists(select from private.local_specialist_tasks where root=p_id and node=p_node) then
    raise exception 'Local start changed' using errcode='PT409';
  end if;

  if p_node='planner' then
    if p_expected<>0 or prior is not null or p_snapshot is distinct from
        '{"proposal":{"tasks":[]},"started":[],"outputs":{},"missed":[],"unusable":[]}'::jsonb then
      raise exception 'Invalid planner start' using errcode='22023';
    end if;
  elsif prior is null or jsonb_typeof(prior->'started') is distinct from 'array'
      or prior->'started' ? p_node or prior->'started' ? 'answer'
      or (p_node='answer' and prior->'started'<>'[]'::jsonb)
      or jsonb_array_length(prior->'started')>=3
      or prior->'outputs' ? p_node or prior->'missed' ? p_node
      or p_snapshot is distinct from jsonb_set(prior,'{started}',(prior->'started')||jsonb_build_array(p_node))
      or (p_node<>'answer' and not exists (
          select from jsonb_array_elements(prior#>'{proposal,tasks}') t
          where t->>'id'=p_node and t->>'role' in ('analyze','outline','critique','compose')
      )) then
    raise exception 'Invalid local model start' using errcode='22023';
  end if;

  reservation:=public.reserve_local_prompt_tokens(p_id,p_worker,p_fence,p_node,p_prompt_digest,
    p_input_tokens,p_output_tokens,p_route,p_profile);
  checkpoint:=private.local_objective_checkpoint_impl(p_id,p_worker,p_fence,p_expected,p_snapshot);
  return jsonb_build_object('reservation',reservation,'checkpoint',checkpoint);
end
$fn$;
revoke all on function public.reserve_local_checkpoint(uuid,uuid,bigint,integer,jsonb,text,text,integer,integer,jsonb,jsonb)
  from public,anon,authenticated,service_role;
grant execute on function public.reserve_local_checkpoint(uuid,uuid,bigint,integer,jsonb,text,text,integer,integer,jsonb,jsonb)
  to service_role;
commit;
