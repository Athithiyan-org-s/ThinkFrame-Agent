-- Bounded project task dependencies over the existing board revision and
-- membership contract. A board edge is planning data, never execution consent.
begin;

alter table private.project_tasks add column dependencies uuid[] not null default '{}'::uuid[]
  check(cardinality(dependencies)<=16 and array_position(dependencies,null) is null and not id=any(dependencies));

create function private.project_task_dependency_view(p_board uuid,p_actor uuid)
returns jsonb language sql stable security definer set search_path='' as $body$
  with recursive tasks as materialized (
    select t.* from private.project_tasks t where t.board=p_board
  ), reach(task_id,ancestor_id) as (
    select t.id,d from tasks t cross join lateral unnest(t.dependencies) d
    union
    select r.task_id,d from reach r join tasks t on t.id=r.ancestor_id
      cross join lateral unnest(t.dependencies) d
  ), cycles as materialized (
    select task_id from reach where task_id=ancestor_id
  ), facts as materialized (
    select t.*,
      p_actor in (t.assigned,(select b.owner_id from private.project_boards b where b.id=p_board)) as editable,
      exists(select 1 from reach r left join tasks ancestor on ancestor.id=r.ancestor_id
        where r.task_id=t.id and ancestor.id is null) as missing,
      exists(select 1 from reach r join cycles c on c.task_id=r.ancestor_id where r.task_id=t.id) as cyclic,
      not exists(select 1 from reach r left join tasks ancestor on ancestor.id=r.ancestor_id
        where r.task_id=t.id and (ancestor.state is distinct from 'done'
          or exists(select 1 from cycles c where c.task_id=r.ancestor_id))) as ready
    from tasks t
  ), projected as (
    select f.*,coalesce((select jsonb_agg(d order by d) from unnest(f.dependencies) d
      left join facts prerequisite on prerequisite.id=d
      where prerequisite.state is distinct from 'done' or prerequisite.ready is not true),'[]'::jsonb) as blocked_by,
      coalesce((select jsonb_agg(d order by d) from unnest(f.dependencies) d
        where not exists(select 1 from tasks t where t.id=d)),'[]'::jsonb) as missing_dependencies,
      coalesce((select jsonb_agg(t.id order by t.id) from tasks t where f.id=any(t.dependencies)),'[]'::jsonb) as dependents,
      coalesce((select jsonb_agg(t.id order by t.id) from tasks t
        where t.state in ('active','done') and exists(select 1 from reach r
          where r.task_id=t.id and r.ancestor_id=f.id)),'[]'::jsonb) as reopen_blocked_by
    from facts f
  ) select coalesce(jsonb_agg(jsonb_build_object(
    'id',p.id,'title',p.title,'assigned',p.assigned,'state',p.state,'due',p.due,
    'dependencies',to_jsonb(p.dependencies),'blocked_by',p.blocked_by,'missing_dependencies',p.missing_dependencies,
    'dependents',p.dependents,'reopen_blocked_by',p.reopen_blocked_by,
    'readiness',case when p.ready then 'ready' else 'blocked' end,
    'dependency_reason',case when p.cyclic then 'dependency_cycle' when p.missing then 'dependency_unavailable'
      when not p.ready then 'dependencies_incomplete' else null end,
    'allowed_states',coalesce((select jsonb_agg(candidate.state order by candidate.ordinal)
      from (values('planned',1),('active',2),('done',3)) candidate(state,ordinal)
      where p.editable and candidate.state<>p.state and (candidate.state='planned' or p.ready)
        and not(p.state='done' and jsonb_array_length(p.reopen_blocked_by)>0)),'[]'::jsonb),
    'can_edit_dependencies',p.editable and p.state='planned' and jsonb_array_length(p.reopen_blocked_by)=0,
    'can_discard',p.editable and jsonb_array_length(p.dependents)=0
  ) order by p.due,p.id),'[]'::jsonb) from projected p
$body$;
revoke all on function private.project_task_dependency_view(uuid,uuid) from public,anon,authenticated,service_role;

alter function private.project_board_impl(uuid,jsonb) rename to project_board_before_dependencies;
revoke all on function private.project_board_before_dependencies(uuid,jsonb) from public,anon,authenticated,service_role;

