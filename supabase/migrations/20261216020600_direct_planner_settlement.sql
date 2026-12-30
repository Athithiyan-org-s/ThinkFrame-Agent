begin;

-- A planner may select the direct answer or return an unusable proposal.
-- In either case there is measured planner usage but no specialist grant.
-- Preserve the transaction and all non-planner transitions from 20261216020400.
create or replace function public.settle_local_checkpoint(
  p_id uuid,p_worker uuid,p_fence bigint,p_expected integer,p_snapshot jsonb,
  p_node text,p_prompt_digest text,p_route jsonb,p_profile jsonb
) returns jsonb language plpgsql security definer set search_path='' as $fn$
declare
  prior jsonb;
  usage_row jsonb;
  receipt jsonb;
  reservation private.local_prompt_reservations%rowtype;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Worker access required' using errcode='42501';
  end if;
  perform private.read_local_ai_context_impl(p_id,p_worker,p_fence);
  select objective_checkpoint into prior from private.local_ai_runs
    where id=p_id and objective_checkpoint_version=p_expected and expires_at>clock_timestamp()
    for update;
  if not found then
    raise exception 'Local checkpoint changed' using errcode='PT409';
  end if;
  select * into reservation from private.local_prompt_reservations
    where run_id=p_id and node=p_node for update;
  if not found or p_expected not between 1 and 15 or prior is null
      or jsonb_typeof(p_snapshot) is distinct from 'object'
      or reservation.specialist_worker is not null
      or reservation.dispatch_state is distinct from 'dispatched' then
    raise exception 'Local dispatch is not pending' using errcode='42501';
  end if;

  if p_node='planner' then
    if jsonb_typeof(p_snapshot#>'{proposal,tasks}') is distinct from 'array'
        or jsonb_array_length(p_snapshot#>'{proposal,tasks}') > 2
        or (case when p_snapshot#>'{proposal,tasks}'='[]'::jsonb
              then p_snapshot ? 'reservations'
              else jsonb_typeof(p_snapshot->'reservations') is distinct from 'array'
                or jsonb_array_length(p_snapshot->'reservations') not between
                   jsonb_array_length(p_snapshot#>'{proposal,tasks}') and 2
            end)
        or prior#>'{proposal,tasks}' is distinct from '[]'::jsonb or prior ? 'planning'
        or prior->'outputs' is distinct from '{}'::jsonb
        or prior->'started' is distinct from '[]'::jsonb
        or (p_snapshot - array['proposal','planning','reservations'])
           is distinct from (prior - array['proposal','planning','reservations']) then
      raise exception 'Invalid planner transition' using errcode='22023';
    end if;
    usage_row:=p_snapshot->'planning';
  else
    usage_row:=p_snapshot->'outputs'->p_node;
    if (prior->'started' ? p_node) is not true or prior->'outputs' ? p_node
        or p_snapshot is distinct from jsonb_set(
          jsonb_set(prior,'{started}',(prior->'started')-p_node),
          array['outputs',p_node],usage_row)
        or coalesce(usage_row->>'finish_reason','') not in ('stop','length')
        or usage_row->>'model' is distinct from 'thinkframe-local'
        or usage_row->>'cost_status' is distinct from 'local_no_provider_charge'
        or jsonb_typeof(usage_row->'text') is distinct from 'string'
        or octet_length(usage_row->>'text') not between 1 and
           (case when p_node='answer' then 12000 else 4096 end) then
      raise exception 'Invalid local result transition' using errcode='22023';
    end if;
  end if;
  if jsonb_typeof(usage_row) is distinct from 'object'
      or (usage_row - (case when p_node='planner'
            then array['prompt_tokens','completion_tokens','interpretation']
            else array['prompt_tokens','completion_tokens','model','text','finish_reason','cost_status']
          end)) <> '{}'::jsonb
      or usage_row->'prompt_tokens' is distinct from to_jsonb(reservation.input_tokens)
      or jsonb_typeof(usage_row->'completion_tokens') is distinct from 'number' then
    raise exception 'Invalid local usage' using errcode='22023';
  end if;

  receipt:=public.settle_local_prompt_tokens(p_id,p_worker,p_fence,p_node,p_prompt_digest,
    reservation.input_tokens,(usage_row->>'completion_tokens')::integer,p_route,p_profile);
  if receipt->>'state' is distinct from 'settled'
      or receipt->>'prompt_digest' is distinct from p_prompt_digest
      or receipt->'actual_output_tokens' is distinct from usage_row->'completion_tokens' then
    raise exception 'Unconfirmed local settlement' using errcode='40001';
  end if;
  return private.local_objective_checkpoint_impl(p_id,p_worker,p_fence,p_expected,p_snapshot);
end
$fn$;
revoke all on function public.settle_local_checkpoint(uuid,uuid,bigint,integer,jsonb,text,text,jsonb,jsonb)
  from public,anon,authenticated,service_role;
grant execute on function public.settle_local_checkpoint(uuid,uuid,bigint,integer,jsonb,text,text,jsonb,jsonb)
  to service_role;
commit;
