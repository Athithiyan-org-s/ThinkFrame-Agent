-- AAI-06 / AAI-08: human-authored bounded local model/tool graphs.
-- Reuse the root durable job, checkpoint and tool activity journal. The child
-- grants contain authority and receipts, never independently runnable jobs.
begin;

alter table private.local_ai_runs add column explicit_plan jsonb
  check(explicit_plan is null or (mode='team' and parent_id is null and tool_grant is null
    and agent_policy is not null and jsonb_typeof(explicit_plan)='object'
    and octet_length(explicit_plan::text)<=4096));

create table private.local_node_tool_grants (
  objective_id uuid not null references private.local_ai_runs(id) on delete cascade,
  workspace_id uuid not null,
  actor_id uuid not null,
  task_id text not null check(task_id ~ '^[a-z][a-z0-9_-]{0,23}$' and task_id not in ('answer','plan')),
  agent text not null check(agent in ('answer','analyze','outline','critique','compose')),
  tool text not null check(tool in ('text_stats','sha256','line_diff')),
  payload_digest text not null check(payload_digest ~ '^[a-f0-9]{64}$'),
  expires_at timestamptz not null,
  position integer not null check(position between 1 and 3),
  invocation_id uuid unique,
  claim_worker uuid,
  claim_fence bigint,
  state text check(state in ('requested','returned','rejected')),
  dispatched_at timestamptz,
  revoked_at timestamptz,
  result jsonb,
  primary key(objective_id,task_id),
  unique(objective_id,position),
  check((invocation_id is null)=(state is null)
    and (invocation_id is null)=(claim_worker is null)
    and (invocation_id is null)=(claim_fence is null)
    and (dispatched_at is null or invocation_id is not null)
    and (revoked_at is null or dispatched_at is null)
    and (state is distinct from 'returned' or dispatched_at is not null)
    and (state is not distinct from 'returned')=(result is not null)
    and (result is null or (jsonb_typeof(result)='object' and octet_length(result::text)<=512)))
);
alter table private.local_node_tool_grants enable row level security;
alter table private.local_node_tool_grants force row level security;
revoke all on private.local_node_tool_grants from public,anon,authenticated,service_role;

create or replace function private.local_ai_projection(j private.durable_jobs,r private.local_ai_runs)
returns jsonb language sql stable security invoker set search_path='' as $$
  select private.local_ai_projection_without_grant(j,r) ||
    case when (r).tool_grant is null then '{}'::jsonb else
      jsonb_build_object('grant',(r).tool_grant,'tool_state',(r).tool_state,
        'tool_invocation',(r).tool_invocation,'tool_task_id',(r).tool_task_id,
        'tool_payload_digest',(r).tool_payload_digest,'tool_dispatched_at',(r).tool_dispatched_at,
        'tool_revoked_at',(r).tool_revoked_at) end ||
    case when (r).explicit_plan is null then '{}'::jsonb else
      jsonb_build_object('explicit_plan',(r).explicit_plan,'node_tool_activity',(
        select jsonb_agg(jsonb_build_object('task_id',g.task_id,'agent',g.agent,'tool',g.tool,
          'payload_digest',g.payload_digest,'expires_at',g.expires_at,'invocation_id',g.invocation_id,
          'dispatched_at',g.dispatched_at,'revoked_at',g.revoked_at,
          'state',case when g.revoked_at is not null then 'revoked'
                       when g.state is not null then g.state
                       when g.expires_at<=statement_timestamp() then 'expired'
                       else 'available' end) order by g.position)
        from private.local_node_tool_grants g
        where g.objective_id=(r).id and g.workspace_id=(j).workspace_id and g.actor_id=(j).actor_id
      )) end
$$;

create or replace function private.local_grant_context_impl(p_id uuid,p_worker uuid,p_fence bigint)
returns jsonb language plpgsql security definer set search_path='' as $$
declare ctx jsonb; r private.local_ai_runs%rowtype;
begin
  ctx:=private.read_local_ai_context_impl(p_id,p_worker,p_fence);
  select * into strict r from private.local_ai_runs where id=p_id;
  if r.explicit_plan is not null then
    return ctx||jsonb_build_object('explicit_plan',r.explicit_plan);
  elsif r.tool_grant is not null then
    return ctx||jsonb_build_object('grant',r.tool_grant);
  end if;
  return ctx;
