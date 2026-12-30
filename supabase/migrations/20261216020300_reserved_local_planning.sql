begin;

-- A replacement coordinator may remeasure a local prompt only when the
-- previous fence reserved it but never dispatched it. This proof does not
-- mutate the checkpoint, transfer the reservation or authorize inference.
create function public.read_reserved_local_prompt(
  p_id uuid,p_worker uuid,p_fence bigint,p_expected integer,p_node text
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
    join private.local_prompt_reservations pr on pr.run_id=r.id and pr.node=p_node
    where j.id=p_id and j.worker_id=p_worker and j.fence=p_fence and j.attempt>1
      and j.kind='local_chat' and j.state='running' and j.lease_until>clock_timestamp()
      and j.deadline>clock_timestamp() and j.effect_started_at is null and j.cancel_requested_at is null
      and r.expires_at>clock_timestamp() and r.objective_checkpoint_version=p_expected
      and case
        when p_node='answer' then
          r.objective_checkpoint->'started'='["answer"]'::jsonb and pr.output_tokens=r.max_output
        when p_node='planner' then
          p_expected=1 and r.objective_checkpoint#>'{proposal,tasks}'='[]'::jsonb
          and r.objective_checkpoint->'started'='[]'::jsonb
          and r.objective_checkpoint->'outputs'='{}'::jsonb
          and not exists(select from private.local_prompt_reservations x
                         where x.run_id=p_id and x.node<>'planner')
        else
          (r.objective_checkpoint->'started') ? p_node
          and exists(select from jsonb_array_elements(r.objective_checkpoint#>'{proposal,tasks}') t
                     where t->>'id'=p_node and t->>'role' in ('analyze','outline','compose','critique'))
          and not exists(select from private.local_specialist_tasks s where s.root=p_id and s.node=p_node)
        end
      and r.model_route->>'mode'='registered' and pr.route=r.model_route
      and pr.profile=r.context_binding->'profile' and pr.root_id::text=r.context_binding->>'root'
      and pr.fence<p_fence and pr.worker_id is not null and pr.admission_grant_digest is null
      and pr.dispatch_state='reserved' and pr.dispatch_started_at is null
      and pr.specialist_worker is null and pr.specialist_claim is null and pr.specialist_fence is null
      and p_node ~ '^[a-z][a-z0-9_-]{0,23}$';
  return coalesce(receipt,'{}'::jsonb);
end
$fn$;

revoke all on function public.read_reserved_local_prompt(uuid,uuid,bigint,integer,text)
  from public,anon,authenticated,service_role;
grant execute on function public.read_reserved_local_prompt(uuid,uuid,bigint,integer,text) to service_role;
-- Keep the original function for workers still finishing an older lease.
create or replace function public.read_reserved_local_answer(
  p_id uuid,p_worker uuid,p_fence bigint,p_expected integer
) returns jsonb language sql security invoker set search_path='' as $fn$
  select public.read_reserved_local_prompt(p_id,p_worker,p_fence,p_expected,'answer')
$fn$;
commit;
