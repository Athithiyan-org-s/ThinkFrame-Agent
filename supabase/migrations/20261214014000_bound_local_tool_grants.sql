-- AAI-06: exact-task grants using the existing local run and activity ledgers.
begin;
alter table private.local_ai_runs
  add column tool_task_id text check (tool_task_id ~ '^[a-z][a-z0-9_-]{0,23}$'),
  add column tool_payload_digest text check (tool_payload_digest ~ '^[a-f0-9]{64}$'),
  add column tool_claim_worker uuid,
  add column tool_claim_fence bigint,
  add column tool_dispatched_at timestamptz,
  add column tool_revoked_at timestamptz,
  add constraint local_tool_claim_binding check (
    (tool_task_id is null and tool_payload_digest is null and tool_claim_worker is null
      and tool_claim_fence is null and tool_dispatched_at is null)
    or (tool_task_id is not null and tool_payload_digest is not null and tool_claim_worker is not null
      and tool_claim_fence is not null and tool_invocation is not null and tool_grant is not null)),
  add constraint local_tool_revocation_binding check (
    tool_revoked_at is null or (tool_grant is not null and tool_dispatched_at is null));

alter table private.local_tool_activity
  add column objective_id uuid references private.local_ai_runs(id) on delete cascade,
  add column agent_id text check (agent_id ~ '^[a-z][a-z0-9_-]{0,23}$'),
  add column payload_digest text check (payload_digest ~ '^[a-f0-9]{64}$'),
  add column dispatched_at timestamptz,
  add constraint local_tool_history_binding check (
    (objective_id is null and agent_id is null and payload_digest is null and dispatched_at is null)
    or (objective_id is not null and agent_id is not null and payload_digest is not null));

create or replace function private.local_ai_projection(j private.durable_jobs,r private.local_ai_runs)
returns jsonb language sql stable security invoker set search_path='' as $$
  select private.local_ai_projection_without_grant(j,r) ||
    case when (r).tool_grant is null then '{}'::jsonb else
      jsonb_build_object('grant',(r).tool_grant,'tool_state',(r).tool_state,
        'tool_invocation',(r).tool_invocation,'tool_task_id',(r).tool_task_id,
        'tool_payload_digest',(r).tool_payload_digest,'tool_dispatched_at',(r).tool_dispatched_at,
        'tool_revoked_at',(r).tool_revoked_at) end
$$;

-- Caller-authored informational events cannot mutate or erase a durable claim.
create or replace function private.local_tool_journal_impl(p_workspace uuid,p_event jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); invocation uuid:=(p_event->>'id')::uuid;
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor) then
    raise exception 'Forbidden' using errcode='42501';
  end if;
  if p_event->>'state'='requested' then
    perform pg_advisory_xact_lock(hashtextextended(p_workspace::text||actor::text,731));
    delete from private.local_tool_activity where id in (
      select id from private.local_tool_activity where workspace_id=p_workspace and actor_id=actor
        and (objective_id is null or state<>'requested') order by created_at desc,id offset 499);
    insert into private.local_tool_activity(id,workspace_id,actor_id,tool,agent,state)
      values(invocation,p_workspace,actor,p_event->>'tool',p_event->>'agent','requested');
  elsif p_event->>'state' in ('returned','rejected') then
    update private.local_tool_activity set state=p_event->>'state'
      where id=invocation and workspace_id=p_workspace and actor_id=actor
        and objective_id is null and state='requested';
    if not found then raise exception 'Invocation unavailable' using errcode='23505'; end if;
  elsif p_event is not null then
    raise exception 'Invalid activity' using errcode='22023';
  end if;
  return (select coalesce(jsonb_agg(jsonb_strip_nulls(to_jsonb(t)) order by t.created_at desc,t.id),'[]'::jsonb)
    from (select * from private.local_tool_activity where workspace_id=p_workspace and actor_id=actor
      and (invocation is null or id=invocation) order by created_at desc,id limit 50) t);
end $$;

