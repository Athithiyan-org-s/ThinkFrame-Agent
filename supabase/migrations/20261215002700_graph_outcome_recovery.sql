-- Continue the existing graph controller and root ledger. Requires 005/006/009,
-- 011/012/013 and the retained media chunk contracts from 014/017 (also used by 026).
-- No historical migration, execution grant, reservation or receipt is rewritten.
begin;

alter table private.route_roots
  add column graph_scan_error_code text check(graph_scan_error_code ~ '^[A-Z0-9]{5}$'),
  add column graph_scan_error_at timestamptz,
  add column graph_history_unresolved boolean not null default false,
  add column graph_attempt_tombstones jsonb not null default '[]'::jsonb
    check(jsonb_typeof(graph_attempt_tombstones)='array'
      and jsonb_array_length(graph_attempt_tombstones)<=128
      and octet_length(graph_attempt_tombstones::text)<=1048576),
  add constraint graph_scan_error_pair check((graph_scan_error_code is null)=(graph_scan_error_at is null));

-- A currently owned provider call is in progress. Claimed calls without their
-- current durable owner, ambiguous effects and unverified settlement are not.
-- Counting and zero-cost evidence remain independent of inference consent.
create function private.graph_gemini_request_unresolved(p_id uuid)
returns boolean language sql stable security definer set search_path='' as $body$
  select exists(select 1 from public.ai_free_quota_reservations q
    left join private.durable_jobs j on j.id=q.request_id
    where q.request_id=p_id and (
      q.execution_state='ambiguous'
      or q.execution_state='claimed' and (
        j.id is null or j.state not in ('queued','running')
        or q.graph_admission_fence is not null and
          (q.graph_admission_worker,q.graph_admission_fence) is distinct from (j.worker_id,j.fence))
      or q.execution_state='settled' and not exists(
        select 1 from private.gemini_zero_cost_receipts receipt
        where receipt.request_id=q.request_id and receipt.id=q.reconciliation_id
          and receipt.account_id=q.account_id and receipt.credential_id=q.credential_id
          and (receipt.input_tokens,receipt.output_tokens,receipt.total_tokens)
            =(q.input_tokens,q.output_tokens,q.total_tokens)
          and q.cost_status='zero_verified')))
    or exists(select 1 from private.durable_jobs j where j.id=p_id and j.kind='gemini_chat'
      and (j.state='reconciliation_required' or j.state='succeeded')
      and not exists(select 1 from public.ai_free_quota_reservations q where q.request_id=j.id))
$body$;
revoke all on function private.graph_gemini_request_unresolved(uuid) from public,anon,authenticated,service_role;