create function private.project_board_impl(p_workspace uuid,p_command jsonb)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare actor uuid:=auth.uid(); op text:=p_command->>'action'; target uuid:=(p_command->>'board')::uuid;
  task_id uuid:=(p_command->>'item')::uuid; command_id uuid:=(p_command->>'command_id')::uuid;
  expected integer:=(p_command->>'revision')::integer; snapshot jsonb; projected jsonb; task jsonb;
  request jsonb; receipt jsonb; prior public.audit_events%rowtype; requested_dependencies uuid[];
  original uuid[]; next_revision integer; changed boolean; reused boolean:=false;
  stamp timestamptz:=clock_timestamp();
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor)
    or jsonb_typeof(p_command) is distinct from 'object'
    or p_command->>'workspace_id' is not null and p_command->>'workspace_id' is distinct from p_workspace::text then
    raise exception 'Forbidden' using errcode='42501'; end if;
  if op is distinct from 'set_dependencies' and (p_command ? 'command_id' or p_command ? 'dependencies') then
    raise exception 'Unexpected dependency command fields' using errcode='22023'; end if;
  if op in ('set_dependencies','move','discard') then
    -- The retained board reader performs exact workspace, owner and membership
    -- checks and takes the same board row lock used by every existing mutation.
    snapshot:=private.project_board_before_dependencies(p_workspace,jsonb_build_object('action','read','board',target));
    -- Bound readiness against the same retained task rows until this command
    -- commits, including account-retention FK deletes outside the board API.
    perform 1 from private.project_tasks where board=target for share;
    projected:=private.project_task_dependency_view(target,actor);
    select value into task from jsonb_array_elements(projected) where value->>'id'=task_id::text;
    if op='set_dependencies' then
      if command_id is null or task_id is null or expected is null or expected<1
        or p_command->'consent' is distinct from 'true'::jsonb
        or p_command-array['workspace_id','kind','operation','action','board','revision','item','command_id','dependencies','consent']<>'{}'::jsonb
        or jsonb_typeof(p_command->'dependencies') is distinct from 'array'
        or jsonb_array_length(p_command->'dependencies')>16
        or exists(select 1 from jsonb_array_elements(p_command->'dependencies') d where jsonb_typeof(d)<>'string') then
        raise exception 'Exact dependency command and consent required' using errcode='22023'; end if;
      select coalesce(array_agg(value::uuid order by value::uuid),'{}'::uuid[]) into requested_dependencies
        from jsonb_array_elements_text(p_command->'dependencies');
      if cardinality(requested_dependencies)<>(select count(distinct d) from unnest(requested_dependencies) d)
        or task_id=any(requested_dependencies) then raise exception 'Distinct prerequisite tasks required' using errcode='22023'; end if;
      request:=jsonb_build_object('workspace_id',p_workspace,'actor_id',actor,'board',target,'task',task_id,
        'previous_revision',expected,'dependencies',to_jsonb(requested_dependencies),'consent',true);
      -- Reuse the append-only governance history for an exact command receipt.
      -- Current membership is required even for historical receipt retrieval.
      select * into prior from public.audit_events where id=command_id;
      if found then
        if prior.workspace_id is distinct from p_workspace or prior.actor_user_id is distinct from actor
          or prior.event_type is distinct from 'project.dependencies'
          or prior.metadata->'request' is distinct from request then
          raise exception 'Dependency command identity conflict' using errcode='23505'; end if;
        receipt:=prior.metadata->'receipt'; reused:=true;
      else
        if (snapshot#>>'{boards,0,revision}')::integer is distinct from expected then
          raise exception 'Board changed' using errcode='23505'; end if;
        if task is null or task->'can_edit_dependencies' is distinct from 'true'::jsonb then
          raise exception 'Planned task owner or assignee required' using errcode='42501'; end if;
        if exists(select 1 from unnest(requested_dependencies) d where not exists(
          select 1 from private.project_tasks t where t.id=d and t.board=target)) then
          raise exception 'Prerequisite task unavailable' using errcode='42501'; end if;
        if exists(with recursive reachable(id) as (
          select unnest(requested_dependencies)
          union
          select d from reachable r join private.project_tasks t on t.id=r.id and t.board=target
            cross join lateral unnest(t.dependencies) d
        ) select 1 from reachable where id=task_id) then
          raise exception 'Project dependency cycle' using errcode='22023'; end if;
        select t.dependencies into strict original from private.project_tasks t where t.id=task_id and t.board=target;
        changed:=original is distinct from requested_dependencies;
        if changed and expected>=2147483647 then raise exception 'Board revision exhausted' using errcode='22023'; end if;
        next_revision:=expected+case when changed then 1 else 0 end;
        if changed then
          update private.project_tasks set dependencies=requested_dependencies where id=task_id and board=target;
          update private.project_boards set revision=next_revision where id=target and workspace_id=p_workspace and revision=expected;
          if not found then raise exception 'Board changed' using errcode='23505'; end if;
        end if;
        receipt:=jsonb_build_object('id',command_id,'board',target,'task',task_id,'previous_revision',expected,
          'revision',next_revision,'dependencies',to_jsonb(requested_dependencies),'changed',changed,'created_at',stamp);
        insert into public.audit_events(id,actor_user_id,workspace_id,event_type,metadata,created_at)
          values(command_id,actor,p_workspace,'project.dependencies',jsonb_build_object('request',request,'receipt',receipt),stamp);
      end if;
      snapshot:=private.project_board_before_dependencies(p_workspace,jsonb_build_object('action','read','board',target));
    else
      if (snapshot#>>'{boards,0,revision}')::integer is distinct from expected then
        raise exception 'Board changed' using errcode='23505'; end if;
      if task is null or op='move' and not coalesce(task->'allowed_states' ? (p_command->>'state'),false)
        or op='discard' and task->'can_discard' is distinct from 'true'::jsonb then
        raise exception 'Task transition or prerequisite removal is blocked' using errcode='42501'; end if;
      snapshot:=private.project_board_before_dependencies(p_workspace,p_command);
    end if;
  else
    snapshot:=private.project_board_before_dependencies(p_workspace,p_command);
  end if;
  snapshot:=snapshot||jsonb_build_object('dependency_limit',16,'execution_authorized',false);
  if op not in ('list','delete') then
    snapshot:=snapshot||jsonb_build_object('tasks',private.project_task_dependency_view(target,actor));
  end if;
  if op='set_dependencies' then
    snapshot:=snapshot||jsonb_build_object('command_id',command_id,'dependency_receipt',receipt,'reused',reused);
  end if;
  return snapshot;
end
$body$;
revoke all on function private.project_board_impl(uuid,jsonb) from public,anon,authenticated,service_role;
grant execute on function private.project_board_impl(uuid,jsonb) to authenticated;

-- Keep the public wrapper bound to the updated private implementation.
create or replace function public.project_board(p_workspace uuid,p_command jsonb)
returns jsonb language sql security invoker set search_path='' as $body$
  select private.project_board_impl(p_workspace,p_command)
$body$;
revoke all on function public.project_board(uuid,jsonb) from public,anon,authenticated,service_role;
grant execute on function public.project_board(uuid,jsonb) to authenticated;
commit;
