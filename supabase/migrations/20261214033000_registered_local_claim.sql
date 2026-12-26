-- One durable queue and one lease transition. Registered workers advertise
-- only their independently pinned deployment's approved workspace scope.
begin;
create function private.claim_durable_job_scoped_impl(
  p_worker uuid,p_lease_seconds integer,p_kinds text[],p_route jsonb,p_workspaces uuid[]
) returns jsonb language plpgsql security definer set search_path='' as $$
declare j private.durable_jobs%rowtype; engine text; identity text; maximum integer;
begin
  if p_worker is null or p_lease_seconds is null or p_lease_seconds not between 1 and 60
    or p_kinds is null or cardinality(p_kinds) not between 1 and 8
    or array_position(p_kinds,null) is not null
    or not p_kinds <@ array['chat_response','comparison','agent_run','knowledge_ingest','team_run','workflow_run','local_chat','gemini_chat','local_speech']::text[] then
    raise exception 'Invalid claim' using errcode='22023';
  end if;
  if p_route is not null then
    if p_kinds is distinct from array['local_chat']::text[]
      or p_workspaces is null or cardinality(p_workspaces) not between 1 and 100
      or array_position(p_workspaces,null) is not null
      or jsonb_typeof(p_route) is distinct from 'object'
      or octet_length(p_route::text)>1024
      or p_route->>'mode' is distinct from 'registered'
      or (p_route-array['mode','alias','engine','artifact_digest','inventory_digest','revision','device','device_identity','max_output'])<>'{}'::jsonb
      or not (p_route ?& array['mode','alias','engine','artifact_digest','inventory_digest','revision','device','device_identity','max_output'])
      or coalesce(p_route->>'artifact_digest','') !~ '^[0-9a-f]{64}$'
      or coalesce(p_route->>'inventory_digest','') !~ '^[0-9a-f]{64}$'
      or coalesce(p_route->>'revision','') !~ '^[a-zA-Z0-9._-]{1,80}$'
      or coalesce(p_route->>'engine','') not in ('llama.cpp','transformers')
      or jsonb_typeof(p_route->'max_output') is distinct from 'number'
      or coalesce(p_route->>'max_output','') !~ '^[0-9]{1,3}$' then
      raise exception 'Invalid registered deployment' using errcode='22023';
    end if;
    maximum:=(p_route->>'max_output')::integer;
    engine:=case when p_route->>'engine'='llama.cpp' then 'llama' else 'transformers' end;
    identity:=p_route->>'device_identity';
    if maximum not between 1 and 512
      or not coalesce((p_route->>'device'='cpu' and identity='cpu') or
        (p_route->>'device'='cuda' and identity ~ '^GPU-[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$'
         and identity<>'GPU-00000000-0000-0000-0000-000000000000'),false)
      or p_route->>'alias' is distinct from 'thinkframe-local-'||(p_route->>'artifact_digest')||'-'||engine||'-'||identity then
      raise exception 'Invalid registered resource' using errcode='22023';
    end if;
  elsif p_workspaces is not null then
    raise exception 'Invalid legacy claim' using errcode='22023';
  end if;
  perform private.reap_durable_jobs_impl(20);
  select q.* into j from private.durable_jobs q
    where q.state='queued' and q.kind=any(p_kinds) and q.available_at<=clock_timestamp()
      and q.deadline>clock_timestamp() and q.cancel_requested_at is null and q.attempt<q.max_attempts
      and private.job_actor_allowed(q.workspace_id,q.actor_id)
      and (q.kind<>'local_chat' or exists(
        select from private.local_ai_runs r where r.id=q.id and r.expires_at>clock_timestamp() and
          ((p_route is null and (r.model_route is null or r.model_route->>'mode'='legacy'))
           or (p_route is not null and q.workspace_id=any(p_workspaces) and r.max_output<=maximum and
             (r.model_route=p_route or (r.model_route is null and q.attempt=0
              and r.objective_checkpoint_version=0 and not exists(
                select from private.local_specialist_tasks t where t.root=q.id)))))))
    order by q.available_at,q.created_at,q.id limit 1 for update of q skip locked;
  if not found then return null; end if;
  if not private.job_actor_allowed(j.workspace_id,j.actor_id) then return null; end if;
  if p_route is not null then
    -- Bind before publishing the running lease. A crash after commit cannot
    -- leave an unbound registered attempt or let a different device steal it.
    update private.local_ai_runs set model_route=p_route
      where id=j.id and (model_route=p_route or model_route is null);
    if not found then return null; end if;
  end if;
  update private.durable_jobs set state='running',worker_id=p_worker,
    attempt=attempt+1,fence=fence+1,lease_until=least(deadline,clock_timestamp()+make_interval(secs=>p_lease_seconds)),
    heartbeat_at=clock_timestamp(),updated_at=clock_timestamp()
    where id=j.id returning * into j;
  perform private.record_job_event(j,'CLAIMED');
  return private.job_projection(j);
end $$;
revoke all on function private.claim_durable_job_scoped_impl(uuid,integer,text[],jsonb,uuid[])
  from public,anon,authenticated,service_role;
create or replace function private.claim_durable_job_impl(p_worker uuid,p_lease_seconds integer,p_kinds text[])
returns jsonb language sql security definer set search_path='' as $$
  select private.claim_durable_job_scoped_impl(p_worker,p_lease_seconds,p_kinds,null,null)
$$;
create function public.claim_registered_local_job(p_worker uuid,p_lease_seconds integer,p_route jsonb,p_workspaces uuid[])
returns jsonb language plpgsql security definer set search_path='' as $$
begin
  if p_route is null then raise exception 'Registered route required' using errcode='22023'; end if;
  return private.claim_durable_job_scoped_impl(p_worker,p_lease_seconds,array['local_chat']::text[],p_route,p_workspaces);
end $$;
revoke all on function public.claim_registered_local_job(uuid,integer,jsonb,uuid[])
  from public,anon,authenticated,service_role;
grant execute on function public.claim_registered_local_job(uuid,integer,jsonb,uuid[]) to service_role;
commit;
