-- Observe scoped assignments and shared capacity separately. A snapshot reserves nothing.
begin;
create function public.objective_specialist_capacity(p_workspace uuid) returns jsonb
language plpgsql security definer set search_path='' as $$
declare
  a uuid:=auth.uid();
  inventory jsonb;
  item jsonb;
  listener private.compute_listeners%rowtype;
  active integer;
  claimed integer;
  waiting integer;
  fresh boolean;
  allowed boolean;
  blocked boolean;
  free integer;
  rows_ jsonb:='[]';
begin
  inventory:=public.compute_availability(p_workspace);
  if a is null or inventory->>'actor_id' is distinct from a::text
    or inventory->>'workspace_id' is distinct from p_workspace::text then
    raise exception 'Workspace unavailable' using errcode='42501'; end if;
  for item in select value from jsonb_array_elements(inventory->'listeners')
    where value#>>'{route,mode}'='registered' limit 64 loop
    select * into listener from private.compute_listeners
      where route=item->'route' and p_workspace=any(workspaces)
        and identity=encode(sha256(convert_to((item->'route')::text,'UTF8')),'hex');
    if not found then continue; end if;
    allowed:=coalesce(item->'policy_allowed'='true'::jsonb and not (inventory->'denied' ? 'local_chat'),false);
    fresh:=coalesce(least(listener.seen_at,listener.profile_at,listener.context_at)>clock_timestamp()-interval '45 seconds'
      and listener.profile_at is not null and listener.context_at is not null,false);
    select count(*) into active from private.compute_allocations x join private.durable_jobs j
      on j.id=x.job_id and x.fence=j.fence
      where x.identity=listener.identity and j.state='running' and j.lease_until>clock_timestamp();
    select count(*) filter(where t.state='running'),count(*) filter(where t.state='pending')
      into claimed,waiting from private.local_specialist_tasks t join private.durable_jobs j
      on j.id=t.root and j.fence=t.fence and j.worker_id=t.coordinator
      join private.compute_allocations x on x.job_id=t.root and x.fence=t.fence
      where x.identity=listener.identity and j.actor_id=a and j.workspace_id=p_workspace
        and j.state='running' and t.expires_at>clock_timestamp() and j.lease_until>clock_timestamp();
    blocked:=exists(select from private.neural_compute_holds h where h.device=listener.device and h.released_at is null)
      or (listener.device='cpu' and exists(select from private.neural_delegated_speech_holds where released_at is null));
    free:=case when allowed and fresh and item->'available'='true'::jsonb
      and private.compute_free(listener.device,listener.identity,listener.slots)
      then greatest(0,listener.slots-active) else 0 end;
    rows_:=rows_||jsonb_build_array(jsonb_build_object('alias',listener.route->>'alias',
      'revision',listener.route->>'revision','observed_at',listener.seen_at,'fresh',fresh,
      'active_leases',case when allowed then active end,'own_running',claimed,'own_pending',waiting,
      'hold',case when allowed then blocked end,'free_slots',case when fresh and allowed then free end,
      'state',case when not allowed then 'unauthorized' when not fresh then 'stale'
        when blocked then 'held' when free>0 then 'available' when active>0 then 'busy' else 'constrained' end));
  end loop;
  return jsonb_build_object('actor_id',a,'workspace_id',p_workspace,'items',rows_);
end $$;
revoke all on function public.objective_specialist_capacity(uuid) from public,anon,authenticated,service_role;
grant execute on function public.objective_specialist_capacity(uuid) to authenticated;
commit;
