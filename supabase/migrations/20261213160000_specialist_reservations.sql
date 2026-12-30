begin;
-- Reserve only an identity. Keep the prompt inside the ledger until the
-- consumer atomically starts. Reassign at most once before this boundary.
alter table private.local_specialist_tasks
  add column reserved_until timestamptz,
  add column reservations integer not null default 0 check(reservations between 0 and 2);
create or replace function private.local_specialist_impl(p_op text,p_worker uuid,p_id uuid,p_fence bigint,
  p_node text,p_claim uuid,p_data jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare t private.local_specialist_tasks%rowtype; r private.local_ai_runs%rowtype;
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
