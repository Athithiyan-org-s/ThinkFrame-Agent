begin;
-- User labels live only as long as the retained prompt. This index never
-- searches held answers or alters immutable dispatch and receipt evidence.
alter table private.gemini_chat_runs
  add column display_title text check (length(display_title) between 1 and 100),
  add column archived boolean not null default false,
  add column pinned boolean not null default false,
  add column label_revision integer not null default 0;

create function private.gemini_history_index_impl(p_workspace uuid,p_command jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); target uuid; search text:=coalesce(p_command->>'query','');
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor) then
    raise exception 'Forbidden' using errcode='42501';
  end if;
  if p_command->>'operation'='organize' then
    target:=(p_command->>'id')::uuid;
    update private.gemini_chat_runs r set display_title=nullif(btrim(p_command->>'title'),''),
      pinned=(p_command->>'pinned')::boolean,archived=(p_command->>'archived')::boolean,
      label_revision=label_revision+1
    from private.durable_jobs j where j.id=target and r.id=j.id and j.workspace_id=p_workspace
      and j.actor_id=actor and j.kind='gemini_chat' and r.expires_at>clock_timestamp()
      and r.label_revision=(p_command->>'revision')::integer;
    if not found then raise exception 'History changed' using errcode='23505'; end if;
  elsif p_command->>'operation' is distinct from 'browse' or length(search)>100 then
    raise exception 'Invalid history request' using errcode='22023';
  end if;
  return (select coalesce(jsonb_agg(to_jsonb(t) order by t.pinned desc,t.created_at desc,t.id),'[]'::jsonb)
    from (select j.id,j.actor_id,j.workspace_id,j.created_at,j.state,r.archived,r.pinned,
        r.label_revision as revision,r.display_title as title,left(r.prompt,100) as preview,
        (strpos(r.prompt,'"root":"'||j.id::text||'"')>0 and
          strpos(r.prompt,'"schema":"thinkframe.objective.v1"')>0) as objective
      from private.durable_jobs j join private.gemini_chat_runs r on r.id=j.id
      where j.workspace_id=p_workspace and j.actor_id=actor and j.kind='gemini_chat'
        and r.expires_at>clock_timestamp() and (
          (target is not null and j.id=target) or
          (target is null and r.archived=(p_command->>'archived')::boolean and
            (strpos(lower(r.prompt),lower(search))>0 or strpos(lower(r.display_title),lower(search))>0
              or j.id::text=lower(search))))
      order by r.pinned desc,j.created_at desc,j.id limit 100) t);
end $$;
create function public.gemini_history_index(p_workspace uuid,p_command jsonb)
returns jsonb language sql security invoker set search_path='' as $$
  select private.gemini_history_index_impl(p_workspace,p_command)
$$;
revoke all on function private.gemini_history_index_impl(uuid,jsonb),public.gemini_history_index(uuid,jsonb)
  from public,anon,authenticated,service_role;
grant execute on function private.gemini_history_index_impl(uuid,jsonb),public.gemini_history_index(uuid,jsonb)
  to authenticated;
commit;
