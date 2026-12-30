begin;
-- Caller journal only. Entries cannot authorize a tool, attest an effect or release a payment.
create table private.local_tool_activity(
  id uuid primary key,
  workspace_id uuid not null references public.workspaces(id) on delete cascade,
  actor_id uuid not null references auth.users(id) on delete cascade,
  agent text not null check(agent in ('answer','analyze','compose','outline','critique')),
  tool text not null check(tool in ('text_stats','sha256')),
  state text not null check(state in ('requested','returned','rejected')),
  created_at timestamptz not null default clock_timestamp()
);
create index local_tool_history on private.local_tool_activity(workspace_id,actor_id,created_at desc);
alter table private.local_tool_activity enable row level security;
alter table private.local_tool_activity force row level security;
revoke all on private.local_tool_activity from public,anon,authenticated,service_role;

create function private.local_tool_journal_impl(p_workspace uuid,p_event jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); invocation uuid:=(p_event->>'id')::uuid;
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor) then
    raise exception 'Forbidden' using errcode='42501';
  end if;
  if p_event->>'state'='requested' then
    perform pg_advisory_xact_lock(hashtextextended(p_workspace::text||actor::text,731));
    delete from private.local_tool_activity where id in (
      select id from private.local_tool_activity where workspace_id=p_workspace and actor_id=actor
        order by created_at desc,id offset 499);
    insert into private.local_tool_activity(id,workspace_id,actor_id,tool,agent,state)
      values(invocation,p_workspace,actor,p_event->>'tool',p_event->>'agent','requested');
  elsif p_event->>'state' in ('returned','rejected') then
    update private.local_tool_activity set state=p_event->>'state'
      where id=invocation and workspace_id=p_workspace and actor_id=actor and state='requested';
    if not found then raise exception 'Invocation unavailable' using errcode='23505'; end if;
  elsif p_event is not null then
    raise exception 'Invalid activity' using errcode='22023';
  end if;
  return (select coalesce(jsonb_agg(to_jsonb(t) order by t.created_at desc,t.id),'[]'::jsonb)
    from (select * from private.local_tool_activity where workspace_id=p_workspace and actor_id=actor
      and (invocation is null or id=invocation) order by created_at desc,id limit 50) t);
end $$;
create function public.local_tool_journal(p_workspace uuid,p_event jsonb)
returns jsonb language sql security invoker set search_path='' as $$
  select private.local_tool_journal_impl(p_workspace,p_event)
$$;
revoke all on function private.local_tool_journal_impl(uuid,jsonb),public.local_tool_journal(uuid,jsonb)
  from public,anon,authenticated,service_role;
grant execute on function private.local_tool_journal_impl(uuid,jsonb),public.local_tool_journal(uuid,jsonb) to authenticated;
commit;
