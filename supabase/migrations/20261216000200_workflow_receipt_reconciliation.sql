-- Reconcile a lost usage acknowledgement without entering the tool path.
create function public.reconcile_workflow_operation_usage(
  p_id uuid,p_worker uuid,p_fence bigint,p_node text,p_tool text,p_input_digest text,
  p_elapsed_ms bigint,p_outcome text,p_response_received boolean
) returns jsonb language plpgsql security definer set search_path='' as $body$
declare prior private.workflow_operation_resources%rowtype;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode='42501';
  end if;

  -- Serialize with the original writer before deciding a receipt is absent.
  perform 1 from private.durable_jobs where id=p_id for update;
  select * into prior from private.workflow_operation_resources
    where job_id=p_id and fence=p_fence and node=p_node and worker_id=p_worker;

  if not found then
    -- The existing writer validates the current fence, lease, scope and definition.
    return public.record_workflow_operation_usage(p_id,p_worker,p_fence,p_node,p_tool,
      p_input_digest,p_elapsed_ms,p_outcome,p_response_received);
  end if;
  if (prior.tool,prior.input_digest,prior.elapsed_ms,prior.outcome,prior.response_received)
      is distinct from (p_tool,p_input_digest,p_elapsed_ms,p_outcome,p_response_received) then
    raise exception 'Operation resource receipt conflict' using errcode='23505';
  end if;

  -- An immutable matching receipt remains evidence after the lease closes.
  return jsonb_build_object('state','already_recorded','job_id',p_id,'node',p_node,
    'fence',p_fence,'receipt_digest',prior.receipt_digest);
end
$body$;

revoke all on function public.reconcile_workflow_operation_usage(uuid,uuid,bigint,text,text,text,bigint,text,boolean)
  from public,anon,authenticated,service_role;
grant execute on function public.reconcile_workflow_operation_usage(uuid,uuid,bigint,text,text,text,bigint,text,boolean)
  to service_role;
