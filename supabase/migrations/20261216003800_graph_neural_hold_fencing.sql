-- Unit 102: include independently held neural allocations in graph uncertainty.
-- Preserve historical graph outcome/reservation logic and existing grants.
begin;
create function private.neural_hold_requires_reconciliation(p_dispatch uuid)
returns boolean language sql stable security definer set search_path='' as $body$
  select exists(select 1 from private.neural_compute_holds h
    left join private.neural_delegated_speech_holds s on s.dispatch_id=h.dispatch_id
    left join private.durable_jobs j on j.id=h.job_id
    where h.dispatch_id=p_dispatch
      and (h.released_at is null or (s.invocation_id is not null and s.released_at is null))
      and not coalesce(j.state='running' and j.fence=h.fence and j.worker_id=h.worker_id
        and j.lease_until>statement_timestamp() and j.deadline>statement_timestamp()
        and j.cancel_requested_at is null,false))
$body$;
revoke all on function private.neural_hold_requires_reconciliation(uuid) from public,anon,authenticated,service_role;
create index neural_supervisor_graph_root on private.neural_supervisor_releases ((binding->>'root_id'))
  where binding->>'root_id' is not null;
create index neural_compute_hold_history_job on private.neural_compute_holds(job_id);

create or replace function private.graph_revision_job_unresolved(p_id uuid)
returns boolean language sql stable security definer set search_path='' as $body$
  select exists(select 1 from private.neural_compute_holds h where h.job_id=p_id
      and private.neural_hold_requires_reconciliation(h.dispatch_id))
    or exists(select 1 from private.durable_jobs j where j.id=p_id and (
    j.state='reconciliation_required'
    or exists(select 1 from private.local_prompt_reservations p where p.run_id=j.id and (
      p.dispatch_state='uncertain' or p.dispatch_state='dispatched' and (
        j.state not in ('queued','running') or (p.worker_id,p.fence) is distinct from (j.worker_id,j.fence))))
    or private.graph_gemini_request_unresolved(j.id)
    or exists(select 1 from private.gemini_chat_runs g where g.objective_root_id=j.id
      and private.graph_gemini_request_unresolved(g.id))
    or exists(select 1 from private.objective_dispatches d where d.root=j.id
      and private.graph_gemini_request_unresolved(d.child))
    or exists(select 1 from private.route_legs l where l.id=j.id and (
      l.media_reservation_state='unresolved'
      or l.media_reservation_state='reserved' and j.state not in ('queued','running')))
    or exists(select 1 from private.neural_media_chunk_attempts a where a.job_id=j.id
      and a.process_released_at is null and (
        a.state='interrupted' or j.state not in ('queued','running')
        or (a.worker_id,a.fence) is distinct from (j.worker_id,j.fence)))))
$body$;
revoke all on function private.graph_revision_job_unresolved(uuid) from public,anon,authenticated,service_role;

create or replace function private.graph_root_unresolved(p_root uuid)
returns boolean language sql stable security definer set search_path='' as $body$
  select coalesce((select r.graph_history_unresolved or r.graph_media_history_uncertain
    or private.graph_revision_job_unresolved(r.root_id)
    or exists(select 1 from private.neural_supervisor_releases receipt
      where receipt.binding->>'root_id'=r.root_id::text
        and private.neural_hold_requires_reconciliation(receipt.dispatch_id))
    or exists(select 1 from jsonb_array_elements(r.graph_attempt_tombstones) t
      join private.neural_compute_holds h on h.job_id::text=t->>'id'
      where private.neural_hold_requires_reconciliation(h.dispatch_id))
    or exists(select 1 from private.route_legs l where l.root_id=r.root_id
      and private.graph_revision_job_unresolved(l.id))
    or exists(select 1 from private.local_prompt_reservations p
      left join private.durable_jobs j on j.id=p.run_id
      where p.root_id=r.root_id and (p.dispatch_state='uncertain'
        or p.dispatch_state='dispatched' and (j.id is null or j.state not in ('queued','running')
          or (p.worker_id,p.fence) is distinct from (j.worker_id,j.fence))))
    or exists(select 1 from jsonb_array_elements(r.graph_authorizations) g
      join public.ai_free_quota_reservations q on q.request_id::text=g->>'request_id'
      where g->>'action'='gemini' and q.workspace_id=root_job.workspace_id and q.user_id=root_job.actor_id
        and q.graph_admission_grant_digest=g->>'grant_digest'
        and private.graph_gemini_request_unresolved(q.request_id))
    or exists(select 1 from jsonb_array_elements(r.graph_attempt_tombstones) t
      cross join lateral jsonb_array_elements_text(t->'unresolved_provider_requests') request_id
      where not exists(select 1 from public.ai_free_quota_reservations q
          where q.request_id=request_id::uuid and q.workspace_id=root_job.workspace_id and q.user_id=root_job.actor_id)
        or private.graph_gemini_request_unresolved(request_id::uuid))
    from private.route_roots r join private.durable_jobs root_job on root_job.id=r.root_id
    where r.root_id=p_root),false)
