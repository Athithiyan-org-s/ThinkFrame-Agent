-- Unit 108. Bind source evidence and the live allocation to native receipts
-- before transfer, then independently gate generation publication.
begin;

create or replace function public.prepare_neural_bound_release(p_id uuid,p_worker uuid,p_fence bigint,p_dispatch uuid,
  p_request_sha text,p_input_sha text,p_checkpoint boolean,p_caption_sha text)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare b jsonb; ctx jsonb; graph jsonb; root uuid; source_proof jsonb;
begin
  if auth.role() is distinct from 'service_role' or p_checkpoint is null then
    raise exception 'Service role required' using errcode='42501';
  end if;
  select root_id into root from private.route_legs where id=p_id and graph_node is not null;
  if root is not null then perform 1 from private.route_roots where root_id=root for update; end if;
  ctx:=public.neural_context(p_id,p_worker,p_fence);
  if ctx is null or not private.entitlement_dispatch_allowed(p_id,p_worker,p_fence) then return null; end if;
  graph:=ctx->'graph_media_authorization';
  if (ctx#>>'{source,token}' is null)<>(p_input_sha is null)
    or (ctx#>>'{caption_source,token}' is null)<>(p_caption_sha is null)
    or (p_input_sha is not null and p_input_sha!~'^[a-f0-9]{64}$')
    or (p_caption_sha is not null and p_caption_sha!~'^[a-f0-9]{64}$')
    or (graph is not null and (not p_checkpoint and graph->>'source_sha256' is distinct from p_input_sha
      or graph->>'caption_sha256' is distinct from p_caption_sha)) then
    raise exception 'Exact authorized source digest required' using errcode='42501';
  end if;
  if p_checkpoint then
    b:=public.prepare_neural_checkpoint_release(p_id,p_worker,p_fence,p_dispatch,p_request_sha);
  else
    b:=public.prepare_neural_supervisor_release(p_id,p_worker,p_fence,p_dispatch);
  end if;
  if b is null or b->>'request_sha256' is distinct from p_request_sha then return null; end if;
  source_proof:=jsonb_build_object(
    'token',ctx#>>'{source,token}','object',ctx#>>'{source,object}','version',ctx#>>'{source,version}',
    'source_sha256',case when p_checkpoint then graph->>'source_sha256' else p_input_sha end,
    'input_sha256',p_input_sha,'caption_token',ctx#>>'{caption_source,token}',
    'caption_object',ctx#>>'{caption_source,object}','caption_version',ctx#>>'{caption_source,version}',
    'caption_sha256',p_caption_sha,'grant_digest',graph->>'grant_digest');
  b:=jsonb_set(b,'{allocation,source_proof}',source_proof,true);
  update private.neural_supervisor_releases set binding=b where dispatch_id=p_dispatch and receipt_id is null;
  if not found then raise exception 'Neural source binding changed' using errcode='23505'; end if;
  return private.bind_neural_speech(b,p_input_sha);
end
$body$;
revoke all on function public.prepare_neural_bound_release(uuid,uuid,bigint,uuid,text,text,boolean),
  public.prepare_neural_bound_release(uuid,uuid,bigint,uuid,text,text,boolean,text)
  from public,anon,authenticated,service_role;
grant execute on function public.prepare_neural_bound_release(uuid,uuid,bigint,uuid,text,text,boolean,text)
  to service_role;

alter function public.neural_publication_receipt(uuid,uuid,bigint,integer,uuid,boolean,jsonb,text,text,text,jsonb,uuid,uuid,text)
  rename to neural_publication_before_source_proof;
alter function public.neural_publication_before_source_proof(uuid,uuid,bigint,integer,uuid,boolean,jsonb,text,text,text,jsonb,uuid,uuid,text)
  set schema private;
revoke all on function private.neural_publication_before_source_proof(uuid,uuid,bigint,integer,uuid,boolean,jsonb,text,text,text,jsonb,uuid,uuid,text)
  from public,anon,authenticated,service_role;

create function public.neural_publication_receipt(p_id uuid,p_worker uuid,p_fence bigint,p_attempt integer,
  p_dispatch uuid,p_process_reaped boolean,p_route jsonb,p_sha text,p_input text,p_caption_input text,
  p_execution_contract jsonb,p_workspace uuid,p_actor uuid,p_bytes text default null)
returns text language plpgsql security definer set search_path='' as $body$
declare root uuid; binding jsonb; proof jsonb; ctx jsonb; graph jsonb;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode='42501';
  end if;
  if p_bytes is not null then
    select root_id into root from private.route_legs where id=p_id and graph_node is not null;
    if root is not null then perform 1 from private.route_roots where root_id=root for update; end if;
    ctx:=public.neural_context(p_id,p_worker,p_fence);
    if ctx is null or not private.entitlement_dispatch_allowed(p_id,p_worker,p_fence)
      or ctx->'route' is distinct from p_route then return 'LOST'; end if;
    graph:=ctx->'graph_media_authorization';
    if p_dispatch is not null then
      select r.binding into binding
      from private.neural_supervisor_releases r join private.neural_compute_holds h using (dispatch_id)
      join private.compute_allocations c on c.job_id=h.job_id and c.fence=h.fence and c.device=h.device
      where r.dispatch_id=p_dispatch and h.job_id=p_id and h.worker_id=p_worker and h.fence=p_fence
        and h.released_at is not null and r.receipt_id is not null
        and r.binding#>>'{allocation,identity}'=c.identity
        and r.binding->>'workspace_id'=p_workspace::text and r.binding->>'attempt'=p_attempt::text
        and r.binding->'route'=p_route and r.receipt_body::jsonb->>'outcome'='completed'
        and r.receipt_body::jsonb->>'output_sha256'=p_sha;
      proof:=binding#>'{allocation,source_proof}';
      if binding is null or binding->>'graph_digest' is distinct from graph->>'graph_digest'
        or (proof is null and (p_input is not null or p_caption_input is not null or root is not null))
        or proof->>'source_sha256' is distinct from p_input or proof->>'caption_sha256' is distinct from p_caption_input
        or proof->>'token' is distinct from ctx#>>'{source,token}'
        or proof->>'object' is distinct from ctx#>>'{source,object}'
        or proof->>'version' is distinct from ctx#>>'{source,version}'
        or proof->>'caption_token' is distinct from ctx#>>'{caption_source,token}'
        or proof->>'caption_object' is distinct from ctx#>>'{caption_source,object}'
        or proof->>'caption_version' is distinct from ctx#>>'{caption_source,version}'
        or proof->>'grant_digest' is distinct from graph->>'grant_digest' then return 'LOST'; end if;
    elsif graph is null or graph->>'source_sha256' is distinct from p_input
      or graph->>'caption_sha256' is distinct from p_caption_input then return 'LOST';
    end if;
  end if;
  return private.neural_publication_before_source_proof(p_id,p_worker,p_fence,p_attempt,p_dispatch,p_process_reaped,
    p_route,p_sha,p_input,p_caption_input,p_execution_contract,p_workspace,p_actor,p_bytes);
end
$body$;
revoke all on function public.neural_publication_receipt(uuid,uuid,bigint,integer,uuid,boolean,jsonb,text,text,text,jsonb,uuid,uuid,text)
  from public,anon,authenticated,service_role;
grant execute on function public.neural_publication_receipt(uuid,uuid,bigint,integer,uuid,boolean,jsonb,text,text,text,jsonb,uuid,uuid,text)
  to service_role;

create or replace function public.begin_neural_invocation(p_id uuid,p_worker uuid,p_fence bigint,
  p_attempt integer,p_route jsonb,p_request_sha text)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare q private.durable_jobs%rowtype; context jsonb; dispatch uuid:=gen_random_uuid(); marked text; root uuid;
begin
  if auth.role() is distinct from 'service_role' or p_attempt is null
    or p_request_sha is null or p_request_sha!~'^[a-f0-9]{64}$'
    or jsonb_typeof(p_route) is distinct from 'object' then
    raise exception 'Service-bound invocation required' using errcode='42501'; end if;
  select root_id into root from private.route_legs where id=p_id and graph_node is not null;
  if root is not null then perform 1 from private.route_roots where root_id=root for update; end if;
  select * into q from private.durable_jobs where id=p_id for update;
  if not found or q.kind<>'neural_media' or q.state<>'running'
    or (q.worker_id,q.fence,q.attempt) is distinct from (p_worker,p_fence,p_attempt)
    or q.lease_until<=clock_timestamp() or q.deadline<=clock_timestamp()
    or q.cancel_requested_at is not null then return jsonb_build_object('state','LOST'); end if;
  if exists(select from private.neural_media_longform where id=p_id) then
    raise exception 'Checkpointed execution uses its own dispatch ledger' using errcode='42501'; end if;
  context:=public.neural_context(p_id,p_worker,p_fence);
  if context is null or context->'route' is distinct from p_route then
    return jsonb_build_object('state','LOST'); end if;
  if exists(select from private.neural_invocation_attempts where job_id=p_id) then
    return jsonb_build_object('state','ALREADY_DISPATCHED'); end if;
  marked:=private.mark_durable_job_effect_impl(p_id,p_worker,p_fence);
  if marked<>'MARKED' then return jsonb_build_object('state',marked); end if;
  insert into private.neural_invocation_attempts(job_id,attempt,fence,worker_id,dispatch_id,route,request_sha256,state)
    values(p_id,p_attempt,p_fence,p_worker,dispatch,p_route,p_request_sha,'dispatched');
  return jsonb_build_object('state','DISPATCHED','job_id',p_id,'attempt',p_attempt,
    'fence',p_fence,'dispatch_id',dispatch,'request_sha256',p_request_sha);
end
$body$;

commit;
