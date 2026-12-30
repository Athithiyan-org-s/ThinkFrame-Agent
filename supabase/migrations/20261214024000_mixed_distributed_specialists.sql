-- Reuse the bounded specialist ledger for saved mixed graphs.
-- Tool nodes remain exclusively in the coordinator's one-use grant ledger.
begin;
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
    return jsonb_build_object('id',t.root,'node',t.node,'claim',t.claim,'fence',t.fence,'request',t.request);
  end if;
  if p_op in ('claim','reserve') then
    select s.* into t from private.local_specialist_tasks s
      join private.durable_jobs j on j.id=s.root
      join private.local_ai_runs a on a.id=s.root
      where s.state='pending' and s.expires_at>clock_timestamp()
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
    return jsonb_build_object('id',t.root,'node',t.node,'claim',t.claim,'fence',t.fence,'request',t.request);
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