$body$;
revoke all on function private.graph_root_unresolved(uuid) from public,anon,authenticated,service_role;

create or replace function private.graph_node_unresolved(p_root uuid,p_node text,p_job uuid)
returns boolean language sql stable security definer set search_path='' as $body$
  select private.graph_revision_job_unresolved(p_job)
    or exists(select 1 from private.neural_supervisor_releases receipt
      where receipt.binding->>'root_id'=p_root::text and receipt.binding->>'node'=p_node
        and private.neural_hold_requires_reconciliation(receipt.dispatch_id))
    or exists(select 1 from private.route_roots r cross join lateral jsonb_array_elements(r.graph_attempt_tombstones) t
      join private.neural_compute_holds h on h.job_id::text=t->>'id'
      where r.root_id=p_root and t->>'node'=p_node and private.neural_hold_requires_reconciliation(h.dispatch_id))
    or exists(
    select 1 from private.route_roots r cross join lateral jsonb_array_elements(r.graph_attempt_tombstones) t
    where r.root_id=p_root and t->>'node'=p_node and (
      t->'history_unresolved'='true'::jsonb or t->'media_history_unresolved'='true'::jsonb
      or exists(select 1 from jsonb_array_elements_text(t->'unresolved_provider_requests') request_id
        where not exists(select 1 from public.ai_free_quota_reservations q where q.request_id=request_id::uuid)
          or private.graph_gemini_request_unresolved(request_id::uuid))))
$body$;
revoke all on function private.graph_node_unresolved(uuid,text,uuid) from public,anon,authenticated,service_role;

create or replace function private.neural_replacement_allowed(p_previous uuid,p_workspace uuid,p_actor uuid)
returns boolean language sql security definer set search_path='' as $body$
  select exists(
    select 1 from private.durable_jobs j
    join private.neural_media n on n.id=j.id
    join private.neural_invocation_attempts a on a.job_id=j.id and a.state='reconciled'
    join private.neural_compute_holds h on h.dispatch_id=a.dispatch_id and h.released_at is not null
    join private.neural_supervisor_releases r on r.dispatch_id=h.dispatch_id and r.receipt_id is not null
    join private.neural_release_decisions d on d.dispatch_id=h.dispatch_id
      and d.decision='confirm_release' and d.primary_receipt_id=r.receipt_id
    where j.id=p_previous and j.workspace_id=p_workspace and j.actor_id=p_actor
      and j.kind='neural_media' and j.state in ('failed','cancelled','reconciliation_required')
      and j.result is null and n.artifact is null and j.finished_at is not null
      and n.expires_at>clock_timestamp() and private.job_actor_allowed(p_workspace,p_actor)
      and private.entitlement_job_allowed(p_workspace,'neural_media',j.id,true)
      -- Retained signed graph lineage is authoritative even if a route leg
      -- was later removed. This standalone RPC cannot escape the graph budget.
      and r.binding->>'root_id' is null and r.binding->>'node' is null
      and r.binding->>'graph_revision' is null
      and not exists(select 1 from private.route_legs l where l.id=j.id)
      and not exists(select 1 from private.neural_media_longform f where f.id=j.id)
      and not exists(select 1 from private.neural_replacement_lineage x where x.previous_job=j.id)
      and not exists(select 1 from private.neural_compute_holds x where x.job_id=j.id and x.released_at is null)
      and not exists(select 1 from private.neural_delegated_speech_holds x where x.job_id=j.id
        and (x.released_at is null or x.receipt_id is distinct from d.speech_receipt_id))
      and (n.source is null or exists(select 1 from private.vision_sources(p_workspace,p_actor) x where x=n.source))
      and (n.caption_source is null or exists(select 1 from private.vision_sources(p_workspace,p_actor) x where x=n.caption_source))
      and exists(select 1 from private.compute_listeners l where l.route=n.route and p_workspace=any(l.workspaces)
        and l.seen_at>clock_timestamp()-interval '45 seconds'
        and private.compute_free(l.device,l.identity,l.slots))
      and (n.route->>'family' not in ('speech-caption-srt','speech-caption-vtt','video-understanding')
        or (not exists(select 1 from private.neural_delegated_speech_holds x where x.released_at is null)
          and not exists(select 1 from private.neural_compute_holds x where x.device='cpu' and x.released_at is null)
          and not exists(select 1 from private.compute_allocations c join private.durable_jobs q
            on q.id=c.job_id and q.fence=c.fence where c.device='cpu' and q.state='running' and q.lease_until>clock_timestamp())
          and not exists(select 1 from private.durable_jobs q where q.kind='local_speech' and q.state='running')))
  )
