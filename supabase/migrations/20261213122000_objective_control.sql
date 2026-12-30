begin;
alter table private.gemini_chat_runs add column objective_stopped_at timestamptz;
-- Deleting a child must never free a slot or silently cause redispatch.
create table private.objective_dispatches(
  root uuid not null references private.gemini_chat_runs(id) on delete cascade,
  child uuid not null unique,
  primary key(root,child)
);
alter table private.objective_dispatches enable row level security;
alter table private.objective_dispatches force row level security;
revoke all on private.objective_dispatches from public,anon,authenticated,service_role;

create or replace function private.submit_gemini_child_impl(p_root uuid,p_id uuid,p_workspace uuid,
  p_prompt text,p_max_output integer,p_sources uuid[])
returns jsonb language plpgsql security definer set search_path='' as $$
declare source_id uuid; base private.gemini_chat_runs%rowtype; result jsonb;
begin
  if p_root is null or p_sources is null or cardinality(p_sources)>2
     or p_id=any(array_append(p_sources,p_root)) then
    raise exception 'Invalid dependencies' using errcode='22023';
  end if;
  if auth.uid() is null or not private.job_actor_allowed(p_workspace,auth.uid()) then
    raise exception 'Forbidden' using errcode='42501';
  end if;
  perform 1 from private.gemini_chat_runs r join private.durable_jobs j on j.id=r.id
    where r.id=p_root and j.actor_id=auth.uid() and j.workspace_id=p_workspace
      and r.objective_stopped_at is null for update of r;
  if not found then raise exception 'Objective unavailable' using errcode='42501'; end if;
  if exists(select from private.objective_dispatches where root=p_root and child=p_id)
     and not exists(select from private.gemini_chat_runs where id=p_id) then
    raise exception 'Forgotten assignment' using errcode='23505';
  end if;
  if not exists(select from private.objective_dispatches where root=p_root and child=p_id)
    and (select count(*) from private.objective_dispatches where root=p_root)>=3 then
    raise exception 'Objective exhausted' using errcode='22023';
  end if;
  foreach source_id in array array_prepend(p_root,p_sources) loop
    perform 1 from private.gemini_chat_runs r join private.durable_jobs j on j.id=r.id
      where r.id=source_id and j.actor_id=auth.uid() and j.workspace_id=p_workspace
        and j.state='succeeded' and r.expires_at>clock_timestamp() for share of r,j;
    if not found or private.read_gemini_chat_impl(source_id,p_workspace)->>'answer_state'
        is distinct from 'available' then
      raise exception 'Dependency unavailable' using errcode='42501';
    end if;
    if source_id=p_root then
      select * into strict base from private.gemini_chat_runs where id=p_root;
    end if;
    if not exists(select from private.gemini_chat_runs r where r.id=source_id and
      (r.account_id,r.credential_id,r.model_id)=(base.account_id,base.credential_id,base.model_id)) then
      raise exception 'Scope changed' using errcode='42501';
    end if;
  end loop;
  result:=private.submit_gemini_chat_impl(p_id,p_workspace,p_prompt,p_max_output);
  if not exists(select from private.gemini_chat_runs r where r.id=p_id and
    (r.account_id,r.credential_id,r.model_id)=(base.account_id,base.credential_id,base.model_id)) then
    raise exception 'Connection changed' using errcode='42501';
  end if;
  insert into private.objective_dispatches(root,child) values(p_root,p_id)
    on conflict (root,child) do nothing;
  return result;
end $$;
create function private.objective_control_impl(p_workspace uuid,p_root uuid,p_stop boolean,p_active uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); stopped timestamptz; child_id uuid;
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor) then
    raise exception 'Forbidden' using errcode='42501';
  end if;
  select r.objective_stopped_at into stopped from private.gemini_chat_runs r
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
    insert into public.audit_events(actor_user_id,workspace_id,event_type,metadata)
      values(actor,p_workspace,'gemini.objective.stopped',jsonb_build_object('root_id',p_root));
  end if;
  return jsonb_build_object('stopped',stopped is not null,'missing',exists(
    select from private.objective_dispatches d where d.root=p_root and not exists(
      select from private.gemini_chat_runs r where r.id=d.child and r.expires_at>clock_timestamp())));
end $$;
create function public.objective_control(p_workspace uuid,p_root uuid,p_stop boolean,p_active uuid)
returns jsonb language sql security invoker set search_path='' as $$
  select private.objective_control_impl(p_workspace,p_root,p_stop,p_active)
$$;
revoke all on function private.objective_control_impl(uuid,uuid,boolean,uuid),public.objective_control(uuid,uuid,boolean,uuid)
  from public,anon,authenticated,service_role;
grant execute on function private.objective_control_impl(uuid,uuid,boolean,uuid),public.objective_control(uuid,uuid,boolean,uuid)
  to authenticated;
commit;
