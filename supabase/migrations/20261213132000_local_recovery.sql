begin;
-- Only an explicitly opted-in root may produce one local substitute.
alter table private.gemini_chat_runs
  add column allow_local_recovery boolean not null default false,
  add column local_recovery_job uuid,
  add column local_recovery_outcome text;
create index gemini_recovery_pending on private.gemini_chat_runs(id)
  where allow_local_recovery and local_recovery_outcome is null;

create function private.hybrid_root_impl(p_workspace uuid,p_id uuid,p_prompt text,p_max_output integer,p_consent boolean)
returns jsonb language plpgsql security definer set search_path='' as $$
declare manifest jsonb; already boolean; result jsonb;
begin
  if auth.uid() is null or not private.job_actor_allowed(p_workspace,auth.uid()) or p_consent is distinct from true then
    raise exception 'Forbidden' using errcode='42501';
  end if;
  if octet_length(p_prompt)>4000 then raise exception 'Invalid root' using errcode='22023'; end if;
  manifest:=p_prompt::jsonb;
  if manifest->>'schema' is distinct from 'thinkframe.objective.v1' or manifest->>'root' is distinct from p_id::text
    or jsonb_typeof(manifest->'task') is distinct from 'string'
    or octet_length(btrim(manifest->>'task')) not between 1 and 1200
    or jsonb_typeof(manifest->'maximum') is distinct from 'number'
    or (manifest->>'maximum')::integer not between 1 and 512 then
    raise exception 'Invalid root' using errcode='22023';
  end if;
  perform pg_advisory_xact_lock(hashtextextended(p_id::text,0));
  already:=exists(select from private.durable_jobs where id=p_id);
  result:=private.submit_gemini_chat_impl(p_id,p_workspace,p_prompt,p_max_output);
  if already then
    if not exists(select from private.gemini_chat_runs where id=p_id and allow_local_recovery) then
      raise exception 'Consent changed' using errcode='23505';
    end if;
  else
    update private.gemini_chat_runs set allow_local_recovery=true where id=p_id;
    insert into public.audit_events(actor_user_id,workspace_id,event_type,metadata)
      values(auth.uid(),p_workspace,'objective.local_recovery.authorized',jsonb_build_object('root_id',p_id));
  end if;
  return result;
end $$;
create function public.hybrid_root(p_workspace uuid,p_id uuid,p_prompt text,p_max_output integer,p_consent boolean)
returns jsonb language sql security invoker set search_path='' as $$
  select private.hybrid_root_impl(p_workspace,p_id,p_prompt,p_max_output,p_consent)
$$;
revoke all on function private.hybrid_root_impl(uuid,uuid,text,integer,boolean),public.hybrid_root(uuid,uuid,text,integer,boolean)
  from public,anon,authenticated,service_role;
grant execute on function private.hybrid_root_impl(uuid,uuid,text,integer,boolean),public.hybrid_root(uuid,uuid,text,integer,boolean)
  to authenticated;

create function private.dispatch_local_recovery_impl()
returns text language plpgsql security definer set search_path='' as $$
declare candidate record; child uuid; outcome text;
begin
  select j.workspace_id,j.actor_id,j.id,j.created_at,r.prompt::jsonb as manifest into candidate
    from private.gemini_chat_runs r join private.durable_jobs j on j.id=r.id
    where r.allow_local_recovery and r.local_recovery_outcome is null and r.objective_stopped_at is null
      and j.state='failed' and j.error_code='GEMINI_EVIDENCE_UNAVAILABLE' and j.kind='gemini_chat'
      and j.effect_started_at is null and j.cancel_requested_at is null and r.held_answer is null
      and not exists(select from public.ai_free_quota_reservations q where q.request_id=j.id)
    order by j.created_at,j.id limit 1 for update of r,j skip locked;
  if not found then return 'idle'; end if;
  if candidate.created_at<clock_timestamp()-interval '10 minutes'
    or not private.job_actor_allowed(candidate.workspace_id,candidate.actor_id) then
    outcome:='expired';
  else
    begin
      child:=gen_random_uuid();
      perform private.enqueue_local_for_actor(candidate.actor_id,child,candidate.workspace_id,'chat',
        candidate.manifest->>'task',(candidate.manifest->>'maximum')::integer,null);
      outcome:='queued';
    exception when sqlstate '22023' or sqlstate '42501' then
      outcome:='unavailable'; child:=null;
    end;
  end if;
  update private.gemini_chat_runs set local_recovery_job=child,local_recovery_outcome=outcome where id=candidate.id;
  return outcome;