create function private.consume_bound_local_tool_impl(p_id uuid,p_worker uuid,p_fence bigint,
  p_agent text,p_task text,p_tool text,p_invocation uuid,p_state text,p_digest text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare ctx jsonb; r private.local_ai_runs%rowtype; actor uuid; workspace uuid;
  actual_digest text; task_authorized boolean;
begin
  -- Reuse the existing job/lease lock, cancellation, membership and context checks.
  ctx:=private.read_local_ai_context_impl(p_id,p_worker,p_fence);
  actor:=(ctx->>'actor_id')::uuid; workspace:=(ctx->>'workspace_id')::uuid;
  select * into strict r from private.local_ai_runs where id=p_id for update;
  if p_invocation is null or p_task is null or p_task !~ '^[a-z][a-z0-9_-]{0,23}$'
    or r.tool_grant is distinct from jsonb_build_object('agent',p_agent,'tool',p_tool)
    or p_tool not in ('text_stats','sha256','line_diff')
    or (p_agent<>'answer' and not coalesce((r.agent_policy->'roles') ? p_agent,false)) then
    raise exception 'Tool denied' using errcode='42501';
  end if;
  actual_digest:=encode(sha256(convert_to(r.prompt,'UTF8')),'hex');
  if p_state='requested' then
    if r.tool_revoked_at is not null then return jsonb_build_object('state','revoked'); end if;
    if r.tool_invocation is not null then return jsonb_build_object('state','spent'); end if;
    task_authorized:=coalesce((r.objective_checkpoint->'started') ? p_task,false)
      and case when p_agent='answer' then p_task='answer'
        else exists(
          select 1 from jsonb_array_elements(r.objective_checkpoint#>'{proposal,tasks}') as task(value)
          where task.value->>'id'=p_task and task.value->>'role'=p_agent
        ) end;
    if not task_authorized or p_digest is not null then
      raise exception 'Task is not authorized' using errcode='42501';
    end if;
    perform pg_advisory_xact_lock(hashtextextended(workspace::text||actor::text,731));
    delete from private.local_tool_activity where id in (
      select id from private.local_tool_activity where workspace_id=workspace and actor_id=actor
        and (objective_id is null or state<>'requested') order by created_at desc,id offset 499);
    insert into private.local_tool_activity(id,workspace_id,actor_id,agent,tool,state,
      objective_id,agent_id,payload_digest)
      values(p_invocation,workspace,actor,p_agent,p_tool,'requested',p_id,p_task,actual_digest);
    update private.local_ai_runs set tool_invocation=p_invocation,tool_state='requested',
      tool_task_id=p_task,tool_payload_digest=actual_digest,tool_claim_worker=p_worker,
      tool_claim_fence=p_fence where id=p_id;
    return jsonb_build_object('state','requested','invocation',p_invocation,
      'agent_id',p_task,'payload_digest',actual_digest,'prompt',r.prompt);
  end if;
  if r.tool_revoked_at is not null or r.tool_state is distinct from 'requested'
    or (r.tool_invocation,r.tool_task_id,r.tool_payload_digest,r.tool_claim_worker,r.tool_claim_fence)
      is distinct from (p_invocation,p_task,p_digest,p_worker,p_fence)
    or actual_digest is distinct from p_digest
    or not coalesce((r.objective_checkpoint->'started') ? p_task,false) then
    raise exception 'Tool claim changed' using errcode='42501';
  end if;
  if p_state='dispatch' and r.tool_dispatched_at is null then
    -- Irreversible one-use boundary. Lost acknowledgement must not replay.
    update private.local_ai_runs set tool_dispatched_at=clock_timestamp() where id=p_id;
    update private.local_tool_activity set dispatched_at=clock_timestamp()
      where id=p_invocation and objective_id=p_id and agent_id=p_task and state='requested';
    if not found then raise exception 'Missing tool activity' using errcode='42501'; end if;
  elsif p_state='authorize' and r.tool_dispatched_at is not null then
    null;
  elsif p_state in ('returned','rejected') and r.tool_dispatched_at is not null then
    update private.local_tool_activity set state=p_state
      where id=p_invocation and objective_id=p_id and agent_id=p_task and state='requested';
    if not found then raise exception 'Missing tool activity' using errcode='42501'; end if;
    update private.local_ai_runs set tool_state=p_state where id=p_id;
  else
    raise exception 'Tool transition denied' using errcode='42501';
  end if;
  return jsonb_build_object('state',p_state,'invocation',p_invocation,
    'agent_id',p_task,'payload_digest',actual_digest);
end $$;

create function public.consume_bound_local_tool(p_id uuid,p_worker uuid,p_fence bigint,
  p_agent text,p_task text,p_tool text,p_invocation uuid,p_state text,p_digest text)
returns jsonb language sql security invoker set search_path='' as $$
  select private.consume_bound_local_tool_impl(p_id,p_worker,p_fence,p_agent,p_task,p_tool,p_invocation,p_state,p_digest)
$$;
revoke all on function private.consume_bound_local_tool_impl(uuid,uuid,bigint,text,text,text,uuid,text,text),
  public.consume_bound_local_tool(uuid,uuid,bigint,text,text,text,uuid,text,text)
  from public,anon,authenticated,service_role;
grant execute on function private.consume_bound_local_tool_impl(uuid,uuid,bigint,text,text,text,uuid,text,text),
  public.consume_bound_local_tool(uuid,uuid,bigint,text,text,text,uuid,text,text) to service_role;
-- Drain older workers before activation; the old path must fail closed.
revoke execute on function private.consume_local_tool_impl(uuid,uuid,bigint,text,text,uuid,text),
  public.consume_local_tool(uuid,uuid,bigint,text,text,uuid,text) from service_role;

create function private.revoke_local_tool_impl(p_workspace uuid,p_id uuid,p_consent boolean)
returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); j private.durable_jobs%rowtype; r private.local_ai_runs%rowtype;
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor) or p_consent is distinct from true then
    raise exception 'Forbidden' using errcode='42501';
  end if;
  select * into j from private.durable_jobs where id=p_id and workspace_id=p_workspace
    and actor_id=actor and kind='local_chat' for update;
  if not found then raise exception 'Unavailable' using errcode='42501'; end if;
  select * into r from private.local_ai_runs where id=p_id and expires_at>clock_timestamp() for update;
  if not found or r.tool_grant is null then raise exception 'Unavailable' using errcode='42501'; end if;
  if r.tool_revoked_at is not null then return private.local_ai_projection(j,r); end if;
  if j.state not in ('queued','running') or r.tool_dispatched_at is not null
    or (r.tool_invocation is not null and (r.tool_task_id is null or r.tool_state<>'requested')) then
    raise exception 'Grant already spent or unavailable' using errcode='23505';
  end if;
  if r.tool_invocation is not null then
    update private.local_tool_activity set state='rejected' where id=r.tool_invocation
      and objective_id=p_id and state='requested' and dispatched_at is null;
    if not found then raise exception 'Missing tool activity' using errcode='42501'; end if;
  end if;
  update private.local_ai_runs set tool_revoked_at=clock_timestamp(),
    tool_state=case when tool_invocation is not null then 'rejected' else null end
    where id=p_id returning * into r;
  return private.local_ai_projection(j,r);
end $$;
create function public.revoke_local_tool(p_workspace uuid,p_id uuid,p_consent boolean)
returns jsonb language sql security invoker set search_path='' as $$
  select private.revoke_local_tool_impl(p_workspace,p_id,p_consent)
$$;
revoke all on function private.revoke_local_tool_impl(uuid,uuid,boolean),
  public.revoke_local_tool(uuid,uuid,boolean) from public,anon,authenticated,service_role;
grant execute on function private.revoke_local_tool_impl(uuid,uuid,boolean),
  public.revoke_local_tool(uuid,uuid,boolean) to authenticated;
commit;