end $$;

create function private.submit_mixed_objective_impl(p_id uuid,p_workspace uuid,p_mode text,p_prompt text,
  p_max_output integer,p_refs jsonb,p_policy jsonb,p_plan jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); node jsonb; dependency text; node_id text; role_name text;
  known text[]:=array[]::text[]; deps text[]; position integer:=0; models integer:=0; tools integer:=0;
  prior boolean; j private.durable_jobs%rowtype; r private.local_ai_runs%rowtype; value jsonb;
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor) then
    raise exception 'Forbidden' using errcode='42501';
  end if;
  if p_mode is distinct from 'team' or p_id is null
    or jsonb_typeof(p_plan) is distinct from 'object' or octet_length(p_plan::text)>4096
    or p_plan-array['explicit','tasks']<>'{}'::jsonb or p_plan->'explicit' is distinct from 'true'::jsonb
    or jsonb_typeof(p_plan->'tasks') is distinct from 'array'
    or jsonb_typeof(p_policy->'roles') is distinct from 'array' then
    raise exception 'Invalid explicit objective' using errcode='22023';
  end if;
  if jsonb_array_length(p_plan->'tasks') not between 1 and 3 then
    raise exception 'Invalid explicit objective length' using errcode='22023';
  end if;
  for node in select n.value from jsonb_array_elements(p_plan->'tasks') as n(value) loop
    if jsonb_typeof(node) is distinct from 'object'
       or jsonb_typeof(node->'id') is distinct from 'string'
       or jsonb_typeof(node->'role') is distinct from 'string'
       or jsonb_typeof(node->'after') is distinct from 'array' then
      raise exception 'Invalid explicit assignment' using errcode='22023';
    end if;
    node_id:=node->>'id'; role_name:=node->>'role'; deps:=array[]::text[];
    if node_id !~ '^[a-z][a-z0-9_-]{0,23}$' or node_id in ('answer','plan') or node_id=any(known)
       or jsonb_array_length(node->'after')>2 then
      raise exception 'Invalid assignment identity' using errcode='22023';
    end if;
    for dependency in select d.value from jsonb_array_elements_text(node->'after') as d(value) loop
      if dependency is null or not dependency=any(known) or dependency=any(deps) then
        raise exception 'Invalid assignment dependency' using errcode='22023';
      end if;
      deps:=array_append(deps,dependency);
    end loop;
    if role_name='tool' then
      tools:=tools+1;
      if node-array['id','role','after','agent','tool','consent']<>'{}'::jsonb
        or node->'consent' is distinct from 'true'::jsonb
        or coalesce(node->>'tool','') not in ('text_stats','sha256','line_diff')
        or coalesce(node->>'agent','') not in ('answer','analyze','outline','critique','compose')
        or (node->>'agent'<>'answer' and not coalesce((p_policy->'roles') ? (node->>'agent'),false)) then
        raise exception 'Explicit tool consent required' using errcode='42501';
      end if;
    else
      models:=models+1;
      if node-array['id','role','after','objective']<>'{}'::jsonb
        or role_name not in ('analyze','outline','critique','compose')
        or not coalesce((p_policy->'roles') ? role_name,false)
        or jsonb_typeof(node->'objective') is distinct from 'string'
        or length(node->>'objective')>220 or length(btrim(node->>'objective'))<1 then
        raise exception 'Invalid model assignment' using errcode='22023';
      end if;
    end if;
    known:=array_append(known,node_id);
  end loop;
  if tools<1 or coalesce(p_policy->>'support_tokens','') !~ '^[0-9]{1,3}$'
     or (p_policy->>'support_tokens')::integer<models then
    raise exception 'Invalid support budget' using errcode='22023';
  end if;

  perform pg_advisory_xact_lock(hashtextextended(p_id::text,0));
  prior:=exists(select from private.durable_jobs where id=p_id);
  value:=private.submit_agent_objective_impl(p_id,p_workspace,p_mode,p_prompt,p_max_output,p_refs,p_policy);
  select * into strict j from private.durable_jobs where id=p_id and workspace_id=p_workspace
    and actor_id=actor for update;
  select * into strict r from private.local_ai_runs where id=p_id for update;
  if prior then
    if r.explicit_plan is distinct from p_plan or r.tool_grant is not null then
      raise exception 'Explicit objective changed' using errcode='23505';
    end if;
  else
    update private.local_ai_runs set explicit_plan=p_plan where id=p_id returning * into r;
    for node in select n.value from jsonb_array_elements(p_plan->'tasks') as n(value) loop
      position:=position+1;
      if node->>'role'='tool' then
        insert into private.local_node_tool_grants(objective_id,workspace_id,actor_id,task_id,agent,tool,
          payload_digest,expires_at,position)
          values(p_id,p_workspace,actor,node->>'id',node->>'agent',node->>'tool',
            encode(sha256(convert_to(r.prompt,'UTF8')),'hex'),least(j.deadline,r.expires_at),position);
      end if;
    end loop;
  end if;
  return private.local_ai_projection(j,r);
