begin;
create function private.forget_conversation_impl(p_workspace uuid,p_source uuid,p_stamp text,p_count integer,p_consent boolean)
returns boolean language plpgsql security definer set search_path='' as $$
declare
  actor uuid:=auth.uid(); group_id uuid; current_stamp text; ids uuid[]; item uuid;
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor) or p_consent is distinct from true
     or p_stamp is null or p_count is null or p_count not between 1 and 100 then
    raise exception 'Forbidden' using errcode='42501';
  end if;
  select r.conversation_id into group_id from private.gemini_chat_runs r join private.durable_jobs j using(id)
    where r.id=p_source and j.workspace_id=p_workspace and j.actor_id=actor and j.kind='gemini_chat'
      and r.expires_at>clock_timestamp();
  if not found then raise exception 'Unavailable' using errcode='42501'; end if;
  -- Lock all source turns before collecting the exact retained membership.
  -- A continuation must itself hold a source row lock to become a sibling.
  perform 1 from private.gemini_chat_runs r join private.durable_jobs j using(id)
    where r.conversation_id=group_id and j.workspace_id=p_workspace and j.actor_id=actor and j.kind='gemini_chat'
    order by r.id for update of j,r;
  select array_agg(r.id order by r.id),md5(string_agg(r.id::text||':'||r.label_revision,',' order by r.id))
    into ids,current_stamp from private.gemini_chat_runs r join private.durable_jobs j using(id)
    where r.conversation_id=group_id and j.workspace_id=p_workspace and j.actor_id=actor
      and j.kind='gemini_chat' and r.expires_at>clock_timestamp();
  if cardinality(ids) is distinct from p_count or p_stamp is distinct from current_stamp or not (p_source=any(ids))
    or exists(select from private.durable_jobs j join private.gemini_chat_runs r using(id)
      where j.id=any(ids) and (j.state not in ('succeeded','failed','cancelled')
        or private.gemini_chat_projection(j,r)->>'answer_state'='accounting_pending'
        or r.allow_local_recovery and r.objective_stopped_at is null and r.local_recovery_outcome is null
           and j.state='failed' and j.created_at>clock_timestamp()-interval '10 minutes'))
    or exists(select from private.objective_dispatches d where d.root=any(ids) or d.child=any(ids))
    or exists(select from public.ai_free_quota_reservations q where q.request_id=any(ids)
      and q.execution_state not in ('settled','cancelled','expired')) then
    raise exception 'Conversation changed, active or linked' using errcode='23505';
  end if;
  foreach item in array ids loop
    if not private.forget_gemini_chat_impl(item,p_workspace) then
      raise exception 'Conversation changed' using errcode='23505';
    end if;
  end loop;
  insert into public.audit_events(actor_user_id,workspace_id,event_type,metadata)
    values(actor,p_workspace,'gemini.conversation.forgotten',jsonb_build_object('turns',p_count));
  return true;
end $$;
create function public.forget_conversation(p_workspace uuid,p_source uuid,p_stamp text,p_count integer,p_consent boolean)
returns boolean language sql security invoker set search_path='' as $$
  select private.forget_conversation_impl(p_workspace,p_source,p_stamp,p_count,p_consent)
$$;
revoke all on function private.forget_conversation_impl(uuid,uuid,text,integer,boolean),
  public.forget_conversation(uuid,uuid,text,integer,boolean) from public,anon,authenticated,service_role;
grant execute on function private.forget_conversation_impl(uuid,uuid,text,integer,boolean),
  public.forget_conversation(uuid,uuid,text,integer,boolean) to authenticated;
commit;
