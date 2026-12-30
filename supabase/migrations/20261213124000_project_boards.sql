begin;
create table private.project_boards(
  id uuid primary key,
  workspace_id uuid not null references public.workspaces(id) on delete cascade,
  owner_id uuid not null references auth.users(id) on delete cascade,
  name text not null check(length(btrim(name)) between 1 and 80),
  revision integer not null default 1,
  created_at timestamptz not null default clock_timestamp()
);
create index project_owner on private.project_boards(workspace_id,owner_id);
create table private.project_members(
  board uuid not null references private.project_boards on delete cascade,
  user_id uuid not null references auth.users on delete cascade,
  primary key(board,user_id)
);
create table private.project_tasks(
  id uuid primary key default gen_random_uuid(),
  board uuid not null references private.project_boards on delete cascade,
  assigned uuid not null references auth.users on delete cascade,
  title text not null check(length(btrim(title)) between 1 and 200),
  state text not null default 'planned' check(state in ('planned','active','done')),
  due date
);
create index project_task_list on private.project_tasks(board);
create table private.project_artifacts(
  board uuid not null references private.project_boards on delete cascade,
  workspace_id uuid not null,
  actor_id uuid not null,
  id uuid not null,
  revision integer not null,
  primary key(board,actor_id,id),
  foreign key(workspace_id,actor_id,id,revision)
    references private.workspace_library_versions on delete cascade
);
alter table private.project_boards enable row level security;
alter table private.project_boards force row level security;
alter table private.project_members enable row level security;
alter table private.project_members force row level security;
alter table private.project_tasks enable row level security;
alter table private.project_tasks force row level security;
alter table private.project_artifacts enable row level security;
alter table private.project_artifacts force row level security;
revoke all on private.project_boards, private.project_members, private.project_tasks, private.project_artifacts
 from public,anon,authenticated,service_role;

