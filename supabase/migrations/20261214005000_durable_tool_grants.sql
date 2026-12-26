begin;
-- One pure inspection of a specific durable prompt. The journal cannot issue a grant.
alter table private.local_ai_runs
  add column tool_grant jsonb,
  add column tool_invocation uuid,
  add column tool_state text,
  add constraint local_grant_shape check (
    (tool_grant is null and tool_invocation is null and tool_state is null)
    or (tool_grant is not null and mode='team' and agent_policy is not null and parent_id is null
        and (tool_invocation is null)=(tool_state is null)
        and (tool_state is null or tool_state in ('requested','returned','rejected'))));

alter function private.local_ai_projection(private.durable_jobs,private.local_ai_runs)
  rename to local_ai_projection_without_grant;
create function private.local_ai_projection(j private.durable_jobs,r private.local_ai_runs)
returns jsonb language sql stable security invoker set search_path='' as $$
  select private.local_ai_projection_without_grant(j,r) ||
    case when (r).tool_grant is null then '{}'::jsonb else
      jsonb_build_object('grant',(r).tool_grant,'tool_state',(r).tool_state,'tool_invocation',(r).tool_invocation) end
$$;
revoke all on function private.local_ai_projection(private.durable_jobs,private.local_ai_runs)
  from public,anon,authenticated,service_role;

create function private.submit_granted_objective_impl(p_id uuid,p_workspace uuid,p_mode text,p_prompt text,
  p_max_output integer,p_refs jsonb,p_policy jsonb,p_grant jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare prior boolean; value jsonb;
begin
  if jsonb_typeof(p_grant) is distinct from 'object' or p_grant-array['agent','tool']<>'{}'::jsonb
    or coalesce(p_grant->>'agent','') not in ('answer','analyze','compose','outline','critique')
    or coalesce(p_grant->>'tool','') not in ('text_stats','sha256','line_diff')
    or (p_grant->>'agent'<>'answer' and not coalesce((p_policy->'roles') ? (p_grant->>'agent'),false)) then
    raise exception 'Invalid grant' using errcode='22023';
  end if;
  perform pg_advisory_xact_lock(hashtextextended(p_id::text,0));
  prior:=exists(select from private.durable_jobs where id=p_id);
  value:=private.submit_agent_objective_impl(p_id,p_workspace,p_mode,p_prompt,p_max_output,p_refs,p_policy);
  if prior then
    if value->'grant' is distinct from p_grant then
      raise exception 'Grant changed' using errcode='23505';
    end if;
  else
    update private.local_ai_runs set tool_grant=p_grant where id=p_id;
  end if;
  return value||jsonb_build_object('grant',p_grant);
end $$;

create function public.submit_granted_objective(p_id uuid,p_workspace uuid,p_mode text,p_prompt text,
  p_max_output integer,p_refs jsonb,p_policy jsonb,p_grant jsonb)
returns jsonb language sql security invoker set search_path='' as $$
  select private.submit_granted_objective_impl(p_id,p_workspace,p_mode,p_prompt,p_max_output,p_refs,p_policy,p_grant)
$$;
revoke all on function private.submit_granted_objective_impl(uuid,uuid,text,text,integer,jsonb,jsonb,jsonb),
  public.submit_granted_objective(uuid,uuid,text,text,integer,jsonb,jsonb,jsonb) from public,anon,authenticated,service_role;
grant execute on function private.submit_granted_objective_impl(uuid,uuid,text,text,integer,jsonb,jsonb,jsonb),
  public.submit_granted_objective(uuid,uuid,text,text,integer,jsonb,jsonb,jsonb) to authenticated;

create function private.local_grant_context_impl(p_id uuid,p_worker uuid,p_fence bigint)
returns jsonb language plpgsql security definer set search_path='' as $$
declare ctx jsonb; permission jsonb;
begin
  ctx:=private.read_local_ai_context_impl(p_id,p_worker,p_fence);
  select tool_grant into permission from private.local_ai_runs where id=p_id;
  if permission is null then return ctx; end if;
  return ctx||jsonb_build_object('grant',permission);
end $$;
create or replace function public.read_local_ai_context(p_id uuid,p_worker uuid,p_fence bigint)
returns jsonb language sql security invoker set search_path='' as $$
  select private.local_grant_context_impl(p_id,p_worker,p_fence)
$$;

create function private.consume_local_tool_impl(p_id uuid,p_worker uuid,p_fence bigint,
  p_agent text,p_tool text,p_invocation uuid,p_state text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare ctx jsonb; r private.local_ai_runs%rowtype; actor uuid; workspace uuid;
begin
  ctx:=private.read_local_ai_context_impl(p_id,p_worker,p_fence);
  actor:=(ctx->>'actor_id')::uuid;
  workspace:=(ctx->>'workspace_id')::uuid;
  select * into strict r from private.local_ai_runs where id=p_id for update;
  if p_invocation is null or r.tool_grant is distinct from jsonb_build_object('agent',p_agent,'tool',p_tool)
    or (p_agent<>'answer' and not ((r.agent_policy->'roles') ? p_agent)) then
    raise exception 'Tool denied' using errcode='42501';
  end if;
  if p_state='requested' then
    if r.tool_invocation is not null then return jsonb_build_object('state','spent'); end if;
    perform pg_advisory_xact_lock(hashtextextended(workspace::text||actor::text,731));
    delete from private.local_tool_activity where id in (
      select id from private.local_tool_activity where workspace_id=workspace and actor_id=actor
        order by created_at desc,id offset 499);
    insert into private.local_tool_activity(id,workspace_id,actor_id,agent,tool,state)
      values(p_invocation,workspace,actor,p_agent,p_tool,p_state);
    update private.local_ai_runs set tool_invocation=p_invocation,tool_state=p_state where id=p_id;
    return jsonb_build_object('state',p_state,'invocation',p_invocation,'prompt',r.prompt);
  elsif p_state in ('returned','rejected') and r.tool_invocation=p_invocation and r.tool_state='requested' then
    update private.local_ai_runs set tool_state=p_state where id=p_id;
    update private.local_tool_activity set state=p_state
      where id=p_invocation and workspace_id=workspace and actor_id=actor and agent=p_agent and tool=p_tool and state='requested';
    return jsonb_build_object('state',p_state,'invocation',p_invocation);
  end if;
  raise exception 'Tool transition denied' using errcode='42501';
end $$;
create function public.consume_local_tool(p_id uuid,p_worker uuid,p_fence bigint,
  p_agent text,p_tool text,p_invocation uuid,p_state text)
returns jsonb language sql security invoker set search_path='' as $$
  select private.consume_local_tool_impl(p_id,p_worker,p_fence,p_agent,p_tool,p_invocation,p_state)
$$;
revoke all on function private.local_grant_context_impl(uuid,uuid,bigint),
  private.consume_local_tool_impl(uuid,uuid,bigint,text,text,uuid,text),
  public.consume_local_tool(uuid,uuid,bigint,text,text,uuid,text) from public,anon,authenticated,service_role;
grant execute on function private.local_grant_context_impl(uuid,uuid,bigint),
  private.consume_local_tool_impl(uuid,uuid,bigint,text,text,uuid,text),
  public.consume_local_tool(uuid,uuid,bigint,text,text,uuid,text) to service_role;
commit;