-- Used by dependency projection, revision admission and root outcomes. It does
-- not release capacity or infer hardware use from an allocation interval.
create or replace function private.graph_revision_job_unresolved(p_id uuid)
returns boolean language sql stable security definer set search_path='' as $body$
  select exists(select 1 from private.durable_jobs j where j.id=p_id and (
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

-- IDs survive erasure, but erased source bytes and prompts are never rebuilt.
-- A preserved Gemini request may settle later through its independent receipt.
-- Missing proof is distinct from a still-retained, independently reconcilable
-- request. A root flag is set only when erasure removes that proof or lineage.
create function private.graph_root_unresolved(p_root uuid)
returns boolean language sql stable security definer set search_path='' as $body$
  select coalesce((select r.graph_history_unresolved or r.graph_media_history_uncertain
    or private.graph_revision_job_unresolved(r.root_id)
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

create function private.graph_node_unresolved(p_root uuid,p_node text,p_job uuid)
returns boolean language sql stable security definer set search_path='' as $body$
  select private.graph_revision_job_unresolved(p_job) or exists(
    select 1 from private.route_roots r cross join lateral jsonb_array_elements(r.graph_attempt_tombstones) t
    where r.root_id=p_root and t->>'node'=p_node and (
      t->'history_unresolved'='true'::jsonb or t->'media_history_unresolved'='true'::jsonb
      or exists(select 1 from jsonb_array_elements_text(t->'unresolved_provider_requests') request_id
        where not exists(select 1 from public.ai_free_quota_reservations q where q.request_id=request_id::uuid)
          or private.graph_gemini_request_unresolved(request_id::uuid))))
$body$;
revoke all on function private.graph_node_unresolved(uuid,text,uuid) from public,anon,authenticated,service_role;

-- Recover only identity already proved by an exact graph admission and its
-- retained quota row. Unknown job outcome, attempt ordinal, admission revision
-- and erasure timestamp remain null; no deleted private input is reconstructed.
-- These requests can still settle independently, so no permanent flag is set
-- merely because their durable job was erased before this migration existed.
with known as (
  select distinct on (r.root_id,q.request_id) r.root_id,q.request_id,
    jsonb_build_object('id',q.request_id,'node',g->>'node','revision',null,
      'graph_revision',(select (h->>'revision')::integer from jsonb_array_elements(r.graph_revisions) h
        where h->>'graph_digest'=g->>'graph_digest' limit 1),
      'kind','gemini_chat','attempt',null,'fence',q.graph_admission_fence,'state',null,'erased_at',null,
      'provider_requests',jsonb_build_array(q.request_id),
      'unresolved_provider_requests',case when private.graph_gemini_request_unresolved(q.request_id)
        then jsonb_build_array(q.request_id) else '[]'::jsonb end,
      'history_unresolved',false,'media_history_unresolved',false) as entry
  from private.route_roots r join private.durable_jobs root_job on root_job.id=r.root_id
    cross join lateral jsonb_array_elements(r.graph_authorizations) g
    join public.ai_free_quota_reservations q on q.request_id::text=g->>'request_id'
      and q.graph_admission_grant_digest=g->>'grant_digest'
  where r.graph_requested and g->>'action'='gemini' and q.workspace_id=root_job.workspace_id and q.user_id=root_job.actor_id
    and g->>'root_id'=r.root_id::text and g->>'workspace_id'=root_job.workspace_id::text
    and g->>'actor_id'=root_job.actor_id::text
    and not exists(select 1 from private.durable_jobs j where j.id=q.request_id)
  order by r.root_id,q.request_id,g->>'approved_at' desc
), retained as (
  select root_id,jsonb_agg(entry order by request_id) as entries from known group by root_id
) update private.route_roots r set graph_attempt_tombstones=retained.entries
  from retained where retained.root_id=r.root_id;

-- Count immutable IDs once while a tombstone and its soon-to-be-deleted row
-- coexist. Older admissions whose identity is not independently retained stay
-- explicitly unresolved. Neither deletion nor a model may fill that gap.
update private.route_roots r set graph_history_unresolved=true
  where r.graph_requested and r.revision<>(select count(*) from (
    select l.id from private.route_legs l where l.root_id=r.root_id and l.revision>0
    union select (t->>'id')::uuid from jsonb_array_elements(r.graph_attempt_tombstones) t
  ) known_attempts);

create function private.graph_attempt_history_guard() returns trigger
language plpgsql security definer set search_path='' as $body$
declare prior record; entry jsonb;
begin
  if old.graph_history_unresolved and not new.graph_history_unresolved
    or old.graph_media_history_uncertain and not new.graph_media_history_uncertain
    or jsonb_array_length(new.graph_attempt_tombstones)<jsonb_array_length(old.graph_attempt_tombstones) then
    raise exception 'Erased execution history cannot establish settlement' using errcode='23505'; end if;
  for prior in select value,ordinal from jsonb_array_elements(old.graph_attempt_tombstones)
    with ordinality history(value,ordinal) loop
    if new.graph_attempt_tombstones->(prior.ordinal::integer-1) is distinct from prior.value then
      raise exception 'Graph attempt erasure history is append-only' using errcode='23505'; end if;
  end loop;
  if (select count(distinct t->>'id') from jsonb_array_elements(new.graph_attempt_tombstones) t)
      <>jsonb_array_length(new.graph_attempt_tombstones) then
    raise exception 'Duplicate erased attempt identity' using errcode='23505'; end if;
  for entry in select value from jsonb_array_elements(new.graph_attempt_tombstones)
    with ordinality history(value,ordinal) where ordinal>jsonb_array_length(old.graph_attempt_tombstones) loop
    if jsonb_typeof(entry) is distinct from 'object'
      or not(entry ?& array['id','node','revision','graph_revision','kind','attempt','fence','state','erased_at',
        'provider_requests','unresolved_provider_requests','history_unresolved','media_history_unresolved'])
      or entry-array['id','node','revision','graph_revision','kind','attempt','fence','state','erased_at',
        'provider_requests','unresolved_provider_requests','history_unresolved','media_history_unresolved']<>'{}'::jsonb
      or octet_length(entry::text)>8192 or entry->>'erased_at' is null
      or not isfinite((entry->>'erased_at')::timestamptz)
      or (entry->>'erased_at')::timestamptz>clock_timestamp()
      or jsonb_typeof(entry->'history_unresolved') is distinct from 'boolean'
      or jsonb_typeof(entry->'media_history_unresolved') is distinct from 'boolean'
      or jsonb_typeof(entry->'provider_requests') is distinct from 'array'
      or jsonb_array_length(entry->'provider_requests')>64
      or jsonb_typeof(entry->'unresolved_provider_requests') is distinct from 'array'
      or not(entry->'provider_requests' @> entry->'unresolved_provider_requests')
      or not exists(select 1 from private.route_legs l join private.durable_jobs j on j.id=l.id
        where l.root_id=new.root_id and l.id=(entry->>'id')::uuid and l.graph_node is not distinct from entry->>'node'
          and l.revision=(entry->>'revision')::integer and j.fence=(entry->>'fence')::bigint
          and j.attempt=(entry->>'attempt')::integer and new.graph_revision=(entry->>'graph_revision')::integer
          and j.kind=entry->>'kind' and j.state=entry->>'state') then
      raise exception 'Exact erased graph attempt required' using errcode='23505'; end if;
  end loop;
  return new;
end
$body$;
revoke all on function private.graph_attempt_history_guard() from public,anon,authenticated,service_role;
create trigger graph_attempt_history_guard before update of graph_attempt_tombstones,graph_history_unresolved,
  graph_media_history_uncertain on private.route_roots for each row execute function private.graph_attempt_history_guard();

create function private.retain_graph_attempt_before_job_delete() returns trigger
language plpgsql security definer set search_path='' as $body$
declare leg private.route_legs%rowtype; tree private.route_roots%rowtype; requests jsonb; unresolved jsonb;
  lost_local boolean; lost_media boolean; lost_other boolean; entry jsonb;
begin
  select * into leg from private.route_legs where id=old.id and root_id<>old.id;
  if leg.id is null then return old; end if;
  select * into tree from private.route_roots where root_id=leg.root_id for update nowait;
  if tree.root_id is null or not tree.graph_requested or exists(select 1 from jsonb_array_elements(tree.graph_attempt_tombstones) t
    where t->>'id'=old.id::text) then return old; end if;
  -- Preserve an independently verified media publication before considering
  -- its storage erasure. An intact receipt must not become missing history.
  perform private.reconcile_graph_media_holds(leg.root_id);
  select * into strict leg from private.route_legs where id=old.id;
  -- Current lifetime admission revision is bounded 0..16 independently of the
  -- eight plan revisions. The 128 entries cover every per-revision node bound;
  -- this history is never truncated when later revisions remove old nodes.
  select coalesce(jsonb_agg(q.request_id order by q.request_id),'[]'::jsonb),
    coalesce(jsonb_agg(q.request_id order by q.request_id) filter(where q.execution_state='claimed'
      or private.graph_gemini_request_unresolved(q.request_id)),'[]'::jsonb)
    into requests,unresolved from public.ai_free_quota_reservations q
    where q.workspace_id=old.workspace_id and q.user_id=old.actor_id and (
      q.request_id=old.id or exists(select 1 from private.gemini_chat_runs g
        where g.id=q.request_id and g.objective_root_id=old.id)
      or exists(select 1 from private.objective_dispatches d where d.root=old.id and d.child=q.request_id));
  -- Existing governed Gemini objectives admit at most three children plus
  -- their original request. The explicit 64 ceiling retains imported bounds.
  if jsonb_array_length(requests)>64 then
    raise exception 'Retained provider request lineage exceeds its bound' using errcode='23505'; end if;
  lost_local:=exists(select 1 from private.local_prompt_reservations p where p.run_id=old.id
    and p.dispatch_state in ('dispatched','uncertain'));
  lost_media:=leg.media_reservation_state in ('reserved','unresolved')
    and not(old.attempt=0 and old.state in ('failed','cancelled'))
    or exists(select 1 from private.neural_media_chunk_attempts a where a.job_id=old.id and a.process_released_at is null);
  lost_other:=private.graph_revision_job_unresolved(old.id) and jsonb_array_length(unresolved)=0
    and not lost_media and not lost_local;
  entry:=jsonb_build_object('id',old.id,'node',leg.graph_node,'revision',leg.revision,
    'graph_revision',tree.graph_revision,'kind',old.kind,'attempt',old.attempt,'fence',old.fence,'state',old.state,
    'erased_at',clock_timestamp(),'provider_requests',requests,'unresolved_provider_requests',unresolved,
    'history_unresolved',lost_local or lost_other,'media_history_unresolved',lost_media);
  update private.route_roots set graph_attempt_tombstones=graph_attempt_tombstones||jsonb_build_array(entry),
    graph_history_unresolved=graph_history_unresolved or lost_local or lost_other,
    graph_media_history_uncertain=graph_media_history_uncertain or lost_media where root_id=leg.root_id;
  return old;
exception when lock_not_available then
  raise exception 'Graph execution history is in use; retry erasure' using errcode='40001';
end
$body$;
revoke all on function private.retain_graph_attempt_before_job_delete() from public,anon,authenticated,service_role;
-- Runs before existing source erasure and FK cascades, while exact attempt and
-- quota bindings remain available. Failure rolls back the whole deletion.
create trigger aa_retain_graph_attempt_before_job_delete before delete on private.durable_jobs
  for each row execute function private.retain_graph_attempt_before_job_delete();

-- Payload retention can cascade these proof rows before the durable job itself
-- is removed. Preserve only uncertainty, with no prompt or artifact content.
create function private.retain_erased_local_graph_uncertainty() returns trigger
language plpgsql security definer set search_path='' as $body$
begin
  if old.dispatch_state in ('dispatched','uncertain') then
    perform 1 from private.route_roots where root_id=old.root_id and graph_requested for update nowait;
    if found then update private.route_roots set graph_history_unresolved=true where root_id=old.root_id; end if;
  end if;
  return old;
exception when lock_not_available then
  raise exception 'Graph prompt settlement is in use; retry erasure' using errcode='40001';
end
$body$;
create trigger retain_erased_local_graph_uncertainty before delete on private.local_prompt_reservations
  for each row execute function private.retain_erased_local_graph_uncertainty();

create function private.retain_erased_media_graph_uncertainty() returns trigger
language plpgsql security definer set search_path='' as $body$
declare target uuid;
begin
  if old.process_released_at is null then
    select root_id into target from private.route_legs where id=old.job_id;
    if target is not null then
      perform 1 from private.route_roots where root_id=target and graph_requested for update nowait;
      if found then update private.route_roots set graph_media_history_uncertain=true where root_id=target; end if;
    end if;
  end if;
  return old;
exception when lock_not_available then
  raise exception 'Graph process release is in use; retry erasure' using errcode='40001';
end
$body$;
create trigger retain_erased_media_graph_uncertainty before delete on private.neural_media_chunk_attempts
  for each row execute function private.retain_erased_media_graph_uncertainty();

revoke all on function private.retain_erased_local_graph_uncertainty(),private.retain_erased_media_graph_uncertainty()
  from public,anon,authenticated,service_role;

create or replace function private.graph_revision_activation_blockers(p_root uuid)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare tree private.route_roots%rowtype; result jsonb:='[]'::jsonb;
begin
  select * into tree from private.route_roots where root_id=p_root;
  if tree.root_id is null then return jsonb_build_array('OBJECTIVE_UNAVAILABLE'); end if;
  if tree.stopped_at is not null then result:=result||jsonb_build_array('OBJECTIVE_CANCELLED'); end if;
  if tree.expires_at<=clock_timestamp() then result:=result||jsonb_build_array('OBJECTIVE_EXPIRED'); end if;
  if tree.graph_revision>=8 then result:=result||jsonb_build_array('PLAN_REVISION_LIMIT'); end if;
  if tree.revision>=16 then result:=result||jsonb_build_array('OBJECTIVE_ATTEMPT_LIMIT'); end if;
  if exists(select 1 from private.route_legs l join private.durable_jobs j on j.id=l.id
    where l.root_id=p_root and j.state in ('queued','running')) then
    result:=result||jsonb_build_array('ACTIVE_ATTEMPTS_REQUIRE_QUIESCENCE'); end if;
  if private.graph_root_unresolved(p_root) then
    result:=result||jsonb_build_array('UNCERTAIN_EFFECT_REQUIRES_RECONCILIATION'); end if;
  if exists(select 1 from private.route_legs l where l.root_id=p_root and l.graph_node='finish')
    or exists(select 1 from jsonb_array_elements(tree.graph_attempt_tombstones) t where t->>'node'='finish') then
    result:=result||jsonb_build_array('FINAL_ATTEMPT_ALREADY_BOUND'); end if;
  return result;
end
$body$;
revoke all on function private.graph_revision_activation_blockers(uuid) from public,anon,authenticated,service_role;

-- Cancellation and erased-attempt identity participate in the original
-- topological fold, before descendant readiness or partial fan-in is decided.
create or replace function private.review_route_graph_before_dispatch_guards(
  p_workspace uuid,p_root uuid,p_bind boolean default false,p_digest text default null
) returns jsonb language plpgsql security definer set search_path='' as $fn$
declare
  actor uuid:=auth.uid();
  t private.route_roots%rowtype;
  q private.durable_jobs%rowtype;
  src jsonb;
  plan jsonb;
  digest text;
  status text;
  nodes jsonb:='[]';
  node jsonb;
  leg uuid;
  leg_state text;
  deps text[];
  dep text;
  dep_leg uuid;
  dep_state text;
  dep_src jsonb;
  sources jsonb;
  skipped jsonb;
  unavailable jsonb;
  node_states jsonb:='{}'::jsonb;
  node_ready boolean;
  final_node boolean;
  node_state text;
  dependencies_ready boolean;
  dependencies_blocked boolean;
  dependencies_skipped boolean;
  condition jsonb;
  condition_source jsonb;
  condition_value text;
  condition_met boolean;
  first_source uuid;
  erased_attempt jsonb;
  history_gap boolean;
begin
  if actor is null or p_bind is null or not private.job_actor_allowed(p_workspace,actor)
    then raise exception 'Forbidden' using errcode='42501'; end if;
  select j.* into q from private.durable_jobs j join private.route_roots r on r.root_id=j.id
    where j.id=p_root and j.workspace_id=p_workspace and j.actor_id=actor and j.kind='local_chat'
      and r.graph_requested;
  if not found then raise exception 'Graph unavailable' using errcode='42501'; end if;
  if p_bind then
    select * into strict t from private.route_roots where root_id=p_root for update;
  else
    select * into strict t from private.route_roots where root_id=p_root;
  end if;
  src:=private.route_source(p_workspace,actor,p_root);
  if t.stopped_at is not null or t.expires_at<=clock_timestamp() then
    status:='closed';
  elsif src is null then
    status:=case when q.state in ('queued','running') then 'planning' else 'unavailable' end;
  else
    digest:=src->>'digest';
    if t.graph_plan is not null then
      if t.graph_planner_digest is distinct from digest then status:='unavailable';
      else plan:=t.graph_plan; digest:=t.graph_digest; status:='bound'; end if;
    else
      plan:=private.reviewable_graph(q.result->>'text');
      if plan is not null and exists(
        select 1 from jsonb_array_elements(plan->'tasks') n where n->>'action'='gemini'
      ) and not exists(select 1 from private.local_ai_runs r where r.id=p_root
        and left(r.prompt,128) like E'THINKFRAME PRIVATE GRAPH PLAN:\nAllowed actions: local, gemini%') then
        plan:=null;
      end if;
      if plan is not null and exists(
        select 1 from jsonb_array_elements(plan->'tasks') n where n->>'action'='tool'
      ) and not exists(select 1 from private.local_ai_runs r where r.id=p_root
        and left(r.prompt,128) like E'THINKFRAME PRIVATE GRAPH PLAN:\nAllowed actions: %tool%') then
        plan:=null;
      end if;
      if plan is not null and exists(
        select 1 from jsonb_array_elements(plan->'tasks') n where n->>'action'='knowledge'
      ) and not exists(select 1 from private.local_ai_runs r where r.id=p_root
        and left(r.prompt,128) like E'THINKFRAME PRIVATE GRAPH PLAN:\nAllowed actions: %knowledge%') then
        plan:=null;
      end if;
      if plan is not null and exists(
        select 1 from jsonb_array_elements(plan->'tasks') n where n->>'action'='media'
      ) and not exists(select 1 from private.local_ai_runs r where r.id=p_root
        and left(r.prompt,128) like E'THINKFRAME PRIVATE GRAPH PLAN:\nAllowed actions: %media%') then
        plan:=null;
      end if;
      status:=case when plan is null then 'invalid' else 'review' end;
    end if;
  end if;
  if p_bind then
    if status not in ('review','bound') or p_digest is null or p_digest is distinct from digest
      or (status='review' and t.revision<>1) then
      raise exception 'Plan changed or unavailable' using errcode='23505';
    end if;
    if status='review' then
      update private.route_roots set graph_plan=plan,graph_digest=digest where root_id=p_root;
      status:='bound';
    end if;
  end if;

  if status in ('review','bound') then
    history_gap:=t.revision<>(select count(*) from (
      select l.id from private.route_legs l where l.root_id=p_root and l.revision>0
      union select (erased->>'id')::uuid from jsonb_array_elements(t.graph_attempt_tombstones) erased
    ) known_attempts);
    for node in select value from jsonb_array_elements(plan->'tasks') loop
      select coalesce(array_agg(value),'{}'::text[]) into deps
        from jsonb_array_elements_text(node->'after');
      sources:='[]'::jsonb;
      skipped:='[]'::jsonb;
      unavailable:='[]'::jsonb;
      dependencies_ready:=true;
      dependencies_blocked:=false;
      dependencies_skipped:=false;

      if cardinality(deps)=0 then
        dep_src:=private.route_source(p_workspace,actor,p_root);
        if dep_src is null then
          dependencies_ready:=false;
        else
          sources:=jsonb_build_array(jsonb_build_object('node','planner','id',p_root,
            'digest',dep_src->>'digest','kind',dep_src->>'kind','excerpt',left(dep_src->>'excerpt',240)));
        end if;
      else
        foreach dep in array deps loop
          dep_state:=node_states->>dep;
          if dep_state='released' then
            select l.id into dep_leg from private.route_legs l
              where l.root_id=p_root and l.graph_node=dep;
            dep_src:=case when dep_leg is null then null
              else private.route_source(p_workspace,actor,dep_leg) end;
            if dep_src is null then
              dependencies_blocked:=true;
            else
              sources:=sources||jsonb_build_array(jsonb_build_object('node',dep,'id',dep_leg,
                'digest',dep_src->>'digest','kind',dep_src->>'kind','excerpt',left(dep_src->>'excerpt',240)));
            end if;
          elsif dep_state='skipped' then
            dependencies_skipped:=true;
            skipped:=skipped||jsonb_build_array(dep);
          elsif dep_state in ('failed','blocked','unavailable','closed','cancelled') then
            if node->>'id'='finish' then
              unavailable:=unavailable||jsonb_build_array(dep);
            else
              dependencies_blocked:=true;
            end if;
          else
            dependencies_ready:=false;
          end if;
          dep_leg:=null;
        end loop;
      end if;

      condition_met:=true;
      condition:=node->'when';
      if condition is not null then
        select value into condition_source from jsonb_array_elements(sources)
          where value->>'node'=condition->>'node';
        if condition_source is null then
          condition_met:=false;
        elsif condition->>'op'='exists' then
          condition_met:=true;
        else
          condition_value:=case when condition->>'field'='kind'
            then condition_source->>'kind' else condition_source->>'excerpt' end;
          condition_met:=case condition->>'op'
            when 'equals' then condition_value=condition->>'value'
            when 'not_equals' then condition_value is distinct from condition->>'value'
            when 'contains' then position(condition->>'value' in coalesce(condition_value,''))>0
            when 'not_contains' then position(condition->>'value' in coalesce(condition_value,''))=0
            else false end;
        end if;
      end if;

      select l.id,j.state into leg,leg_state from private.route_legs l
        left join private.durable_jobs j on j.id=l.id and j.workspace_id=p_workspace and j.actor_id=actor
        where l.root_id=p_root and l.graph_node=node->>'id';
      select value into erased_attempt from jsonb_array_elements(t.graph_attempt_tombstones)
        where value->>'node'=node->>'id'
        order by (value->>'revision')::integer desc nulls last,value->>'id' limit 1;
      final_node:=node->>'id'='finish';
      if leg is not null then
        if private.route_source(p_workspace,actor,leg) is not null then
          node_state:='released';
        elsif leg_state in ('failed','cancelled','reconciliation_required') then
          node_state:=case when leg_state='reconciliation_required' then 'blocked' else 'failed' end;
        elsif leg_state in ('queued','running') then
          node_state:=leg_state;
        else
          node_state:='unavailable';
        end if;
        node_ready:=false;
      elsif private.graph_node_cancelled(p_root,node->>'id') then
        node_state:='cancelled';
        node_ready:=false;
      elsif erased_attempt is not null then
        node_state:='unavailable';
        node_ready:=false;
      elsif history_gap then
        -- A legacy erased identity cannot safely be assigned to any fresh
        -- node. Preserve released evidence, but do not guess which node ran.
        node_state:='blocked';
        node_ready:=false;
      elsif dependencies_blocked and not final_node then
        node_state:='blocked';
        node_ready:=false;
      elsif not dependencies_ready then
        node_state:='waiting';
        node_ready:=false;
      elsif not condition_met or (dependencies_skipped and not final_node) then
        node_state:='skipped';
        node_ready:=false;
      elsif final_node and (dependencies_skipped or jsonb_array_length(unavailable)>0)
          and jsonb_array_length(sources)=0 then
        dep_src:=private.route_source(p_workspace,actor,p_root);
        if dep_src is null then
          node_state:='blocked';
          node_ready:=false;
        else
          sources:=jsonb_build_array(jsonb_build_object('node','planner','id',p_root,
            'digest',dep_src->>'digest','kind',dep_src->>'kind','excerpt',left(dep_src->>'excerpt',240)));
          node_state:='ready';
          node_ready:=status='bound';
        end if;
      else
        node_state:='ready';
        node_ready:=status='bound';
      end if;

      first_source:=case when jsonb_array_length(sources)>0
        then (sources->0->>'id')::uuid else null end;
      nodes:=nodes||jsonb_build_array(node||jsonb_build_object(
        'job_id',leg,'state',node_state,'ready',node_ready,'source_id',first_source,
        'attempt_erased',leg is null and erased_attempt is not null,
        'erased_attempt_state',case when leg is null then erased_attempt->>'state' end,
        'dependency_sources',sources,'skipped_dependencies',skipped,
        'unavailable_dependencies',unavailable,
        'join_released',jsonb_array_length(sources)>1));
      node_states:=node_states||jsonb_build_object(node->>'id',node_state);
    end loop;
  end if;
  return jsonb_build_object('workspace_id',p_workspace,'actor_id',actor,'id',p_root,
    'state',status,'graph_digest',case when status in ('review','bound') then digest end,'nodes',nodes);
end
$fn$;

revoke all on function private.review_route_graph_before_dispatch_guards(uuid,uuid,boolean,text)
  from public,anon,authenticated,service_role;

-- This is the current private alias of 003. Propagate the same uncertainty
-- predicate through every dependency before any operation-specific review.
create or replace function private.review_route_graph_before_auto_advance(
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
    own_uncertain:=private.graph_node_unresolved(p_root,node->>'id',j.id);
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
    node:=node||jsonb_build_object('execution_state',case when j.id is null and node->'attempt_erased'='true'::jsonb
        then coalesce(node->>'erased_attempt_state','history_erased') else coalesce(j.state,'not_dispatched') end,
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
revoke all on function private.review_route_graph_before_auto_advance(uuid,uuid,boolean,text)
  from public,anon,authenticated,service_role;

-- Erased attempts are not retained private input, reusable node identities,
-- new reservations, or candidates for automatic prompt reconstruction.
-- Preserve018's outer capability-policy filter and digest. This replaces only
-- the underlying observation projection that the existing wrapper invokes.
create or replace function private.graph_adaptation_before_capability_policy(p_workspace uuid,p_actor uuid,p_root uuid,p_graph jsonb)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare tree private.route_roots%rowtype; node jsonb; observed jsonb:='[]'::jsonb; job private.durable_jobs%rowtype;
  item jsonb; retained boolean; source jsonb; grant_row jsonb; release_refs jsonb:='[]'::jsonb; budget jsonb; capabilities jsonb;
  local_routes jsonb; hosted_routes jsonb; payload jsonb; input_left integer; output_left integer; output_ceiling integer;
begin
  select r.* into strict tree from private.route_roots r join private.durable_jobs j on j.id=r.root_id
    where r.root_id=p_root and j.workspace_id=p_workspace and j.actor_id=p_actor;
  for node in select value from jsonb_array_elements(coalesce(p_graph->'nodes','[]'::jsonb)) loop
    select * into job from private.durable_jobs where id=(node->>'job_id')::uuid
      and workspace_id=p_workspace and actor_id=p_actor;
    retained:=case when job.id is null then node->'attempt_erased' is distinct from 'true'::jsonb else case job.kind
      when 'local_chat' then exists(select 1 from private.local_ai_runs where id=job.id and expires_at>clock_timestamp())
      when 'gemini_chat' then exists(select 1 from private.gemini_chat_runs where id=job.id and expires_at>clock_timestamp())
      when 'neural_media' then exists(select 1 from private.neural_media where id=job.id and expires_at>clock_timestamp())
      when 'workflow_run' then exists(select 1 from private.tool_workflow_runs where id=job.id)
      else false end end;
    source:=case when job.id is not null then private.route_source(p_workspace,p_actor,job.id) end;
    if source is not null then
      release_refs:=release_refs||jsonb_build_array(jsonb_build_object(
        'node',node->>'id','id',job.id,'digest',source->>'digest','kind',source->>'kind'));
    end if;
    grant_row:=private.graph_model_grant(p_root,node->>'id');
    item:=jsonb_build_object('id',node->>'id','action',node->>'action','state',node->>'state',
      'job_id',job.id,'attempt',job.attempt,'fence',job.fence,'error_code',job.error_code,
      'model_id',grant_row->'selection'->>'model_id','device',grant_row->'selection'->'route'->>'device_identity',
      'context_capacity',grant_row->'selection'->'context_profile'->'effective',
      'execution_state',node->>'execution_state','blocked_reason',node->>'blocked_reason',
      'resource_wait_reason',node->>'resource_wait_reason','authorization_required',node->'authorization_required',
      'cancellation_requested',coalesce((node->>'cancellation_requested')::boolean,false),
      'retained',retained,'released',source is not null,
      'unresolved',private.graph_node_unresolved(p_root,node->>'id',job.id),
      'pre_dispatch_failure',job.id is not null and job.state in ('failed','cancelled') and job.effect_started_at is null,
      'failure_class',case when private.graph_node_unresolved(p_root,node->>'id',job.id) then 'uncertain_effect'
        when not retained then 'retention_unavailable'
        when job.state in ('failed','cancelled') and job.effect_started_at is null then 'safe_pre_dispatch_failure'
        when job.state='failed' then 'settled_execution_failure'
        when job.state='cancelled' then 'cancelled'
        when node->>'resource_wait_reason' is not null then 'resource_wait'
        when node->>'blocked_reason' is not null then 'authorization_or_dependency_blocked' else null end);
    observed:=observed||jsonb_build_array(item);
  end loop;
  select input_limit-input_reserved,output_limit-output_reserved,output_limit into input_left,output_left,output_ceiling
    from private.local_prompt_budgets where root_id=p_root;
  budget:=jsonb_build_object('remaining_attempts',16-tree.revision,
    'local_input_remaining',coalesce(input_left,65536),
    'local_output_remaining',least(coalesce(output_ceiling,5120)-tree.local_output_reserved,coalesce(output_left,5120)),
    'hosted_tokens_remaining',tree.hosted_limit-tree.hosted_reserved);
  select coalesce(jsonb_agg(to_jsonb(candidate) order by candidate.model,candidate.device,candidate.route::text,candidate.context_profile::text),'[]'::jsonb)
    into local_routes from (
      select l.route->>'alias' as model,l.route as route,l.context_profile as context_profile,
        l.device,private.compute_free(l.device,l.identity,l.slots) as available
      from private.compute_listeners l where p_workspace=any(l.workspaces)
        and l.seen_at>clock_timestamp()-interval '45 seconds'
        and l.profile_at>clock_timestamp()-interval '45 seconds'
        and l.context_at>clock_timestamp()-interval '45 seconds'
        and l.context_profile is not null order by l.device limit 16
    ) candidate;
  select coalesce(jsonb_agg(m order by m->>'model_id'),'[]'::jsonb) into hosted_routes
    from jsonb_array_elements(private.route_models(p_workspace)) m
    where m->>'primary_model'='true';
  capabilities:=jsonb_build_object('local',local_routes,'gemini',hosted_routes);
  payload:=jsonb_build_object('graph_revision',tree.graph_revision,'graph_digest',tree.graph_digest,
    'nodes',observed,'released_evidence',release_refs,'budget',budget,'capabilities',capabilities,
    'activation_blockers',private.graph_revision_activation_blockers(p_root));
  return payload||jsonb_build_object('digest',private.graph_model_payload_digest(payload));
end
$body$;

revoke all on function private.graph_adaptation_before_capability_policy(uuid,uuid,uuid,jsonb)
  from public,anon,authenticated,service_role;

create or replace function private.propose_graph_revision_impl(
  p_workspace uuid,p_root uuid,p_graph_digest text,p_revision integer,p_observation_digest text,
  p_plan jsonb,p_reason text,p_replacements jsonb,p_alternatives jsonb,p_agent jsonb
) returns jsonb language plpgsql security definer set search_path='' as $body$
declare actor uuid:=auth.uid(); tree private.route_roots%rowtype; graph jsonb; observation jsonb;
  validated jsonb; node jsonb; previous jsonb; added jsonb:='[]'::jsonb; changed jsonb:='[]'::jsonb;
  removed jsonb:='[]'::jsonb; dependencies jsonb:='[]'::jsonb; entry jsonb; proposal jsonb; prior jsonb;
  allowed_actions text[]; new_digest text; proposal_digest text; new_count integer:=0; output_sum integer:=0;
  stamp timestamptz:=clock_timestamp(); proposal_id uuid:=gen_random_uuid(); partial_result boolean;
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor)
    or p_revision is null or p_revision not between 1 and 7
    or coalesce(p_graph_digest,'') !~ '^[a-f0-9]{64}$'
    or coalesce(p_observation_digest,'') !~ '^[a-f0-9]{64}$'
    or p_reason is null or p_reason not in ('specialist_failure','capability_unavailable','dependency_failure',
      'context_changed','resource_changed','budget_changed','partial_results','owner_revision')
    or jsonb_typeof(p_replacements) is distinct from 'object' or octet_length(p_replacements::text)>2048
    or jsonb_typeof(p_alternatives) is distinct from 'array' or jsonb_array_length(p_alternatives)>15
    or octet_length(p_alternatives::text)>8192 or jsonb_typeof(p_agent) is distinct from 'object' then
    raise exception 'Invalid graph revision proposal' using errcode='22023'; end if;
  select r.* into tree from private.route_roots r join private.durable_jobs j on j.id=r.root_id
    where r.root_id=p_root and j.workspace_id=p_workspace and j.actor_id=actor
      and r.graph_requested and r.graph_digest=p_graph_digest and r.graph_revision=p_revision
      and r.stopped_at is null and r.expires_at>stamp for update of r;
  if not found then raise exception 'Graph revision changed or unavailable' using errcode='40001'; end if;
  validated:=private.reviewable_graph(p_plan::text);
  if validated is null or validated is distinct from p_plan or p_plan=tree.graph_plan then
    raise exception 'Bounded alternative graph required' using errcode='22023'; end if;
  graph:=public.review_route_graph(p_workspace,p_root,false,null);
  if graph->>'state' is distinct from 'bound' then raise exception 'Retained planner unavailable' using errcode='40001'; end if;
  observation:=private.graph_adaptation_observation(p_workspace,actor,p_root,graph);
  if observation->>'digest' is distinct from p_observation_digest then
    raise exception 'Objective observation changed' using errcode='40001'; end if;
  select array_agg(distinct value->>'action') into allowed_actions
    from jsonb_array_elements(tree.graph_revisions->0->'plan'->'tasks');
  allowed_actions:=array_append(coalesce(allowed_actions,'{}'::text[]),'local');
  if exists(select 1 from jsonb_array_elements(p_plan->'tasks') n where not n->>'action'=any(allowed_actions)) then
    raise exception 'Revision expands the original capability policy' using errcode='42501'; end if;
  for node in select value from jsonb_array_elements(p_plan->'tasks') loop
    select value into previous from jsonb_array_elements(tree.graph_plan->'tasks') where value->>'id'=node->>'id';
    if previous is null then
      if exists(select 1 from private.route_legs l where l.root_id=p_root and l.graph_node=node->>'id')
        or exists(select 1 from jsonb_array_elements(tree.graph_attempt_tombstones) erased where erased->>'node'=node->>'id')
        or exists(select 1 from jsonb_array_elements(tree.graph_revisions) h,
          lateral jsonb_array_elements_text(h->'added_nodes') historical_id where historical_id=node->>'id') then
        raise exception 'Replacement requires a new immutable node identity' using errcode='23505'; end if;
      added:=added||jsonb_build_array(node->>'id');
    elsif previous is distinct from node then
      if (exists(select 1 from private.route_legs l where l.root_id=p_root and l.graph_node=node->>'id') or exists(select 1 from jsonb_array_elements(tree.graph_attempt_tombstones) erased
        where erased->>'node'=node->>'id')) then
        raise exception 'Attempted node definitions are immutable' using errcode='23505'; end if;
      changed:=changed||jsonb_build_array(node->>'id');
    end if;
    dependencies:=dependencies||jsonb_build_array(jsonb_build_object('node',node->>'id','after',node->'after'));
    if not exists(select 1 from private.route_legs l where l.root_id=p_root and l.graph_node=node->>'id')
      and not exists(select 1 from jsonb_array_elements(tree.graph_attempt_tombstones) erased where erased->>'node'=node->>'id') then
      new_count:=new_count+1;
      if node->>'action'='local' then output_sum:=output_sum+(node->>'max_output')::integer; end if;
      if node->>'action'='gemini' and (observation->'budget'->>'hosted_tokens_remaining')::integer<=0 then
        raise exception 'Objective hosted budget exhausted' using errcode='22023'; end if;
    end if;
  end loop;
  for previous in select value from jsonb_array_elements(tree.graph_plan->'tasks') loop
    if not exists(select 1 from jsonb_array_elements(p_plan->'tasks') n where n->>'id'=previous->>'id') then
      removed:=removed||jsonb_build_array(previous->>'id');
    end if;
  end loop;
  if new_count>(observation->'budget'->>'remaining_attempts')::integer
    or output_sum>(observation->'budget'->>'local_output_remaining')::integer
    or output_sum>0 and (observation->'budget'->>'local_input_remaining')::integer<=0 then
    raise exception 'Alternative plan exceeds remaining root resources' using errcode='22023'; end if;
  if exists(select 1 from jsonb_each(p_replacements) r where jsonb_typeof(r.value)<>'string'
    or not removed ? r.key or not added ? (r.value#>>'{}'))
    or exists(select 1 from jsonb_each_text(p_replacements) r group by r.value having count(*)>1) then
    raise exception 'Invalid specialist replacement lineage' using errcode='22023'; end if;
  -- Proposed deployment alternatives are metadata, not accepted model routes.
  -- Every eventual operation still uses its own registry/tokenizer review.
  if exists(select 1 from jsonb_array_elements(p_alternatives) a where
    jsonb_typeof(a) is distinct from 'object' or a-array['node','action','model','device','reason']<>'{}'::jsonb
    or not exists(select 1 from jsonb_array_elements(p_plan->'tasks') n where n->>'id'=a->>'node')
    or coalesce(a->>'action','') not in ('local','gemini')
    or length(coalesce(a->>'model','')) not between 1 and 160
    or length(coalesce(a->>'reason','')) not between 1 and 120
    or (a->>'action'='local' and not exists(select 1 from jsonb_array_elements(observation->'capabilities'->'local') c
      where c->'route'->>'alias'=a->>'model' and c->>'device'=a->>'device'))
    or (a->>'action'='gemini' and not exists(select 1 from jsonb_array_elements(observation->'capabilities'->'gemini') c
      where c->>'model_id'=a->>'model'))) then
    raise exception 'Invalid alternative capability metadata' using errcode='22023'; end if;
  partial_result:=exists(select 1 from jsonb_array_elements_text(removed) r where not p_replacements ? r);
  new_digest:=private.graph_model_payload_digest(jsonb_build_object('root_id',p_root,
    'revision',p_revision+1,'previous_graph_digest',p_graph_digest,'plan',p_plan));
  -- Idempotence is the exact observation and candidate, not a caller-selected
  -- request ID. A retry never appends another copy or changes prior metadata.
  select p into prior from jsonb_array_elements(tree.graph_proposals) p
    where p->>'previous_graph_digest'=p_graph_digest and p->>'new_graph_digest'=new_digest
      and p->>'observation_digest'=p_observation_digest and p->>'reason'=p_reason
      and p->'replacements'=p_replacements and p->>'payload_erased_at' is null
      and (p->>'expires_at')::timestamptz>stamp limit 1;
  if prior is not null then return prior||jsonb_build_object('status','review_required'); end if;
  if jsonb_array_length(tree.graph_proposals)>=16 then raise exception 'Objective proposal limit reached' using errcode='22023'; end if;
  proposal:=jsonb_build_object('schema','thinkframe.graph-proposal.v1','id',proposal_id,
    'root_id',p_root,'workspace_id',p_workspace,'actor_id',actor,
    'previous_revision',p_revision,'revision',p_revision+1,'previous_graph_digest',p_graph_digest,
    'new_graph_digest',new_digest,'plan_digest',private.graph_model_payload_digest(p_plan),'plan',p_plan,
    'reason',p_reason,'proposing_agent',p_agent,'changed_nodes',changed,'added_nodes',added,
    'removed_nodes',removed,'replacements',p_replacements,
    'replacement_attempts',(select coalesce(jsonb_agg(jsonb_build_object('previous_node',r.key,'replacement_node',r.value,
      'previous_attempt_id',coalesce(l.id,(erased->>'id')::uuid),
      'attempt',coalesce(j.attempt,(erased->>'attempt')::integer),
      'fence',coalesce(j.fence,(erased->>'fence')::bigint),
      'state',coalesce(j.state,erased->>'state')) order by r.key),'[]'::jsonb)
      from jsonb_each_text(p_replacements) r left join private.route_legs l on l.root_id=p_root and l.graph_node=r.key
        left join private.durable_jobs j on j.id=l.id
        left join lateral (select value as erased from jsonb_array_elements(tree.graph_attempt_tombstones)
          where value->>'node'=r.key
          order by (value->>'revision')::integer desc nulls last,value->>'id' limit 1) retained on true),
    'dependencies',dependencies,
    'capability_requirements',private.graph_revision_capabilities(p_plan),'alternatives',p_alternatives,
    'released_evidence',observation->'released_evidence','observation_digest',p_observation_digest,
    'observation',observation,'partial_result',partial_result,
    'authorization_state',jsonb_build_object('plan_only',true,'carried_grants','[]'::jsonb,
      'renewal_required',(select jsonb_agg(n->>'id') from jsonb_array_elements(p_plan->'tasks') n
        where not exists(select 1 from private.route_legs l where l.root_id=p_root and l.graph_node=n->>'id')
          and not exists(select 1 from jsonb_array_elements(tree.graph_attempt_tombstones) erased where erased->>'node'=n->>'id'))),
    'created_at',stamp,'expires_at',least(tree.expires_at,stamp+interval '30 minutes'));
  proposal_digest:=private.graph_model_payload_digest(proposal);
  proposal:=proposal||jsonb_build_object('digest',proposal_digest);
  if octet_length((tree.graph_proposals||jsonb_build_array(proposal))::text)>524288 then
    raise exception 'Objective proposal storage capacity reached' using errcode='22023'; end if;
  update private.route_roots set graph_proposals=graph_proposals||jsonb_build_array(proposal) where root_id=p_root;
  return proposal||jsonb_build_object('status','review_required');
end
$body$;

revoke all on function private.propose_graph_revision_impl(uuid,uuid,text,integer,text,jsonb,text,jsonb,jsonb,jsonb)
  from public,anon,authenticated,service_role;

-- This is 011's current private alias beneath the entitlement projection.
-- Uncertain execution has priority even when root cancellation or expiry made
-- the base graph closed. Independent eligible branches may still advance.
create or replace function private.review_graph_before_entitlements(
  p_workspace uuid,p_root uuid,p_bind boolean default false,p_digest text default null
) returns jsonb language plpgsql security definer set search_path='' as $body$
declare report jsonb; tree private.route_roots%rowtype; node jsonb; nodes jsonb:='[]'::jsonb;
  final_node jsonb; outcome text; omitted boolean; unresolved boolean;
begin
  report:=private.review_route_graph_before_adaptive_revisions(p_workspace,p_root,p_bind,p_digest);
  select r.* into tree from private.route_roots r join private.durable_jobs j on j.id=r.root_id
    where r.root_id=p_root and j.workspace_id=p_workspace and j.actor_id=auth.uid();
  if not found then return report; end if;
  for node in select value from jsonb_array_elements(coalesce(report->'nodes','[]'::jsonb)) loop
    -- A cancellation annotation cannot hide an independently unresolved
    -- attempt. Descendants were already fenced by the dependency projection.
    if private.graph_node_unresolved(p_root,node->>'id',(node->>'job_id')::uuid) then
      node:=node||jsonb_build_object('ready',false,'state','blocked',
        'authorization_required',false,'blocked_reason','UNCERTAIN_EXECUTION_REQUIRES_RECONCILIATION');
    end if;
    nodes:=nodes||jsonb_build_array(node);
    if node->>'id'='finish' then final_node:=node; end if;
  end loop;
  omitted:=exists(select 1 from jsonb_array_elements(tree.graph_revisions) h where h->>'partial_result'='true')
    or jsonb_array_length(coalesce(final_node->'unavailable_dependencies','[]'::jsonb))>0;
  unresolved:=private.graph_root_unresolved(p_root);
  outcome:=case
    when unresolved then 'reconciliation_required'
    when tree.stopped_at is not null then 'cancelled'
    when tree.expires_at<=clock_timestamp() then 'expired'
    when final_node->>'state'='released' and omitted then 'partially_completed'
    when final_node->>'state'='failed' then 'failed'
    when report->>'objective_state' in ('partial','partially_completed') then 'partially_completed'
    when report->>'objective_state'='awaiting_reconciliation' then 'reconciliation_required'
    else report->>'objective_state' end;
  return report||jsonb_build_object('nodes',nodes,'graph_revision',tree.graph_revision,'objective_state',outcome,
    'omitted_work',omitted,'revision_proposal_count',jsonb_array_length(tree.graph_proposals),
    'plan_authorization_is_execution_authorization',false,
    'reconciliation_reason',case when tree.graph_history_unresolved then 'RETAINED_EXECUTION_HISTORY_UNAVAILABLE'
      when tree.graph_media_history_uncertain then 'MEDIA_HISTORY_UNAVAILABLE'
      when unresolved then 'UNSETTLED_EXECUTION_REQUIRES_RECONCILIATION' else null end,
    'execution_history_erased',jsonb_array_length(tree.graph_attempt_tombstones)>0);
end
$body$;
revoke all on function private.review_graph_before_entitlements(uuid,uuid,boolean,text)
  from public,anon,authenticated,service_role;

create index route_graph_scan_due on private.route_roots(graph_scan_at nulls first,root_id)
  where graph_requested and graph_digest is not null and stopped_at is null;

-- Keep the existing 100-root rotating scan and three workflow process slots.
-- The observer needs no operation grant: it can only append a bounded proposal
-- or observation, never consent or a reservation. Existing per-node dispatch
-- eligibility, thirty-second observation cooldown and digest dedupe remain.
create or replace function public.enqueue_pending_graph_advances(p_tools_enabled boolean)
returns integer language plpgsql security definer set search_path='' as $body$
declare root record; graph jsonb; node jsonb; eligible boolean; active_count integer;
  controller_id uuid; plan jsonb; queued integer:=0; failure_code text;
  prior_actor text:=current_setting('request.jwt.claim.sub',true);
  prior_role text:=current_setting('request.jwt.claim.role',true);
  prior_claims text:=current_setting('request.jwt.claims',true);
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode='42501'; end if;
  for root in
    select r.root_id,r.graph_digest,q.workspace_id,q.actor_id
    from private.route_roots r join private.durable_jobs q on q.id=r.root_id
    where r.graph_requested and r.graph_digest is not null and r.stopped_at is null
      and r.expires_at>clock_timestamp()
      and (r.graph_scan_error_at is null or r.graph_scan_error_at<=clock_timestamp()-interval '30 seconds')
    order by r.graph_scan_at nulls first,r.root_id limit 100 for update of r skip locked
  loop
    -- Outside the root's subtransaction: even a failed projection advances
    -- its fair-scan cursor and cannot indefinitely starve later objectives.
    update private.route_roots set graph_scan_at=clock_timestamp() where root_id=root.root_id;
    <<inspect_root>>
    begin
      if not pg_try_advisory_xact_lock(hashtextextended(root.root_id::text,80415)) then exit inspect_root; end if;
      if exists(select 1 from private.tool_workflow_runs w join private.durable_jobs j on j.id=w.id
        where w.workspace_id=root.workspace_id and w.actor_id=root.actor_id
          and j.kind='workflow_run' and j.state in ('queued','running')
          and jsonb_typeof(w.plan)='array'
          and case when w.plan->0->>'tool'='graph_advance'
            then (w.plan->0->>'input')::jsonb->>'root'=root.root_id::text else false end) then
        exit inspect_root;
      end if;
      perform set_config('request.jwt.claim.sub',root.actor_id::text,true);
      perform set_config('request.jwt.claim.role','service_role',true);
      perform set_config('request.jwt.claims',jsonb_build_object('sub',root.actor_id,'role','service_role')::text,true);
      if not private.job_actor_allowed(root.workspace_id,root.actor_id) then
        update private.route_roots set graph_scan_error_code='42501',graph_scan_error_at=clock_timestamp()
          where root_id=root.root_id;
        exit inspect_root;
      end if;
      graph:=public.review_route_graph(root.workspace_id,root.root_id,false,null);
      if graph->>'state' is distinct from 'bound' or graph->>'graph_digest' is distinct from root.graph_digest then
        update private.route_roots set graph_scan_error_code='40001',graph_scan_error_at=clock_timestamp()
          where root_id=root.root_id;
        exit inspect_root;
      end if;
      eligible:=false;
      for node in select value from jsonb_array_elements(graph->'nodes') loop
        if private.graph_node_auto_eligible(root.root_id,node,p_tools_enabled) then eligible:=true; exit; end if;
      end loop;
      update private.route_roots set graph_scan_error_code=null,graph_scan_error_at=null where root_id=root.root_id;
      if not eligible then exit inspect_root; end if;
      select count(*) into active_count from private.durable_jobs
        where workspace_id=root.workspace_id and actor_id=root.actor_id
          and kind='workflow_run' and state in ('queued','running');
      if active_count>=3 then exit inspect_root; end if;
      controller_id:=gen_random_uuid();
      plan:=jsonb_build_array(jsonb_build_object('id','advance','tool','graph_advance',
        'input',jsonb_build_object('root',root.root_id)::text));
      perform private.submit_tool_workflow_impl(controller_id,root.workspace_id,plan);
      queued:=queued+1;
    exception when others then
      -- The root's writes and any controller admission roll back together.
      -- Store only SQLSTATE, never tenant IDs, private payload or SQL messages.
      get stacked diagnostics failure_code=returned_sqlstate;
      update private.route_roots set graph_scan_error_code=failure_code,graph_scan_error_at=clock_timestamp()
        where root_id=root.root_id;
    end inspect_root;
    perform set_config('request.jwt.claim.sub',coalesce(prior_actor,''),true);
    perform set_config('request.jwt.claim.role',coalesce(prior_role,''),true);
    perform set_config('request.jwt.claims',coalesce(prior_claims,''),true);
  end loop;
  return queued;
exception when query_canceled or assert_failure then
  perform set_config('request.jwt.claim.sub',coalesce(prior_actor,''),true);
  perform set_config('request.jwt.claim.role',coalesce(prior_role,''),true);
  perform set_config('request.jwt.claims',coalesce(prior_claims,''),true);
  raise;
when others then
  perform set_config('request.jwt.claim.sub',coalesce(prior_actor,''),true);
  perform set_config('request.jwt.claim.role',coalesce(prior_role,''),true);
  perform set_config('request.jwt.claims',coalesce(prior_claims,''),true);
  raise;
end
$body$;
revoke all on function public.enqueue_pending_graph_advances(boolean) from public,anon,authenticated,service_role;
grant execute on function public.enqueue_pending_graph_advances(boolean) to service_role;

commit;