end $$;

create function public.submit_mixed_objective(p_id uuid,p_workspace uuid,p_mode text,p_prompt text,
  p_max_output integer,p_refs jsonb,p_policy jsonb,p_plan jsonb)
returns jsonb language sql security invoker set search_path='' as $$
  select private.submit_mixed_objective_impl(p_id,p_workspace,p_mode,p_prompt,p_max_output,p_refs,p_policy,p_plan)
$$;

create function private.consume_mixed_tool_impl(p_id uuid,p_worker uuid,p_fence bigint,p_task text,p_tool text,
  p_invocation uuid,p_state text,p_digest text,p_result jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare ctx jsonb; r private.local_ai_runs%rowtype; g private.local_node_tool_grants%rowtype;
  actor uuid; workspace uuid; actual_digest text; names text[]; field text; bound integer;
begin
  ctx:=private.read_local_ai_context_impl(p_id,p_worker,p_fence);
  actor:=(ctx->>'actor_id')::uuid; workspace:=(ctx->>'workspace_id')::uuid;
  select * into strict r from private.local_ai_runs where id=p_id;
  select * into g from private.local_node_tool_grants where objective_id=p_id and task_id=p_task
    and workspace_id=workspace and actor_id=actor for update;
  if not found or r.explicit_plan is null or r.tool_grant is not null
    or g.tool is distinct from p_tool
    or r.objective_checkpoint->'proposal' is distinct from r.explicit_plan
    or not (coalesce((r.objective_checkpoint->'started') ? p_task,false)
      or (p_state='observe' and coalesce((r.objective_checkpoint->'outputs') ? p_task,false)))
    or not exists (
      select 1 from jsonb_array_elements(r.explicit_plan->'tasks') n
      where n->>'id'=p_task and n->>'role'='tool' and n->>'agent'=g.agent and n->>'tool'=g.tool
        and n->'consent'='true'::jsonb
        and not exists(select 1 from jsonb_array_elements_text(n->'after') dep
          where not coalesce((r.objective_checkpoint->'outputs') ? dep,false))
    ) then
    raise exception 'Tool node denied' using errcode='42501';
  end if;
  actual_digest:=encode(sha256(convert_to(r.prompt,'UTF8')),'hex');
  if actual_digest is distinct from g.payload_digest then
    raise exception 'Tool payload changed' using errcode='42501';
  end if;
  if p_state='observe' then
    if p_invocation is not null or p_digest is not null or p_result is not null then
      raise exception 'Invalid observation' using errcode='22023';
    end if;
    if g.state='returned' and g.revoked_at is null then
      return jsonb_build_object('state','returned','invocation',g.invocation_id,'agent_id',p_task,
        'tool',g.tool,'payload_digest',g.payload_digest,'result',g.result);
    end if;
    return jsonb_build_object('state','unavailable');
  elsif p_state='requested' then
    if p_invocation is null or p_digest is not null or p_result is not null then
      raise exception 'Invalid request' using errcode='22023';
    end if;
    if g.revoked_at is not null then return jsonb_build_object('state','revoked'); end if;
    if g.expires_at<=clock_timestamp() then return jsonb_build_object('state','expired'); end if;
    if g.invocation_id is not null then return jsonb_build_object('state','spent'); end if;
    perform pg_advisory_xact_lock(hashtextextended(workspace::text||actor::text,731));
    delete from private.local_tool_activity where id in (
      select id from private.local_tool_activity where workspace_id=workspace and actor_id=actor
        and (objective_id is null or state<>'requested') order by created_at desc,id offset 499);
    insert into private.local_tool_activity(id,workspace_id,actor_id,agent,tool,state,objective_id,agent_id,payload_digest)
      values(p_invocation,workspace,actor,g.agent,g.tool,'requested',p_id,p_task,g.payload_digest);
    update private.local_node_tool_grants set invocation_id=p_invocation,claim_worker=p_worker,
      claim_fence=p_fence,state='requested' where objective_id=p_id and task_id=p_task;
    return jsonb_build_object('state','requested','invocation',p_invocation,'agent_id',p_task,
      'tool',g.tool,'payload_digest',g.payload_digest,'prompt',r.prompt);
  end if;

  if g.revoked_at is not null or g.expires_at<=clock_timestamp() or g.state is distinct from 'requested'
    or (g.invocation_id,g.claim_worker,g.claim_fence,g.payload_digest)
       is distinct from (p_invocation,p_worker,p_fence,p_digest) then
    raise exception 'Tool claim changed' using errcode='42501';
  end if;
  if p_state='dispatch' and g.dispatched_at is null and p_result is null then
    perform 1 from public.workspace_members where workspace_id=workspace and user_id=actor for share;
    if not private.job_actor_allowed(workspace,actor) then
      raise exception 'Tool authority withdrawn' using errcode='42501';
    end if;
    -- One-use fence is committed before the Rust socket is opened.
    update private.local_node_tool_grants set dispatched_at=clock_timestamp()
      where objective_id=p_id and task_id=p_task;
    update private.local_tool_activity set dispatched_at=clock_timestamp()
      where id=p_invocation and objective_id=p_id and agent_id=p_task and state='requested';
    if not found then raise exception 'Tool history unavailable' using errcode='42501'; end if;
  elsif p_state='authorize' and g.dispatched_at is not null and p_result is null then
    null;
  elsif p_state in ('returned','rejected') and g.dispatched_at is not null then
    if p_state='returned' then
      if jsonb_typeof(p_result) is distinct from 'object' or octet_length(p_result::text)>512 then
        raise exception 'Invalid tool result' using errcode='22023';
      end if;
      if g.tool='sha256' then
        if p_result is distinct from jsonb_build_object('sha256',g.payload_digest) then
          raise exception 'Tool digest mismatch' using errcode='22023';
        end if;
      else
        names:=case when g.tool='text_stats' then array['bytes','characters','lines','words']
                    else array['added','removed','unchanged'] end;
        bound:=case when g.tool='text_stats' then 16384 else 512 end;
        if not p_result ?& names or p_result-names<>'{}'::jsonb then
          raise exception 'Invalid tool result fields' using errcode='22023';
        end if;
        foreach field in array names loop
          if jsonb_typeof(p_result->field) is distinct from 'number'
             or (p_result->>field) !~ '^[0-9]{1,5}$' then
            raise exception 'Invalid tool result value' using errcode='22023';
          end if;
          if (p_result->>field)::integer>bound then
            raise exception 'Invalid tool result bound' using errcode='22023';
          end if;
        end loop;
        if (g.tool='text_stats' and (p_result->>'bytes')::integer<>octet_length(r.prompt))
           or (g.tool='line_diff' and greatest((p_result->>'added')::integer,
             (p_result->>'removed')::integer)+(p_result->>'unchanged')::integer>512) then
          raise exception 'Invalid tool result binding' using errcode='22023';
        end if;
      end if;
    elsif p_result is not null then
      raise exception 'Unexpected tool result' using errcode='22023';
    end if;
    update private.local_tool_activity set state=p_state
      where id=p_invocation and objective_id=p_id and agent_id=p_task and state='requested';
    if not found then raise exception 'Tool history unavailable' using errcode='42501'; end if;
    update private.local_node_tool_grants set state=p_state,result=p_result
      where objective_id=p_id and task_id=p_task;
  else
    raise exception 'Tool transition denied' using errcode='42501';
  end if;
  return jsonb_build_object('state',p_state,'invocation',p_invocation,'agent_id',p_task,
    'tool',g.tool,'payload_digest',g.payload_digest,'result',p_result);
end $$;

create function public.consume_mixed_tool(p_id uuid,p_worker uuid,p_fence bigint,p_task text,p_tool text,
  p_invocation uuid,p_state text,p_digest text,p_result jsonb)
returns jsonb language sql security invoker set search_path='' as $$
  select private.consume_mixed_tool_impl(p_id,p_worker,p_fence,p_task,p_tool,p_invocation,p_state,p_digest,p_result)
$$;

create function private.revoke_mixed_tool_impl(p_workspace uuid,p_id uuid,p_task text,p_consent boolean)
returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); j private.durable_jobs%rowtype; r private.local_ai_runs%rowtype;
  g private.local_node_tool_grants%rowtype;
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor) or p_consent is distinct from true then
    raise exception 'Forbidden' using errcode='42501';
  end if;
  select * into j from private.durable_jobs where id=p_id and workspace_id=p_workspace
    and actor_id=actor and kind='local_chat' for update;
  if not found then raise exception 'Unavailable' using errcode='42501'; end if;
  select * into r from private.local_ai_runs where id=p_id and expires_at>clock_timestamp() for update;
  if not found or r.explicit_plan is null then raise exception 'Unavailable' using errcode='42501'; end if;
  select * into g from private.local_node_tool_grants where objective_id=p_id and task_id=p_task
    and workspace_id=p_workspace and actor_id=actor for update;
  if not found then raise exception 'Unavailable' using errcode='42501'; end if;
  if g.revoked_at is not null then return private.local_ai_projection(j,r); end if;
  if j.state not in ('queued','running') or g.dispatched_at is not null or g.expires_at<=clock_timestamp() then
    raise exception 'Tool permission already spent or unavailable' using errcode='23505';
  end if;
  if g.invocation_id is not null then
    update private.local_tool_activity set state='rejected' where id=g.invocation_id
      and objective_id=p_id and agent_id=p_task and state='requested' and dispatched_at is null;
    if not found then raise exception 'Tool history unavailable' using errcode='42501'; end if;
  end if;
  update private.local_node_tool_grants set revoked_at=clock_timestamp(),
    state=case when invocation_id is null then null else 'rejected' end
    where objective_id=p_id and task_id=p_task;
  return private.local_ai_projection(j,r);
