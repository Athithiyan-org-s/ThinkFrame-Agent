-- Recheck the exact started specialist claim after waiting for local capacity,
-- immediately before sending private prompt bytes to the registered listener.
begin;
alter function private.local_specialist_impl(text,uuid,uuid,bigint,text,uuid,jsonb)
  rename to local_specialist_route_impl;
revoke all on function private.local_specialist_route_impl(text,uuid,uuid,bigint,text,uuid,jsonb)
  from public,anon,authenticated,service_role;
create function private.local_specialist_impl(p_op text,p_worker uuid,p_id uuid,p_fence bigint,
  p_node text,p_claim uuid,p_data jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare t private.local_specialist_tasks%rowtype;
begin
  if p_op='authorize' then
    select * into strict t from private.local_specialist_tasks where root=p_id and node=p_node;
    perform private.read_local_ai_context_impl(p_id,t.coordinator,t.fence);
    if not exists(select from private.local_specialist_tasks s
      join private.local_ai_runs a on a.id=s.root where s.root=p_id and s.node=p_node
      and s.state='running' and s.fence=p_fence and s.worker=p_worker and s.claim=p_claim
      and s.request is not null and s.expires_at>clock_timestamp()
      and a.objective_checkpoint_version=s.revision and a.objective_checkpoint->'started' ? s.node
      for update of s) then
      raise exception 'Stale specialist' using errcode='42501';
    end if;
    return '{"authorized":true}'::jsonb;
  end if;
  return private.local_specialist_route_impl(p_op,p_worker,p_id,p_fence,p_node,p_claim,p_data);
end $$;
revoke all on function private.local_specialist_impl(text,uuid,uuid,bigint,text,uuid,jsonb)
  from public,anon,authenticated,service_role;
grant execute on function private.local_specialist_impl(text,uuid,uuid,bigint,text,uuid,jsonb) to service_role;
create or replace function public.local_specialist(p_op text,p_worker uuid,p_id uuid default null,p_fence bigint default null,
  p_node text default null,p_claim uuid default null,p_data jsonb default null)
returns jsonb language sql security invoker set search_path='' as $$
  select private.local_specialist_impl(p_op,p_worker,p_id,p_fence,p_node,p_claim,p_data)
$$;
commit;
