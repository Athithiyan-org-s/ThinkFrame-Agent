begin;

-- A replacement coordinator may remeasure the final answer only when the
-- previous fence reserved it but never dispatched it. This proof does not
-- mutate the checkpoint, transfer the reservation or authorize inference.
create function public.read_reserved_local_answer(
  p_id uuid,p_worker uuid,p_fence bigint,p_expected integer
) returns jsonb language plpgsql security definer set search_path='' as $fn$
declare
  receipt jsonb;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Worker access required' using errcode='42501';
  end if;
  perform private.read_local_ai_context_impl(p_id,p_worker,p_fence);
  if p_expected not between 1 and 15 or private.local_context_current(p_id,p_worker,p_fence) is not true
     or public.read_graph_model_authorization(p_id,p_worker,p_fence) is not null then
    return '{}'::jsonb;
  end if;

  select jsonb_build_object('prompt_digest',pr.prompt_digest,'input_tokens',pr.input_tokens,
                            'output_tokens',pr.output_tokens,'version',p_expected)
    into receipt
    from private.durable_jobs j
    join private.local_ai_runs r on r.id=j.id
    join private.local_prompt_reservations pr on pr.run_id=r.id and pr.node='answer'
    where j.id=p_id and j.worker_id=p_worker and j.fence=p_fence and j.attempt>1
      and j.kind='local_chat' and j.state='running' and j.lease_until>clock_timestamp()
      and j.deadline>clock_timestamp() and j.effect_started_at is null and j.cancel_requested_at is null
      and r.expires_at>clock_timestamp() and r.objective_checkpoint_version=p_expected
      and r.objective_checkpoint->'started'='["answer"]'::jsonb
      and r.model_route->>'mode'='registered' and pr.route=r.model_route
      and pr.profile=r.context_binding->'profile' and pr.root_id::text=r.context_binding->>'root'
      and pr.fence<p_fence and pr.worker_id is not null and pr.admission_grant_digest is null
      and pr.dispatch_state='reserved' and pr.dispatch_started_at is null
      and pr.specialist_worker is null and pr.specialist_claim is null and pr.specialist_fence is null
      and pr.output_tokens=r.max_output;
  return coalesce(receipt,'{}'::jsonb);
end
$fn$;

revoke all on function public.read_reserved_local_answer(uuid,uuid,bigint,integer)
  from public,anon,authenticated,service_role;
grant execute on function public.read_reserved_local_answer(uuid,uuid,bigint,integer) to service_role;
commit;