end $$;

create function public.revoke_mixed_tool(p_workspace uuid,p_id uuid,p_task text,p_consent boolean)
returns jsonb language sql security invoker set search_path='' as $$
  select private.revoke_mixed_tool_impl(p_workspace,p_id,p_task,p_consent)
$$;

revoke all on function private.submit_mixed_objective_impl(uuid,uuid,text,text,integer,jsonb,jsonb,jsonb),
  public.submit_mixed_objective(uuid,uuid,text,text,integer,jsonb,jsonb,jsonb),
  private.consume_mixed_tool_impl(uuid,uuid,bigint,text,text,uuid,text,text,jsonb),
  public.consume_mixed_tool(uuid,uuid,bigint,text,text,uuid,text,text,jsonb),
  private.revoke_mixed_tool_impl(uuid,uuid,text,boolean),public.revoke_mixed_tool(uuid,uuid,text,boolean)
  from public,anon,authenticated,service_role;
grant execute on function private.submit_mixed_objective_impl(uuid,uuid,text,text,integer,jsonb,jsonb,jsonb),
  public.submit_mixed_objective(uuid,uuid,text,text,integer,jsonb,jsonb,jsonb),
  private.revoke_mixed_tool_impl(uuid,uuid,text,boolean),public.revoke_mixed_tool(uuid,uuid,text,boolean)
  to authenticated;
grant execute on function private.consume_mixed_tool_impl(uuid,uuid,bigint,text,text,uuid,text,text,jsonb),
  public.consume_mixed_tool(uuid,uuid,bigint,text,text,uuid,text,text,jsonb) to service_role;
commit;