create function private.project_board_impl(p_workspace uuid,p_command jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  actor uuid:=auth.uid(); op text:=p_command->>'action'; target uuid:=(p_command->>'board')::uuid;
  person uuid:=(p_command->>'person')::uuid; item uuid:=(p_command->>'item')::uuid;
  b private.project_boards%rowtype; version integer:=(p_command->>'version')::integer;
  result jsonb;
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor) then
    raise exception 'Forbidden' using errcode='42501';
  end if;
  if op='list' then
    return jsonb_build_object('workspace_id',p_workspace,'actor_id',actor,'boards',(
      select coalesce(jsonb_agg(to_jsonb(t) order by t.name,t.id),'[]') from (
        select p.id,p.name,p.owner_id,p.revision from private.project_boards p
        where p.workspace_id=p_workspace and private.job_actor_allowed(p_workspace,p.owner_id)
          and exists(select from private.project_members m where m.board=p.id and user_id=actor)
        order by p.name,p.id limit 100) t));
  end if;
  if op='create' then
    perform pg_advisory_xact_lock(hashtextextended(p_workspace::text,762));
    if (select count(*) from private.project_boards where workspace_id=p_workspace)>=100 then
      raise exception 'Board limit' using errcode='22023';
    end if;
    insert into private.project_boards(id,workspace_id,owner_id,name)
      values(target,p_workspace,actor,p_command->>'title');
    insert into private.project_members values(target,actor);
  end if;
  select * into b from private.project_boards where workspace_id=p_workspace and id=target for update;
  if not found or not private.job_actor_allowed(p_workspace,b.owner_id) or not exists(
    select from private.project_members where board=target and user_id=actor) then
    raise exception 'Forbidden' using errcode='42501';
  end if;
  if op not in ('read','create') and b.revision is distinct from (p_command->>'revision')::integer then
    raise exception 'Board changed' using errcode='23505';
  end if;
  if op in ('add','remove','delete','rename') and b.owner_id<>actor then
    raise exception 'Owner required' using errcode='42501';
  end if;
  if op='add' then
    if not private.job_actor_allowed(p_workspace,person) or
       (select count(*) from private.project_members where board=target)>=25 then
      raise exception 'Member unavailable' using errcode='42501';
    end if;
    insert into private.project_members values(target,person);
  elsif op='remove' and person<>b.owner_id then
    delete from private.project_members where board=target and user_id=person;
    delete from private.project_artifacts where board=target and actor_id=person;
    update private.project_tasks set assigned=b.owner_id where board=target and assigned=person;
  elsif op='rename' then
    update private.project_boards set name=p_command->>'title' where id=target;
  elsif op='delete' then
    delete from private.project_boards where id=target;
  elsif op='task' then
    if not exists(select from private.project_members where board=target and user_id=person)
       or not private.job_actor_allowed(p_workspace,person)
       or (select count(*) from private.project_tasks where board=target)>=100 then
      raise exception 'Invalid assignment' using errcode='22023';
    end if;
    insert into private.project_tasks(board,assigned,title,due)
      values(target,person,p_command->>'title',(p_command->>'due')::date);
  elsif op in ('move','discard') then
    if op='move' then
      update private.project_tasks set state=p_command->>'state'
        where board=target and id=item and actor in (assigned,b.owner_id);
    else
      delete from private.project_tasks where board=target and id=item and actor in (assigned,b.owner_id);
    end if;
    if not found then raise exception 'Task unavailable' using errcode='42501'; end if;
  elsif op='share' and p_command->'consent'='true'::jsonb then
    if not exists(select from private.workspace_library_versions v where v.workspace_id=p_workspace
      and v.actor_id=actor and v.kind='artifact' and v.id=item and v.revision=version)
      or (select count(*) from private.project_artifacts where board=target)>=20 then
      raise exception 'Artifact unavailable' using errcode='22023';
    end if;
    insert into private.project_artifacts values(target,p_workspace,actor,item,version)
      on conflict(board,actor_id,id) do update set revision=excluded.revision;
  elsif op='withdraw' then
    delete from private.project_artifacts where board=target and actor_id=person and id=item
      and actor in (person,b.owner_id);
  elsif op is null or op not in ('read','create') then
    raise exception 'Unknown action' using errcode='22023';
  end if;
  if op<>'read' then
    insert into public.audit_events(actor_user_id,workspace_id,event_type,metadata)
      values(actor,p_workspace,'project.'||op,jsonb_build_object('board_id',target,'item',item,'version',version));
    if op='delete' then return jsonb_build_object('workspace_id',p_workspace,'actor_id',actor,'boards','[]'::jsonb); end if;
    if op<>'create' then
      update private.project_boards set revision=revision+1 where id=target returning * into b;
    end if;
  end if;
  select jsonb_build_object('workspace_id',p_workspace,'actor_id',actor,
    'boards',jsonb_build_array(jsonb_build_object('id',target,'owner_id',b.owner_id,'name',b.name,'revision',b.revision)),
    'members',(select jsonb_agg(user_id order by user_id) from private.project_members
      where board=target and private.job_actor_allowed(p_workspace,user_id)),
    'tasks',(select coalesce(jsonb_agg(to_jsonb(t)-'board' order by due,id),'[]')
      from private.project_tasks t where board=target),
    'artifacts',(select coalesce(jsonb_agg(to_jsonb(v) order by v.created_at desc),'[]')
      from private.project_artifacts a join private.workspace_library_versions v using(workspace_id,actor_id,id,revision)
      where a.board=target and v.workspace_id=p_workspace and v.kind='artifact'
        and private.job_actor_allowed(p_workspace,v.actor_id))) into result;
  return result;
end $$;
create function public.project_board(p_workspace uuid,p_command jsonb)
returns jsonb language sql security invoker set search_path='' as $$
  select private.project_board_impl(p_workspace,p_command)
$$;
revoke all on function private.project_board_impl(uuid,jsonb),public.project_board(uuid,jsonb)
  from public,anon,authenticated,service_role;
grant execute on function private.project_board_impl(uuid,jsonb),public.project_board(uuid,jsonb) to authenticated;
commit;
