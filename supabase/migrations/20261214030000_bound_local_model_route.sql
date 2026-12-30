-- Persist the operator-approved model/device identity before the first durable
-- inference. A replacement worker may not change it or reinterpret old work.
begin;
alter table private.local_ai_runs add column model_route jsonb
  check (model_route is null or (jsonb_typeof(model_route)='object' and octet_length(model_route::text)<=1024));

create function private.bind_local_model_route_impl(p_id uuid,p_worker uuid,p_fence bigint,p_route jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare r private.local_ai_runs%rowtype; engine text; identity text; expected text;
begin
  perform private.read_local_ai_context_impl(p_id,p_worker,p_fence);
  select * into strict r from private.local_ai_runs where id=p_id for update;
  if r.model_route is not null then return r.model_route; end if;
  if p_route='{"mode":"legacy","alias":"thinkframe-local"}'::jsonb then
    null;
  elsif jsonb_typeof(p_route)='object' and p_route->>'mode'='registered'
    and (p_route-array['mode','alias','engine','artifact_digest','inventory_digest','revision','device','device_identity','max_output'])='{}'::jsonb
    and p_route ?& array['mode','alias','engine','artifact_digest','inventory_digest','revision','device','device_identity','max_output']
    and coalesce(p_route->>'artifact_digest','') ~ '^[0-9a-f]{64}$'
    and coalesce(p_route->>'inventory_digest','') ~ '^[0-9a-f]{64}$'
    and coalesce(p_route->>'revision','') ~ '^[a-zA-Z0-9._-]{1,80}$'
    and p_route->>'engine' in ('llama.cpp','transformers')
    and jsonb_typeof(p_route->'max_output')='number'
    and coalesce(p_route->>'max_output','') ~ '^[0-9]{1,3}$' then
    if (p_route->>'max_output')::integer not between r.max_output and 512 then
      raise exception 'Route budget denied' using errcode='22023';
    end if;
    engine:=case when p_route->>'engine'='llama.cpp' then 'llama' else 'transformers' end;
    identity:=p_route->>'device_identity';
    if not coalesce((p_route->>'device'='cpu' and identity='cpu') or
        (p_route->>'device'='cuda' and identity ~ '^GPU-[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$'
         and identity<>'GPU-00000000-0000-0000-0000-000000000000'),false) then
      raise exception 'Route device denied' using errcode='22023';
    end if;
    expected:='thinkframe-local-'||(p_route->>'artifact_digest')||'-'||engine||'-'||identity;
    if p_route->>'alias' is distinct from expected then
      raise exception 'Route alias denied' using errcode='22023';
    end if;
    if r.objective_checkpoint_version>0 or exists(select 1 from private.local_specialist_tasks where root=p_id)
        or exists(select 1 from private.durable_jobs where id=p_id and attempt>1) then
      raise exception 'Prior route unavailable' using errcode='42501';
    end if;
  else
    raise exception 'Invalid local model route' using errcode='22023';
  end if;
  update private.local_ai_runs set model_route=p_route where id=p_id;
  return p_route;
end $$;
revoke all on function private.bind_local_model_route_impl(uuid,uuid,bigint,jsonb) from public,anon,authenticated,service_role;
grant execute on function private.bind_local_model_route_impl(uuid,uuid,bigint,jsonb) to service_role;
create function public.bind_local_model_route(p_id uuid,p_worker uuid,p_fence bigint,p_route jsonb)
returns jsonb language sql security invoker set search_path='' as $$
  select private.bind_local_model_route_impl(p_id,p_worker,p_fence,p_route)
$$;
revoke all on function public.bind_local_model_route(uuid,uuid,bigint,jsonb) from public,anon,authenticated,service_role;
grant execute on function public.bind_local_model_route(uuid,uuid,bigint,jsonb) to service_role;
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
      )) end || case when (r).model_route is null then '{}'::jsonb else jsonb_build_object('model_route',(r).model_route) end
$$;

