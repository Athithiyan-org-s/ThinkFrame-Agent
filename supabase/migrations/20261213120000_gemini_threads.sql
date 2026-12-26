begin;
-- A group survives deletion of its first turn. Reusing a deleted request ID
-- cannot reopen a group. Existing unlinked requests start in separate groups.
alter table private.gemini_chat_runs
  add column conversation_id uuid not null default gen_random_uuid(),
  add column source_turn uuid,
  add column turn_kind text check (turn_kind in ('continue','edit','regenerate'));
create index gemini_conversation on private.gemini_chat_runs(conversation_id);

create function private.gemini_turn_impl(p_workspace uuid,p_source uuid,p_action text,
  p_id uuid,p_prompt text,p_max_output integer,p_offset integer)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  base private.gemini_chat_runs%rowtype;
  source jsonb;
  result jsonb;
  actor uuid:=auth.uid();
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor) then
    raise exception 'Forbidden' using errcode='42501';
  end if;
  select r.* into base from private.durable_jobs j join private.gemini_chat_runs r on r.id=j.id
    where j.id=p_source and j.workspace_id=p_workspace and j.actor_id=actor
      and j.kind='gemini_chat' and r.expires_at>clock_timestamp() for share of j,r;
  if not found then raise exception 'Unavailable' using errcode='42501'; end if;
  if p_action='thread' and p_offset between 0 and 90 then
    return (select coalesce(jsonb_agg(t.turn order by t.created_at desc,t.id desc),'[]'::jsonb)
      from (select private.gemini_chat_projection(j,r) as turn,j.id,j.created_at
        from private.durable_jobs j join private.gemini_chat_runs r on r.id=j.id
        where j.workspace_id=p_workspace and j.actor_id=actor and j.kind='gemini_chat'
          and r.conversation_id=base.conversation_id and r.expires_at>clock_timestamp()
        order by j.created_at desc,j.id desc limit 10 offset p_offset) t);
  end if;
  if p_id is null or p_id=p_source or p_action is null or p_action not in ('continue','regenerate','edit') then
    raise exception 'Invalid turn' using errcode='22023';
  end if;
  source:=private.read_gemini_chat_impl(p_source,p_workspace);
  if source->>'state' not in ('succeeded','failed','cancelled') or source->>'answer_state'='accounting_pending'
      or (p_action='continue' and source->>'answer_state' is distinct from 'available')
      or (p_action='regenerate' and (base.prompt,base.max_output) is distinct from (p_prompt,p_max_output)) then
    raise exception 'Source unavailable' using errcode='23505';
  end if;
  perform pg_advisory_xact_lock(hashtextextended(p_id::text,0));
  if exists(select from private.gemini_chat_runs where id=p_id and
      (conversation_id,source_turn,turn_kind) is distinct from (base.conversation_id,p_source,p_action)) then
    raise exception 'Turn conflict' using errcode='23505';
  end if;
  result:=private.submit_gemini_chat_impl(p_id,p_workspace,p_prompt,p_max_output);
  update private.gemini_chat_runs set conversation_id=base.conversation_id,
    source_turn=p_source,turn_kind=p_action where id=p_id and
    (account_id,credential_id,model_id)=(base.account_id,base.credential_id,base.model_id);
  if not found then raise exception 'Connection changed' using errcode='42501'; end if;
  return result;
end $$;
create function public.gemini_turn(p_workspace uuid,p_source uuid,p_action text,
  p_id uuid,p_prompt text,p_max_output integer,p_offset integer)
returns jsonb language sql security invoker set search_path='' as $$
  select private.gemini_turn_impl(p_workspace,p_source,p_action,p_id,p_prompt,p_max_output,p_offset)
$$;
revoke all on function private.gemini_turn_impl(uuid,uuid,text,uuid,text,integer,integer),
  public.gemini_turn(uuid,uuid,text,uuid,text,integer,integer) from public,anon,authenticated,service_role;
grant execute on function private.gemini_turn_impl(uuid,uuid,text,uuid,text,integer,integer),
  public.gemini_turn(uuid,uuid,text,uuid,text,integer,integer) to authenticated;
commit;
