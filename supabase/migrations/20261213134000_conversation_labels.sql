begin;
-- Only the owner of retained turns can see or change their labels. The stamp
-- covers every retained turn, including siblings outside the search page.
create or replace function private.gemini_history_index_impl(p_workspace uuid,p_command jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  actor uuid:=auth.uid();
  target uuid;
  conversation uuid;
  stamp text;
  search text:=coalesce(p_command->>'query','');
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor) then
    raise exception 'Forbidden' using errcode='42501';
  end if;
  if p_command->>'operation'='organize' then
    target:=(p_command->>'id')::uuid;
    select r.conversation_id into conversation from private.gemini_chat_runs r
      join private.durable_jobs j using(id)
      where j.id=target and j.actor_id=actor and j.workspace_id=p_workspace
        and j.kind='gemini_chat' and r.expires_at>clock_timestamp();
    if not found then raise exception 'Unavailable' using errcode='42501'; end if;
    -- Lock in the same order for simultaneous edits through different siblings.
    perform r.id from private.gemini_chat_runs r join private.durable_jobs j using(id)
      where r.conversation_id=conversation and j.actor_id=actor and j.workspace_id=p_workspace
        and j.kind='gemini_chat' order by r.id for update of r;
    if not exists(select from private.gemini_chat_runs where id=target
        and label_revision=(p_command->>'revision')::integer and expires_at>clock_timestamp()) then
      raise exception 'History changed' using errcode='23505';
    end if;
    if p_command->>'conversation_stamp' is not null then
      select md5(string_agg(r.id::text||':'||r.label_revision,',' order by r.id)) into stamp
        from private.gemini_chat_runs r join private.durable_jobs j using(id)
        where r.conversation_id=conversation and j.actor_id=actor and j.workspace_id=p_workspace
          and j.kind='gemini_chat' and r.expires_at>clock_timestamp();
      if stamp is distinct from p_command->>'conversation_stamp' then
        raise exception 'Conversation changed' using errcode='23505';
      end if;
    end if;
    update private.gemini_chat_runs r set display_title=nullif(btrim(p_command->>'title'),''),
      pinned=(p_command->>'pinned')::boolean,archived=(p_command->>'archived')::boolean,
      label_revision=label_revision+1
    from private.durable_jobs j where r.id=j.id and j.workspace_id=p_workspace
      and j.actor_id=actor and j.kind='gemini_chat' and r.expires_at>clock_timestamp()
      and r.conversation_id=conversation and (stamp is not null or j.id=target);
  elsif p_command->>'operation' is distinct from 'browse' or length(search)>100 then
    raise exception 'Invalid history request' using errcode='22023';
  end if;
  return (with retained as materialized (
      select j.id,j.actor_id,j.workspace_id,j.created_at,j.state,r.archived,r.pinned,
        r.label_revision as revision,r.display_title as title,r.prompt,r.conversation_id
      from private.durable_jobs j join private.gemini_chat_runs r on r.id=j.id
      where j.workspace_id=p_workspace and j.actor_id=actor and j.kind='gemini_chat'
        and r.expires_at>clock_timestamp()
    ), groups_ as (
      select conversation_id,md5(string_agg(id::text||':'||revision,',' order by id)) as conversation_stamp,
        count(*) as turn_count from retained group by conversation_id
    )
    select coalesce(jsonb_agg(to_jsonb(t) order by t.pinned desc,t.created_at desc,t.id),'[]'::jsonb)
    from (select id,actor_id,workspace_id,created_at,state,archived,pinned,revision,title,
        left(prompt,100) as preview,conversation_stamp,turn_count,
        (strpos(prompt,'"root":"'||id::text||'"')>0 and
          strpos(prompt,'"schema":"thinkframe.objective.v1"')>0) as objective
      from retained join groups_ using(conversation_id)
      where (target is not null and id=target) or
          (target is null and archived=(p_command->>'archived')::boolean and
            (strpos(lower(prompt),lower(search))>0 or strpos(lower(title),lower(search))>0
              or id::text=lower(search)))
      order by pinned desc,created_at desc,id limit 100) t);
end $$;

-- Only the first linkage inherits organization. Idempotent retries keep edits.
create function private.inherit_turn_labels() returns trigger language plpgsql
  set search_path='' as $$
begin
  select r.display_title,r.pinned,r.archived into new.display_title,new.pinned,new.archived
    from private.gemini_chat_runs r join private.durable_jobs j using(id)
      join private.durable_jobs child on child.id=new.id and child.actor_id=j.actor_id
        and child.workspace_id=j.workspace_id and child.kind=j.kind
    where r.id=new.source_turn and r.conversation_id=new.conversation_id;
  if not found then raise exception 'Source unavailable'; end if;
  return new;
end $$;
revoke all on function private.inherit_turn_labels() from public,anon,authenticated,service_role;
create trigger inherit_turn_labels before update of source_turn on private.gemini_chat_runs
  for each row when (old.source_turn is null and new.source_turn is not null)
  execute function private.inherit_turn_labels();
commit;
