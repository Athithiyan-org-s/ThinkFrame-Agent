-- Unit 119. Give every neural authority poll the same current entitlement
-- gate while keeping receipt collection available after authority changes.
begin;
alter function public.neural_context(uuid,uuid,bigint) rename to neural_context_before_inflight_entitlement;
alter function public.neural_context_before_inflight_entitlement(uuid,uuid,bigint) set schema private;
revoke all on function private.neural_context_before_inflight_entitlement(uuid,uuid,bigint)
  from public,anon,authenticated,service_role;
create function public.neural_context(p_id uuid,p_worker uuid,p_fence bigint) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare context jsonb;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode='42501';
  end if;
  context:=private.neural_context_before_inflight_entitlement(p_id,p_worker,p_fence);
  if context is null or not exists(select 1 from private.durable_jobs j
      where j.id=p_id and j.kind='neural_media' and j.state='running'
        and j.worker_id=p_worker and j.fence=p_fence and j.cancel_requested_at is null
        and j.lease_until>clock_timestamp() and j.deadline>clock_timestamp()
        and private.job_actor_allowed(j.workspace_id,j.actor_id)
        and private.entitlement_job_allowed(j.workspace_id,j.kind,j.id,false))
  then return null; end if;
  return context;
end
$body$;
revoke all on function public.neural_context(uuid,uuid,bigint) from public,anon,authenticated,service_role;
grant execute on function public.neural_context(uuid,uuid,bigint) to service_role;

create or replace function public.record_neural_termination_request(p_id uuid,p_worker uuid,p_fence bigint,p_dispatch uuid,
  p_broker_shutdown boolean)
returns text language plpgsql security definer set search_path='' as $body$
declare j private.durable_jobs%rowtype; n private.neural_media%rowtype; tree private.route_roots%rowtype;
  binding jsonb; grant_row jsonb; cancellation jsonb; reason_value text;
begin
  if auth.role() is distinct from 'service_role' or p_broker_shutdown is null then
    raise exception 'Exact termination request binding required' using errcode='42501';
  end if;
  select r.binding into binding from private.neural_compute_holds h
    join private.neural_supervisor_releases r using(dispatch_id)
    where h.dispatch_id=p_dispatch and h.job_id=p_id and h.worker_id=p_worker and h.fence=p_fence;
  if not found then raise exception 'Exact termination request binding required' using errcode='42501'; end if;
  select * into j from private.durable_jobs where id=p_id;
  select * into n from private.neural_media where id=p_id;
  if binding->>'root_id' is not null then
    select * into tree from private.route_roots where root_id=(binding->>'root_id')::uuid;
    grant_row:=private.graph_media_grant((binding->>'root_id')::uuid,binding->>'node',p_id);
    select c into cancellation from jsonb_array_elements(tree.graph_cancellations) with ordinality records(c,ordinal)
      where c->>'node'=binding->>'node' and c->>'graph_digest'=binding->>'graph_digest'
      order by ordinal desc limit 1;
  end if;
  reason_value:=case
    when tree.stopped_at is not null then 'root_cancelled'
    when cancellation is not null and (cancellation->>'branch_root' is distinct from cancellation->>'node'
      or exists(select 1 from public.audit_events audit
        where audit.workspace_id=j.workspace_id and audit.actor_user_id=j.actor_id
          and audit.event_type='graph.nodes_cancelled'
          and audit.metadata->>'root_id'=binding->>'root_id'
          and audit.metadata->>'graph_digest'=binding->>'graph_digest'
          and audit.metadata->>'operation'='cancel_branch'
          and audit.metadata->'cancelled_nodes' ? (binding->>'node'))) then 'branch_cancelled'
    when cancellation is not null then 'node_cancelled'
    when j.cancel_requested_at is not null or j.state='cancelled' then 'job_cancelled'
    when j.deadline<=clock_timestamp() or (binding->>'deadline')::timestamptz<=clock_timestamp() then 'deadline_expired'
    when j.id is not null and not private.job_actor_allowed(j.workspace_id,j.actor_id) then 'membership_unavailable'
    when j.id is not null and not private.entitlement_job_allowed(j.workspace_id,j.kind,j.id,true) then 'entitlement_unavailable'
    when n.expires_at<=clock_timestamp() then 'source_expired'
    when n.id is null or exists(select 1 from jsonb_array_elements(jsonb_build_array(n.source,n.caption_source)) s
      where s<>'null'::jsonb and not exists(select 1 from storage.objects o
        where o.bucket_id='thinkframe-media' and o.id::text=s->>'object' and o.version=s->>'version'
          and o.name=s->>'path' and o.owner_id=j.actor_id::text)) then 'source_unavailable'
    when grant_row->>'revoked_at' is not null then 'grant_revoked'
    when (grant_row->>'expires_at')::timestamptz<=clock_timestamp() then 'grant_expired'
    when binding->>'root_id' is not null and tree.graph_digest is distinct from binding->>'graph_digest' then 'graph_revision_changed'
    when p_broker_shutdown then 'worker_shutdown'
    when j.id is null or j.state<>'running' or (j.worker_id,j.fence) is distinct from (p_worker,p_fence)
      or j.lease_until<=clock_timestamp() then 'ownership_lost'
    else 'transport_interrupted' end;
  insert into private.neural_termination_requests(dispatch_id,reason) values(p_dispatch,reason_value)
    on conflict(dispatch_id) do nothing;
  return 'RECORDED';
end
$body$;

commit;