$body$;
revoke all on function private.neural_replacement_allowed(uuid,uuid,uuid) from public,anon,authenticated,service_role;

-- The route-leg ordinal is not the graph revision. Bind current reviewed
-- graph revision and route ordinal separately for new dispatches only.
-- Existing immutable bindings/receipts are intentionally unchanged.

create or replace function public.prepare_neural_supervisor_release(p_id uuid,p_worker uuid,p_fence bigint,p_dispatch uuid)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare j private.durable_jobs%rowtype; a private.neural_invocation_attempts%rowtype;
  h private.neural_compute_holds%rowtype; c private.compute_allocations%rowtype;
  l private.route_legs%rowtype; ctx jsonb; g jsonb; b jsonb; expiry timestamptz; graph_revision_value integer;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode='42501'; end if;
  select * into j from private.durable_jobs where id=p_id for update;
  if not found or j.state<>'running' or j.kind<>'neural_media'
    or (j.worker_id,j.fence) is distinct from (p_worker,p_fence)
    or j.lease_until<=clock_timestamp() or j.deadline<=clock_timestamp()
    or j.cancel_requested_at is not null then return null; end if;
  select * into a from private.neural_invocation_attempts where dispatch_id=p_dispatch for update;
  if not found or (a.job_id,a.worker_id,a.fence,a.attempt) is distinct from
    (p_id,p_worker,p_fence,j.attempt) or a.state<>'dispatched' then return null; end if;
  select * into h from private.neural_compute_holds where dispatch_id=p_dispatch for update;
  if not found or h.released_at is not null or h.kind<>'invocation'
    or (h.job_id,h.worker_id,h.fence) is distinct from (p_id,p_worker,p_fence) then return null; end if;
  select * into c from private.compute_allocations where job_id=p_id and fence=p_fence;
  if not found or c.device is distinct from h.device then return null; end if;
  ctx:=public.neural_context(p_id,p_worker,p_fence);
  if ctx is null or ctx->'route' is distinct from a.route then return null; end if;
  g:=ctx->'graph_media_authorization';
  select * into l from private.route_legs where id=p_id and graph_node is not null;
  if l.root_id is not null then
    select t.graph_revision into graph_revision_value from private.route_roots t
      where t.root_id=l.root_id and t.graph_digest=g->>'graph_digest';
    if not found then return null; end if;
  elsif g is not null and g<>'null'::jsonb then return null;
  end if;
  expiry:=j.deadline;
  if g is not null then expiry:=least(expiry,(g->>'expires_at')::timestamptz); end if;
  if expiry<=clock_timestamp() then return null; end if;
  b:=jsonb_build_object('schema','thinkframe.neural-supervisor-binding.v1',
    'dispatch_id',p_dispatch,'job_id',p_id,'workspace_id',j.workspace_id,
    'attempt',a.attempt,'fence',p_fence,'worker_id',p_worker,
    'root_id',l.root_id,'node',l.graph_node,'graph_revision',graph_revision_value,
    'graph_digest',g->>'graph_digest','route',a.route,
    'allocation',jsonb_build_object('identity',c.identity,'device',c.device,'opened_at',c.opened_at,'route_revision',l.revision),
    'request_sha256',a.request_sha256,'deadline',expiry,
    'key_id',encode(sha256(private.neural_supervisor_key()),'hex'),'opened_at',h.opened_at);
  -- Preparing twice is not permission to transfer a second invocation.
  insert into private.neural_supervisor_releases(dispatch_id,binding) values(p_dispatch,b)
    on conflict(dispatch_id) do nothing;
  if not found then return null; end if;
  return b;