end $$;
create function public.dispatch_local_recovery() returns text language sql security invoker set search_path='' as $$
  select private.dispatch_local_recovery_impl()
$$;
revoke all on function private.dispatch_local_recovery_impl(),public.dispatch_local_recovery()
  from public,anon,authenticated,service_role;
grant execute on function private.dispatch_local_recovery_impl(),public.dispatch_local_recovery() to service_role;
create or replace function private.objective_control_impl(p_workspace uuid,p_root uuid,p_stop boolean,p_active uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); stopped timestamptz; child_id uuid; recovery uuid; recovery_state text;
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor) then
    raise exception 'Forbidden' using errcode='42501';
  end if;
  select r.objective_stopped_at,r.local_recovery_job,case when r.allow_local_recovery and r.local_recovery_outcome is null
    and j.state='failed' and j.error_code='GEMINI_EVIDENCE_UNAVAILABLE' and j.effect_started_at is null
    and j.cancel_requested_at is null and r.held_answer is null and r.objective_stopped_at is null
    and j.created_at>clock_timestamp()-interval '10 minutes'
    and not exists(select from public.ai_free_quota_reservations q where q.request_id=j.id)
    then 'pending' else r.local_recovery_outcome end into stopped,recovery,recovery_state from private.gemini_chat_runs r
    join private.durable_jobs j on j.id=r.id where r.id=p_root and j.actor_id=actor
    and j.workspace_id=p_workspace and j.kind='gemini_chat' and r.expires_at>clock_timestamp()
    for update of r;
  if not found then raise exception 'Unavailable' using errcode='42501'; end if;
  if p_stop and stopped is null then
    stopped:=clock_timestamp();
    update private.gemini_chat_runs set objective_stopped_at=stopped where id=p_root;
    -- p_active covers a pre-migration child. It is restricted to the caller's
    -- own live Gemini job, with the original root marker.
    for child_id in select j.id from private.durable_jobs j join private.gemini_chat_runs r on r.id=j.id
      where j.actor_id=actor and j.workspace_id=p_workspace and j.kind='gemini_chat'
        and j.state in ('queued','running') and (j.id=p_root
          or j.id in (select d.child from private.objective_dispatches d where d.root=p_root)
          or (j.id=p_active and strpos(r.prompt,'"root":"'||p_root::text||'"')>0))
    loop
      perform private.cancel_durable_job_impl(child_id,p_workspace);
    end loop;
    if recovery is not null and exists(select from private.durable_jobs where id=recovery
      and actor_id=actor and workspace_id=p_workspace and kind='local_chat' and state in ('running','queued')) then
      perform private.cancel_durable_job_impl(recovery,p_workspace);
    end if;
    insert into public.audit_events(actor_user_id,workspace_id,event_type,metadata)
      values(actor,p_workspace,'gemini.objective.stopped',jsonb_build_object('root_id',p_root));
  end if;
  return jsonb_build_object('local_job',recovery,'local_outcome',recovery_state,'stopped',stopped is not null,'missing',exists(
    select from private.objective_dispatches d where d.root=p_root and not exists(
      select from private.gemini_chat_runs r where r.id=d.child and r.expires_at>clock_timestamp())));
end $$;
commit;