create or replace function private.local_specialist_impl(p_op text,p_worker uuid,p_id uuid,p_fence bigint,
  p_node text,p_claim uuid,p_data jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare t private.local_specialist_tasks%rowtype; r private.local_ai_runs%rowtype;
  model_count integer; node_limit integer; assignment jsonb;
begin
  if p_worker is null then raise exception 'No worker' using errcode='42501'; end if;
  if p_op='start' then
    select * into strict t from private.local_specialist_tasks where root=p_id and node=p_node;
    perform private.read_local_ai_context_impl(p_id,t.coordinator,t.fence);
    update private.local_specialist_tasks s set reserved_until=null,state='running'
      where s.root=p_id and s.node=p_node and s.fence=p_fence and s.worker=p_worker and s.claim=p_claim
        and s.state='pending' and s.request is not null
        and s.reserved_until>clock_timestamp() and s.expires_at>clock_timestamp()
        and exists(select from private.local_ai_runs a where a.id=s.root
              and a.objective_checkpoint_version=s.revision and a.objective_checkpoint->'started' ? s.node)
      returning * into t;
    if not found then raise exception 'Expired reservation' using errcode='42501'; end if;
    return jsonb_build_object('id',t.root,'node',t.node,'claim',t.claim,'fence',t.fence,'request',t.request,'model_route',(select model_route from private.local_ai_runs where id=t.root));
  end if;
  if p_op in ('claim','reserve') then
    select s.* into t from private.local_specialist_tasks s
      join private.durable_jobs j on j.id=s.root
      join private.local_ai_runs a on a.id=s.root
      where s.state='pending' and s.expires_at>clock_timestamp()
        and (
          (coalesce(a.model_route->>'mode','legacy')='legacy'
            and (p_data is null or p_data->>'alias'='thinkframe-local'))
          or (a.model_route->>'mode'='registered' and p_op='reserve'
              and p_data->>'alias'=a.model_route->>'alias'
              and p_data->>'inventory_digest'=a.model_route->>'inventory_digest')
        )
        and s.reservations<2 and (s.reserved_until is null or s.reserved_until<=clock_timestamp())
        and j.worker_id=s.coordinator and j.fence=s.fence and j.state='running'
        and j.lease_until>clock_timestamp() and j.deadline>clock_timestamp()
        and j.cancel_requested_at is null and a.expires_at>clock_timestamp()
        and a.objective_checkpoint_version=s.revision and private.job_actor_allowed(j.workspace_id,j.actor_id)
      order by s.submitted_at,s.node limit 1 for update of j,s skip locked;
    if not found then return '{}'::jsonb; end if;
    perform private.read_local_ai_context_impl(t.root,t.coordinator,t.fence);
    if p_op='reserve' then
      update private.local_specialist_tasks set worker=p_worker,claim=gen_random_uuid(),
         reserved_until=least(expires_at,clock_timestamp()+interval '8 seconds'),reservations=reservations+1
        where root=t.root and node=t.node returning * into t;
      return jsonb_build_object('id',t.root,'node',t.node,'claim',t.claim,'fence',t.fence);
    end if;
    -- Compatibility consumers claim and start atomically.
    update private.local_specialist_tasks set state='running',worker=p_worker,claim=gen_random_uuid(),reserved_until=null
      where root=t.root and node=t.node returning * into t;
    return jsonb_build_object('id',t.root,'node',t.node,'claim',t.claim,'fence',t.fence,'request',t.request,'model_route',(select model_route from private.local_ai_runs where id=t.root));
  end if;
  if p_op in ('publish','observe','adopt') then
    perform private.read_local_ai_context_impl(p_id,p_worker,p_fence);
    select * into strict r from private.local_ai_runs where id=p_id;
    if (r.objective_checkpoint->'started' ? p_node) is not true or not exists(
        select from jsonb_array_elements(r.objective_checkpoint#>'{proposal,tasks}') a
          where a->>'id'=p_node and a->>'role' in ('compose','analyze','outline','critique')) then
      raise exception 'Invalid task' using errcode='42501';
    end if;
    -- Mixed graphs contain model and tool nodes. Only the saved model
    -- assignments are eligible for the distributed specialist ledger.
    if r.explicit_plan is not null then
      if r.objective_checkpoint->'proposal' is distinct from r.explicit_plan then
        raise exception 'Explicit graph changed' using errcode='42501';
      end if;
      select n into assignment from jsonb_array_elements(r.explicit_plan->'tasks') n
        where n->>'id'=p_node and n->>'role' in ('compose','analyze','outline','critique');
      if not found or not coalesce((r.agent_policy->'roles') ? (assignment->>'role'),false)
        or exists(select from jsonb_array_elements_text(assignment->'after') dep
          where not coalesce((r.objective_checkpoint->'outputs') ? dep,false)) then
        raise exception 'Mixed specialist dependency unavailable' using errcode='42501';
      end if;
      select count(*) into model_count from jsonb_array_elements(r.explicit_plan->'tasks') n
        where n->>'role' in ('compose','analyze','outline','critique');
      node_limit:=least(256,r.max_output,(r.agent_policy->>'support_tokens')::integer/greatest(model_count,1));
      if p_op='publish' and (node_limit<1
        or jsonb_typeof(p_data->'max_output_tokens') is distinct from 'number'
        or coalesce(p_data->>'max_output_tokens','') !~ '^[0-9]{1,3}$'
        or (p_data->>'max_output_tokens')::integer not between 1 and node_limit) then
        raise exception 'Mixed specialist budget exceeded' using errcode='22023';
      end if;
    end if;
    if p_op='adopt' then
      -- The new root already holds the job lock. Ownership can only move
      -- forward, and only when no consumer has started the original request.
      update private.local_specialist_tasks s set coordinator=p_worker,fence=p_fence,worker=null,claim=null,reserved_until=null
        where s.root=p_id and s.node=p_node and s.fence<p_fence
          and s.revision=r.objective_checkpoint_version and s.expires_at>clock_timestamp()
          and s.request is not null and s.state='pending' and s.reservations<2;
    end if;
    if p_op='publish' then
      if jsonb_typeof(p_data) is distinct from 'object' or not exists(
        select from private.durable_jobs j where j.id=p_id and j.workspace_id::text=p_data->>'workspace_id'
          and (p_data->>'max_output_tokens')::integer between 1 and least(256,r.max_output)
      ) then raise exception 'Invalid budget' using errcode='22023'; end if;
      insert into private.local_specialist_tasks(root,node,coordinator,fence,revision,request,expires_at)
      select p_id,p_node,p_worker,p_fence,r.objective_checkpoint_version,p_data,
        least(j.deadline,r.expires_at,clock_timestamp()+interval '70 seconds')
        from private.durable_jobs j where j.id=p_id;
    end if;
    select * into t from private.local_specialist_tasks where root=p_id and node=p_node;
    -- A replacement coordinator may collect a completed reply, never replay
    -- an uncertain inference or accept a late result from a previous lease.
    if not found or (t.state='pending' and t.reservations>=2 and t.reserved_until<=clock_timestamp())
        or (t.state<>'completed' and (t.fence<>p_fence or t.expires_at<=clock_timestamp())) then
      return '{"state":"failed"}'::jsonb;
    end if;
    return jsonb_build_object('state',t.state,'result',t.result);
  end if;
  if p_op in ('complete','fail') then
    select * into strict t from private.local_specialist_tasks where root=p_id and node=p_node;
    perform private.read_local_ai_context_impl(p_id,t.coordinator,t.fence);
    select * into strict r from private.local_ai_runs where id=p_id;
    if r.explicit_plan is not null and p_op='complete' then
      if jsonb_typeof(p_data) is distinct from 'object'
        or coalesce(p_data->>'completion_tokens','') !~ '^[0-9]{1,3}$'
        or (p_data->>'completion_tokens')::integer not between 1 and (t.request->>'max_output_tokens')::integer
        or p_data->>'model' is distinct from 'thinkframe-local'
        or p_data->>'cost_status' is distinct from 'local_no_provider_charge'
        or jsonb_typeof(p_data->'text') is distinct from 'string'
        or length(btrim(p_data->>'text'))=0 then
        raise exception 'Invalid mixed specialist reply' using errcode='22023';
      end if;
    end if;
    update private.local_specialist_tasks s set request=null,
      state=case p_op when 'complete' then 'completed' else 'failed' end,
      result=case when p_op='complete' then p_data end
    where s.root=p_id and s.node=p_node and s.state='running' and s.fence=p_fence
      and s.worker=p_worker and s.claim=p_claim and s.expires_at>clock_timestamp()
      and exists(select from private.local_ai_runs a where a.id=s.root
        and a.objective_checkpoint_version=s.revision and a.objective_checkpoint->'started' ? s.node);
    if found then return '{"recorded":true}'::jsonb; end if;
  end if;
  raise exception 'Stale worker' using errcode='42501';
end $$;
commit;