end
$body$;

create or replace function public.prepare_neural_checkpoint_release(p_id uuid,p_worker uuid,p_fence bigint,
  p_dispatch uuid,p_request_sha text)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare j private.durable_jobs%rowtype; a private.neural_media_chunk_attempts%rowtype;
  h private.neural_compute_holds%rowtype; c private.compute_allocations%rowtype;
  l private.route_legs%rowtype; ctx jsonb; g jsonb; contract jsonb; part jsonb; b jsonb; expiry timestamptz; graph_revision_value integer;
begin
  if auth.role() is distinct from 'service_role' or coalesce(p_request_sha,'')!~'^[a-f0-9]{64}$' then
    raise exception 'Service-bound checkpoint required' using errcode='42501'; end if;
  select * into j from private.durable_jobs where id=p_id for update;
  if not found or j.state<>'running' or j.kind<>'neural_media'
    or (j.worker_id,j.fence) is distinct from (p_worker,p_fence)
    or j.lease_until<=clock_timestamp() or j.deadline<=clock_timestamp()
    or j.cancel_requested_at is not null then return null; end if;
  select * into a from private.neural_media_chunk_attempts where id=p_dispatch for update;
  if not found or (a.job_id,a.worker_id,a.fence) is distinct from (p_id,p_worker,p_fence)
    or a.state<>'started' then return null; end if;
  select * into h from private.neural_compute_holds where dispatch_id=p_dispatch for update;
  if not found or h.released_at is not null or h.kind<>'checkpoint'
    or (h.job_id,h.worker_id,h.fence) is distinct from (p_id,p_worker,p_fence) then return null; end if;
  select * into c from private.compute_allocations where job_id=p_id and fence=p_fence;
  if not found or c.device is distinct from h.device then return null; end if;
  ctx:=public.neural_context(p_id,p_worker,p_fence);
  g:=ctx->'graph_media_authorization';
  contract:=g->'execution_contract';
  part:=contract#>'{manifest,chunks}'->(a.ordinal-1);
  if ctx is null or g is null or part is null or part->>'input_sha256' is distinct from a.input_sha256
    or contract->>'schema' not in ('thinkframe.neural-longform-execution.v1',
      'thinkframe.neural-video-intervals.v1','thinkframe.neural-pcm-streaming.v2')
    or ctx#>>'{route,device}' is distinct from c.device
    or not private.entitlement_dispatch_allowed(p_id,p_worker,p_fence) then return null; end if;
  select * into l from private.route_legs where id=p_id and graph_node is not null;
  if not found then return null; end if;
  select t.graph_revision into graph_revision_value from private.route_roots t
    where t.root_id=l.root_id and t.graph_digest=g->>'graph_digest';
  if not found then return null; end if;
  expiry:=least(j.deadline,(g->>'expires_at')::timestamptz);
  if expiry<=clock_timestamp() then return null; end if;
  b:=jsonb_build_object('schema','thinkframe.neural-supervisor-binding.v1',
    'dispatch_id',p_dispatch,'job_id',p_id,'workspace_id',j.workspace_id,
    'attempt',j.attempt,'fence',p_fence,'worker_id',p_worker,
    'root_id',l.root_id,'node',l.graph_node,'graph_revision',graph_revision_value,
    'graph_digest',g->>'graph_digest','route',ctx->'route',
    'allocation',jsonb_build_object('identity',c.identity,'device',c.device,'opened_at',c.opened_at,'route_revision',l.revision,
      'checkpoint',jsonb_build_object('ordinal',a.ordinal,'attempt',a.attempt,
        'input_sha256',a.input_sha256,'contract_schema',contract->>'schema',
        'grant_digest',g->>'grant_digest')),
    'request_sha256',p_request_sha,'deadline',expiry,
    'key_id',encode(sha256(private.neural_supervisor_key()),'hex'),'opened_at',h.opened_at);
  insert into private.neural_supervisor_releases(dispatch_id,binding) values(p_dispatch,b)
    on conflict(dispatch_id) do nothing;
  if not found then return null; end if;
  return b;
end
$body$;

commit;
