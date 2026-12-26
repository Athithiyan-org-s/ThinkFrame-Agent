-- Recover the same execution's accounting after a lost settlement acknowledgement.
create function public.reconcile_local_prompt_settlement(
  p_id uuid,p_worker uuid,p_fence bigint,p_node text,p_prompt_digest text,
  p_input_tokens integer,p_actual_output_tokens integer,p_route jsonb,p_profile jsonb
) returns jsonb language plpgsql security definer set search_path='' as $body$
declare reservation private.local_prompt_reservations%rowtype;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode='42501';
  end if;
  -- Match the settlement lock order and never reconcile under another lease.
  perform private.read_local_ai_context_impl(p_id,p_worker,p_fence);
  perform 1 from private.local_ai_runs where id=p_id for update;
  select * into strict reservation from private.local_prompt_reservations
    where run_id=p_id and node=p_node for update;
  if (reservation.worker_id,reservation.fence,reservation.prompt_digest,
       reservation.input_tokens,reservation.route,reservation.profile)
      is distinct from (p_worker,p_fence,p_prompt_digest,p_input_tokens,p_route,p_profile)
      or reservation.specialist_worker is not null then
    raise exception 'Local prompt settlement scope changed' using errcode='42501';
  end if;
  if reservation.dispatch_state='settled' then
    if reservation.actual_output_tokens is distinct from p_actual_output_tokens then
      raise exception 'Local prompt settlement replay changed' using errcode='23505';
    end if;
    return jsonb_build_object('state','settled','prompt_digest',p_prompt_digest,
      'actual_output_tokens',reservation.actual_output_tokens);
  end if;
  -- The original writer may only settle a matching, currently dispatched row.
  return public.settle_local_prompt_tokens(p_id,p_worker,p_fence,p_node,p_prompt_digest,
    p_input_tokens,p_actual_output_tokens,p_route,p_profile);
end
$body$;

revoke all on function public.reconcile_local_prompt_settlement(uuid,uuid,bigint,text,text,integer,integer,jsonb,jsonb)
  from public,anon,authenticated,service_role;
grant execute on function public.reconcile_local_prompt_settlement(uuid,uuid,bigint,text,text,integer,integer,jsonb,jsonb)
  to service_role;
