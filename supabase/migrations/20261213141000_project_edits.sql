begin;
create table private.project_edits(
  id uuid primary key default gen_random_uuid(),
  board uuid not null,
  author uuid not null,
  artifact uuid not null,
  version integer not null,
  proposer uuid not null check(proposer<>author),
  replacement text not null check(length(btrim(replacement)) between 1 and 12000 and octet_length(replacement)<=24000),
  created_at timestamptz not null default clock_timestamp(),
  foreign key(board,author,artifact) references private.project_artifacts(board,actor_id,id) on delete cascade,
  foreign key(board,proposer) references private.project_members(board,user_id) on delete cascade,
  unique(board,author,artifact,proposer)
);
alter table private.project_edits enable row level security;
alter table private.project_edits force row level security;
revoke all on private.project_edits from public,anon,authenticated,service_role;

-- Reuse membership and board locking. Only the original author can commit
-- a proposal to the private library and explicitly publish that version here.
alter function private.project_board_impl(uuid,jsonb) rename to project_board_base;
revoke execute on function private.project_board_base(uuid,jsonb) from authenticated;
create function private.project_board_impl(p_workspace uuid,p_command jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  actor uuid:=auth.uid(); op text:=p_command->>'action'; target uuid:=(p_command->>'board')::uuid;
  snapshot jsonb; read_command jsonb:=jsonb_build_object('action','read','board',target);
  v private.workspace_library_versions%rowtype; proposal private.project_edits%rowtype;
  updated jsonb;
begin
  if op in ('propose','accept','dismiss') then
    snapshot:=private.project_board_base(p_workspace,read_command);
    if (snapshot#>>'{boards,0,revision}')::integer is distinct from (p_command->>'revision')::integer
        or p_command->'consent' is distinct from 'true'::jsonb then
      raise exception 'Board changed' using errcode='23505';
    end if;
    if op='propose' then
      select l.* into v from private.project_artifacts a join private.workspace_library_versions l
        using(workspace_id,actor_id,id,revision)
        where a.board=target and l.workspace_id=p_workspace and l.actor_id=(p_command->>'person')::uuid
          and l.id=(p_command->>'item')::uuid and l.revision=(p_command->>'version')::integer
          and l.kind='artifact' and private.job_actor_allowed(p_workspace,l.actor_id);
      if not found or v.actor_id=actor or (select count(*) from private.project_edits where board=target)>=12 then
        raise exception 'Proposal unavailable' using errcode='42501';
      end if;
      insert into private.project_edits(board,author,artifact,version,proposer,replacement)
        values(target,v.actor_id,v.id,v.revision,actor,p_command->>'replacement') returning * into proposal;
    else
      select * into proposal from private.project_edits e where e.board=target
        and e.id=(p_command->>'item')::uuid and actor in (e.proposer,e.author) for update;
      if not found then raise exception 'Proposal unavailable' using errcode='42501'; end if;
      if op='accept' then
        select l.* into v from private.project_artifacts a join private.workspace_library_versions l
          using(workspace_id,actor_id,id,revision)
          where a.board=target and l.workspace_id=p_workspace and l.actor_id=actor and actor=proposal.author
            and l.id=proposal.artifact and l.revision=proposal.version and l.kind='artifact'
            and private.job_actor_allowed(p_workspace,proposal.proposer);
        if not found then raise exception 'Author required' using errcode='42501'; end if;
        updated:=private.workspace_library_impl(p_workspace,jsonb_build_object(
          'operation','save','kind','artifact','revision',v.revision,'id',v.id,'title',v.title,
          'project',v.project,'content',jsonb_build_object('studio',v.content->>'studio','text',proposal.replacement)));
        update private.project_artifacts set revision=(updated#>>'{0,revision}')::integer
          where board=target and actor_id=actor and id=v.id;
      else
        delete from private.project_edits where id=proposal.id;
      end if;
    end if;
    insert into public.audit_events(actor_user_id,workspace_id,event_type,metadata)
      values(actor,p_workspace,'project.edit.'||op,jsonb_build_object('board',target,'edit',proposal.id));
    update private.project_boards set revision=revision+1 where id=target;
    snapshot:=private.project_board_base(p_workspace,read_command);
  else
    snapshot:=private.project_board_base(p_workspace,p_command);
  end if;
  if op in ('list','delete') then return snapshot; end if;
  if op in ('accept','share') then
    delete from private.project_edits e using private.project_artifacts a where a.board=target
      and e.board=target and a.id=e.artifact and a.actor_id=e.author and a.revision<>e.version;
  end if;
  return snapshot||jsonb_build_object('edits',(select coalesce(jsonb_agg(to_jsonb(e)-'board' order by e.created_at),'[]')
    from private.project_edits e where board=target and actor in (e.proposer,e.author)
      and private.job_actor_allowed(p_workspace,e.proposer) and private.job_actor_allowed(p_workspace,e.author)));
end $$;
revoke all on function private.project_board_impl(uuid,jsonb) from public,anon,authenticated,service_role;
grant execute on function private.project_board_impl(uuid,jsonb) to authenticated;
create or replace function public.project_board(p_workspace uuid,p_command jsonb)
returns jsonb language sql security invoker set search_path='' as $$
  select private.project_board_impl(p_workspace,p_command)
$$;
commit;
