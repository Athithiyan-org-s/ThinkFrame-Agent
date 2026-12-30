-- Hosted objective lineage and budget authority. No second job queue and
-- no extension of the existing one-in-flight actor/workspace admission.
begin;

create function private.hosted_objective_payload(prompt text) returns jsonb
language plpgsql immutable set search_path='' as $$
declare value jsonb;
begin
  begin value:=prompt::jsonb;
  exception when invalid_text_representation or untranslatable_character then return null;
  end;
  if jsonb_typeof(value) is distinct from 'object' or
     value->>'schema' is distinct from 'thinkframe.objective.v1' then return null; end if;
  return value;
end $$;

create function private.hosted_objective_node_id(root uuid,node text) returns uuid
language plpgsql immutable strict set search_path='' as $$
declare bytes bytea;
begin
  bytes:=substring(extensions.digest(uuid_send(root)||convert_to('thinkframe.objective.v1:'||node,'UTF8'),'sha1') from 1 for 16);
  bytes:=set_byte(bytes,6,(get_byte(bytes,6)&15)|80);
  bytes:=set_byte(bytes,8,(get_byte(bytes,8)&63)|128);
  return encode(bytes,'hex')::uuid;
end $$;

alter table private.objective_dispatches
  add column node text check(node ~ '^[a-z][a-z0-9_-]{0,23}$'),
  add column max_output integer check(max_output between 1 and 512),
  add column consent_digest text check(consent_digest ~ '^[a-f0-9]{64}$'),
  add column sources uuid[];
create unique index objective_dispatch_node_once on private.objective_dispatches(root,node) where node is not null;

-- Metadata on the child survives expiry of the root. It contains no copy
-- of the root prompt, planner answer, excerpts or credentials.
alter table private.gemini_chat_runs
  add column objective_root_id uuid,
  add column objective_root_created_at timestamptz,
  add column objective_root_expires_at timestamptz,
  add column objective_node text check(objective_node ~ '^[a-z][a-z0-9_-]{0,23}$'),
  add column objective_sources uuid[],
  add constraint gemini_objective_lineage_pair check(
    (objective_root_id is null)=(objective_root_created_at is null)
    and (objective_root_id is null)=(objective_root_expires_at is null)
    and (objective_root_id is null)=(objective_node is null)
    and (objective_root_id is null)=(objective_sources is null)
    and (objective_root_id is null or objective_root_id<>id)
    and (objective_sources is null or cardinality(objective_sources)<=2));
create index gemini_objective_retained_children on private.gemini_chat_runs(objective_root_id,objective_root_created_at)
  where objective_root_id is not null;

-- Recover only recognizable historical dispatches. Unrecognized rows are
-- never treated as new authorizations, and no forgotten child is recreated.
do $$
declare d record; p jsonb; n text; refs uuid[];
begin
  for d in select x.root,x.child,c.prompt,c.max_output,j.created_at,r.expires_at
      from private.objective_dispatches x join private.gemini_chat_runs r on r.id=x.root
      join private.durable_jobs j on j.id=r.id join private.gemini_chat_runs c on c.id=x.child
  loop
    p:=private.hosted_objective_payload(d.prompt);n:=p->>'node';
    if p is null or p->>'root' is distinct from d.root::text or n is null or n !~ '^[a-z][a-z0-9_-]{0,23}$'
       or d.child is distinct from private.hosted_objective_node_id(d.root,n)
       or jsonb_typeof(p->'sources') is distinct from 'array' then continue; end if;
    if jsonb_array_length(p->'sources')>3 or exists(select 1 from jsonb_array_elements(p->'sources') s
        where coalesce(s->>'id','') !~ '^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$')
      then continue; end if;
    select coalesce(array_agg(distinct (s->>'id')::uuid),'{}'::uuid[]) into refs
      from jsonb_array_elements(p->'sources') s where s->>'id'<>d.root::text;
    if cardinality(refs)>2 then continue; end if;
    update private.objective_dispatches set node=n,max_output=d.max_output,sources=refs where root=d.root and child=d.child;
    update private.gemini_chat_runs set objective_root_id=d.root,objective_root_created_at=d.created_at,
      objective_root_expires_at=d.expires_at,objective_node=n,objective_sources=refs where id=d.child;
  end loop;
end $$;

create function private.submit_confirmed_gemini_child_impl(p_root uuid,p_id uuid,p_workspace uuid,
  p_prompt text,p_max_output integer,p_sources uuid[],p_digest text,p_consent boolean)
returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); base private.gemini_chat_runs%rowtype; root_job private.durable_jobs%rowtype;
  root_payload jsonb; payload jsonb; n text; maximum integer; support_limit integer; source_item jsonb;
  source_id uuid; source_task text; refs uuid[]:='{}'::uuid[]; existing_dispatch private.objective_dispatches%rowtype;
  reserved integer; support_reserved integer; result jsonb; child_count integer;
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor) or p_consent is distinct from true
     or p_digest is null or p_digest !~ '^[a-f0-9]{64}$'
     or p_sources is null or cardinality(p_sources)>2 or array_position(p_sources,null) is not null
     or cardinality(p_sources)<>(select count(distinct s) from unnest(p_sources) s)
     or p_root is null or p_id is null or p_id=p_root or p_root=any(p_sources) then
    raise exception 'Exact child consent required' using errcode='42501';
  end if;
  select r.* into base from private.gemini_chat_runs r join private.durable_jobs j on j.id=r.id
    where r.id=p_root and j.actor_id=actor and j.workspace_id=p_workspace and j.kind='gemini_chat'
      and j.state='succeeded' and r.expires_at>clock_timestamp() and r.objective_stopped_at is null
      and r.objective_root_id is null for update of r for share of j;
  if not found then raise exception 'Objective unavailable' using errcode='42501'; end if;
  select * into strict root_job from private.durable_jobs where id=p_root;
  if private.gemini_chat_projection(root_job,base)->>'answer_state' is distinct from 'available' then
    raise exception 'Root evidence unavailable' using errcode='42501';
  end if;
  root_payload:=private.hosted_objective_payload(base.prompt);
  payload:=private.hosted_objective_payload(p_prompt);n:=payload->>'node';
  if root_payload is null or root_payload->>'root' is distinct from p_root::text
     or root_payload->>'node' is null or root_payload->>'node'='answer'
     or coalesce(root_payload->>'maximum','') !~ '^[0-9]{1,3}$'
     or payload is null or payload->>'root' is distinct from p_root::text
     or payload->'task' is distinct from root_payload->'task'
     or n is null or n !~ '^[a-z][a-z0-9_-]{0,23}$' or n in ('plan',root_payload->>'node')
     or p_id is distinct from private.hosted_objective_node_id(p_root,n)
     or jsonb_typeof(payload->'sources') is distinct from 'array' then
    raise exception 'Objective child binding changed' using errcode='23505';
  end if;
  maximum:=(root_payload->>'maximum')::int;
  support_limit:=3*least(256,maximum);
  if maximum not between 1 and 512 or base.max_output<>least(maximum,256)
     or (root_payload ? 'support_budget' and root_payload->'support_budget' is distinct from to_jsonb(support_limit))
     or p_max_output is null or p_max_output not between 1 and (case when n='answer' then maximum else least(256,maximum) end)
     or (n='answer' and p_max_output<>maximum)
     or jsonb_array_length(payload->'sources')>3 then
    raise exception 'Invalid objective budget' using errcode='22023';
  end if;
  for source_item in select value from jsonb_array_elements(payload->'sources') loop
    source_task:=source_item->>'task';
    if source_task is null or source_task !~ '^[a-z][a-z0-9_-]{0,23}$'
      or source_task in ('answer','plan',n) then raise exception 'Invalid dependency' using errcode='22023'; end if;
    source_id:=case when source_task=root_payload->>'node' then p_root
      else private.hosted_objective_node_id(p_root,source_task) end;
    if source_item->>'id' is distinct from source_id::text or source_id=any(refs) then
      raise exception 'Dependency binding changed' using errcode='23505';
    end if;
    if source_id<>p_root and not exists(select 1 from private.objective_dispatches
      where root=p_root and child=source_id and node=source_task) then
      raise exception 'Dependency not in objective' using errcode='42501';
    end if;
    refs:=array_append(refs,source_id);
  end loop;
  if not (array_remove(refs,p_root) @> p_sources and p_sources @> array_remove(refs,p_root)) then
    raise exception 'Dependency set changed' using errcode='23505';
  end if;
  select * into existing_dispatch from private.objective_dispatches where root=p_root and child=p_id;
  if found then
    if existing_dispatch.consent_digest is distinct from p_digest or existing_dispatch.node is distinct from n
       or existing_dispatch.max_output is distinct from p_max_output or existing_dispatch.sources is distinct from p_sources
       or not exists(select 1 from private.gemini_chat_runs
          where id=p_id and prompt=p_prompt and expires_at>clock_timestamp()) then
      raise exception 'Child already consumed or forgotten' using errcode='23505';
    end if;
    return private.read_gemini_chat_impl(p_id,p_workspace);
  end if;
  if exists(select 1 from private.objective_dispatches d left join private.gemini_chat_runs r on r.id=d.child
      where d.root=p_root and (r.id is null or r.expires_at<=clock_timestamp() or d.max_output is null or d.node is null
          or d.node in ('answer',n))) then
    raise exception 'Objective child unavailable or already issued' using errcode='23505';
  end if;
  select count(*)::int,coalesce(sum(d.max_output),0)::int,
    coalesce(sum(d.max_output) filter(where d.node<>'answer'),0)::int
      into child_count,reserved,support_reserved from private.objective_dispatches d where d.root=p_root;
  -- Three children include the final answer; a planner root cannot spend
  -- its final-answer slot on a third specialist.
  if child_count>=3 or (n<>'answer' and child_count>=2)
     or base.max_output+reserved+p_max_output>support_limit+maximum
     or (n<>'answer' and base.max_output+support_reserved+p_max_output>support_limit) then
    raise exception 'Objective budget exhausted' using errcode='22023';
  end if;
  result:=private.submit_gemini_child_impl(p_root,p_id,p_workspace,p_prompt,p_max_output,p_sources);
  update private.objective_dispatches set node=n,max_output=p_max_output,consent_digest=p_digest,sources=p_sources
    where root=p_root and child=p_id;
  update private.gemini_chat_runs set objective_root_id=p_root,objective_root_created_at=root_job.created_at,
    objective_root_expires_at=base.expires_at,objective_node=n,objective_sources=p_sources
    where id=p_id and objective_root_id is null;
  if not found then raise exception 'Child lineage conflict' using errcode='23505'; end if;
  return result;
end $$;
create function public.submit_confirmed_gemini_child(p_root uuid,p_id uuid,p_workspace uuid,
  p_prompt text,p_max_output integer,p_sources uuid[],p_digest text,p_consent boolean)
returns jsonb language sql security invoker set search_path='' as $$
  select private.submit_confirmed_gemini_child_impl(p_root,p_id,p_workspace,p_prompt,p_max_output,p_sources,p_digest,p_consent)
$$;
revoke all on function private.submit_confirmed_gemini_child_impl(uuid,uuid,uuid,text,integer,uuid[],text,boolean),
  public.submit_confirmed_gemini_child(uuid,uuid,uuid,text,integer,uuid[],text,boolean) from public,anon,authenticated,service_role;
grant execute on function private.submit_confirmed_gemini_child_impl(uuid,uuid,uuid,text,integer,uuid[],text,boolean),
  public.submit_confirmed_gemini_child(uuid,uuid,uuid,text,integer,uuid[],text,boolean) to authenticated;
-- Legacy application consumers must be upgraded before applying this forward
-- migration. Do not leave a second unconfirmed authenticated submit path.
revoke execute on function private.submit_gemini_child_impl(uuid,uuid,uuid,text,integer,uuid[]),
  public.submit_gemini_child(uuid,uuid,uuid,text,integer,uuid[]) from authenticated;

-- Recheck retained root and every independently released dependency at the
-- irreversible effect boundary, not only when the human confirms a child.
alter function private.mark_durable_job_effect_impl(uuid,uuid,bigint) rename to mark_job_with_sources;
revoke all on function private.mark_job_with_sources(uuid,uuid,bigint) from public,anon,authenticated,service_role;
create function private.mark_durable_job_effect_impl(p_id uuid,p_worker uuid,p_fence bigint)
returns text language plpgsql security definer set search_path='' as $$
declare child private.gemini_chat_runs%rowtype; root private.gemini_chat_runs%rowtype;
  j private.durable_jobs%rowtype; source record; dependency uuid;
begin
  select * into j from private.durable_jobs where id=p_id;
  if j.kind='gemini_chat' and j.effect_started_at is null then
    select * into child from private.gemini_chat_runs where id=p_id;
    if child.objective_root_id is not null then
      -- Root first: the stop/forget/enqueue operations use the same lock.
      select r.* into root from private.gemini_chat_runs r join private.durable_jobs parent on parent.id=r.id
        where r.id=child.objective_root_id and parent.created_at=child.objective_root_created_at
          and parent.actor_id=j.actor_id and parent.workspace_id=j.workspace_id and parent.kind='gemini_chat'
          and parent.state='succeeded' and r.objective_stopped_at is null and r.expires_at>clock_timestamp()
          and (r.account_id,r.credential_id,r.model_id)=(child.account_id,child.credential_id,child.model_id)
          for share of r,parent;
      if not found then return 'CONTEXT_REVOKED'; end if;
      foreach dependency in array array_prepend(root.id,child.objective_sources) loop
        select private.gemini_chat_projection(q,r) as value into source
          from private.durable_jobs q join private.gemini_chat_runs r using(id)
          where q.id=dependency and q.kind='gemini_chat' and q.actor_id=j.actor_id and q.workspace_id=j.workspace_id
            and q.state='succeeded' and r.expires_at>clock_timestamp()
            and (r.account_id,r.credential_id,r.model_id)=(root.account_id,root.credential_id,root.model_id)
          for share of q,r;
        if not found or source.value->>'answer_state' is distinct from 'available' then return 'CONTEXT_REVOKED'; end if;
      end loop;
    elsif exists(select 1 from private.objective_dispatches d where d.child=p_id) then
      -- No trusted lineage for an old mapped child. Never infer a new grant.
      return 'CONTEXT_REVOKED';
    end if;
  end if;
  return private.mark_job_with_sources(p_id,p_worker,p_fence);
end $$;
create or replace function public.mark_durable_job_effect(p_id uuid,p_worker uuid,p_fence bigint)
returns text language sql security invoker set search_path='' as $$
  select private.mark_durable_job_effect_impl(p_id,p_worker,p_fence)
$$;
revoke all on function private.mark_durable_job_effect_impl(uuid,uuid,bigint) from public,anon,authenticated,service_role;
grant execute on function private.mark_durable_job_effect_impl(uuid,uuid,bigint) to service_role;

-- Caller-scoped metadata only. When the root expires or is purged, surviving
-- children are visible until their original expiry, with no new execution
-- authority and no reconstruction of the expired root prompt or plan.
create function private.hosted_objective_recovery_impl(p_workspace uuid,p_root uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); stamp timestamptz; root_status text; rows jsonb;
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor) then
    raise exception 'Forbidden' using errcode='42501'; end if;
  select j.created_at into stamp from private.durable_jobs j join private.gemini_chat_runs r using(id)
    where j.id=p_root and j.kind='gemini_chat' and j.actor_id=actor and j.workspace_id=p_workspace
      and r.objective_root_id is null and r.expires_at>clock_timestamp()
      and private.hosted_objective_payload(r.prompt)->>'root'=p_root::text;
  root_status:=case when found then 'retained' else 'unavailable' end;
  if stamp is null then
    select min(r.objective_root_created_at) into stamp from private.gemini_chat_runs r join private.durable_jobs j using(id)
      where r.objective_root_id=p_root and j.actor_id=actor and j.workspace_id=p_workspace and j.kind='gemini_chat'
        and r.expires_at>clock_timestamp() having count(distinct r.objective_root_created_at)=1;
  end if;
  if stamp is null then raise exception 'Objective unavailable' using errcode='42501'; end if;
  select coalesce(jsonb_agg(t.entry order by t.created_at,t.id),'[]'::jsonb) into rows from (
    select j.id,j.created_at,jsonb_build_object('id',j.id,
      'node',case when j.id=p_root then private.hosted_objective_payload(r.prompt)->>'node'
                  else r.objective_node end,
      'state',j.state,'expires_at',r.expires_at,'created_at',j.created_at,
      'answer_state',v.value->>'answer_state','receipt_id',v.value#>>'{receipt,id}',
      'released_output_tokens',v.value#>'{usage,output_tokens}') as entry
    from private.durable_jobs j join private.gemini_chat_runs r using(id)
    cross join lateral (select private.gemini_chat_projection(j,r) as value) v
    where j.actor_id=actor and j.workspace_id=p_workspace and j.kind='gemini_chat' and r.expires_at>clock_timestamp()
      and ((j.id=p_root and j.created_at=stamp and root_status='retained')
          or (r.objective_root_id=p_root and r.objective_root_created_at=stamp))
    order by j.created_at,j.id limit 5
  ) t;
  if jsonb_array_length(rows) not between 1 and 4 then raise exception 'Objective lineage conflict' using errcode='23505'; end if;
  return jsonb_build_object('root_id',p_root,'actor_id',actor,'workspace_id',p_workspace,
    'root_status',root_status,'entries',rows);
end $$;
create function public.hosted_objective_recovery(p_workspace uuid,p_root uuid) returns jsonb
language sql security invoker set search_path='' as $$
  select private.hosted_objective_recovery_impl(p_workspace,p_root)
$$;
revoke all on function private.hosted_objective_recovery_impl(uuid,uuid),public.hosted_objective_recovery(uuid,uuid)
  from public,anon,authenticated,service_role;
grant execute on function private.hosted_objective_recovery_impl(uuid,uuid),public.hosted_objective_recovery(uuid,uuid)
  to authenticated;

-- A root with a retained linked child cannot be individually forgotten:
-- the original task/excerpts may be retained by that child. Require a
-- separate explicit, exact group deletion instead.
alter function private.forget_gemini_chat_impl(uuid,uuid) rename to forget_unlinked_gemini_chat;
revoke all on function private.forget_unlinked_gemini_chat(uuid,uuid) from public,anon,authenticated,service_role;
create function private.forget_gemini_chat_impl(p_id uuid,p_workspace uuid)
returns boolean language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid();
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor) then
    raise exception 'Forbidden' using errcode='42501'; end if;
  perform 1 from private.gemini_chat_runs r join private.durable_jobs j using(id)
    where r.id=p_id and j.actor_id=actor and j.workspace_id=p_workspace and j.kind='gemini_chat'
    for update of r,j;
  if not found then raise exception 'Forbidden' using errcode='42501'; end if;
  if exists(select 1 from private.gemini_chat_runs r join private.durable_jobs j using(id)
      where j.actor_id=actor and j.workspace_id=p_workspace and r.expires_at>clock_timestamp()
      and (r.objective_root_id=p_id or r.id in(select child from private.objective_dispatches where root=p_id))) then
    raise exception 'Forget the linked objective group explicitly' using errcode='23505';
  end if;
  return private.forget_unlinked_gemini_chat(p_id,p_workspace);
end $$;
create or replace function public.forget_gemini_chat(p_id uuid,p_workspace uuid) returns boolean
language sql security invoker set search_path='' as $$
  select private.forget_gemini_chat_impl(p_id,p_workspace)
$$;
revoke all on function private.forget_gemini_chat_impl(uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function private.forget_gemini_chat_impl(uuid,uuid) to authenticated;

create function private.forget_hosted_objective_impl(p_workspace uuid,p_root uuid,p_ids uuid[],p_consent boolean)
returns boolean language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); view jsonb; ids uuid[]; item uuid;
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor) or p_consent is distinct from true
     or p_ids is null or cardinality(p_ids) not between 1 and 4 or array_position(p_ids,null) is not null
     or cardinality(p_ids)<>(select count(distinct x) from unnest(p_ids) x) then
    raise exception 'Exact group consent required' using errcode='42501'; end if;
  -- Lock root first, then the retained child group. No concurrent enqueue
  -- can change the group between the user's preview and deletion.
  perform 1 from private.gemini_chat_runs r join private.durable_jobs j using(id)
    where r.id=p_root and j.actor_id=actor and j.workspace_id=p_workspace for update of r,j;
  perform 1 from private.gemini_chat_runs r join private.durable_jobs j using(id)
    where r.objective_root_id=p_root and j.actor_id=actor and j.workspace_id=p_workspace
    order by r.id for update of r,j;
  view:=private.hosted_objective_recovery_impl(p_workspace,p_root);
  select array_agg((e->>'id')::uuid order by (e->>'id')::uuid) into ids from jsonb_array_elements(view->'entries') e;
  if exists(select 1 from private.objective_dispatches d
      join private.gemini_chat_runs r on r.id=d.child
      join private.durable_jobs j on j.id=r.id
      where d.root=p_root and j.actor_id=actor and j.workspace_id=p_workspace
        and r.expires_at>clock_timestamp() and not (r.id=any(ids))) then
    raise exception 'Legacy linked request not included in retained group' using errcode='23505';
  end if;
  if not (ids @> p_ids and p_ids @> ids) or exists(select 1 from private.durable_jobs j
      join private.gemini_chat_runs r using(id) where j.id=any(ids) and
      (j.state not in ('succeeded','failed','cancelled') or
       private.gemini_chat_projection(j,r)->>'answer_state'='accounting_pending' or
       r.allow_local_recovery and r.objective_stopped_at is null and r.local_recovery_outcome is null
          and j.state='failed' and j.created_at>clock_timestamp()-interval '10 minutes'))
     or exists(select 1 from public.ai_free_quota_reservations q where q.request_id=any(ids)
          and q.execution_state not in ('settled','cancelled','expired')) then
    raise exception 'Objective group changed or not settled' using errcode='23505'; end if;
  foreach item in array array_remove(ids,p_root) loop
    if not private.forget_unlinked_gemini_chat(item,p_workspace) then raise exception 'Objective changed' using errcode='23505'; end if;
  end loop;
  if p_root=any(ids) and not private.forget_unlinked_gemini_chat(p_root,p_workspace) then
    raise exception 'Objective changed' using errcode='23505'; end if;
  return true;
end $$;
create function public.forget_hosted_objective(p_workspace uuid,p_root uuid,p_ids uuid[],p_consent boolean)
returns boolean language sql security invoker set search_path='' as $$
  select private.forget_hosted_objective_impl(p_workspace,p_root,p_ids,p_consent)
$$;
revoke all on function private.forget_hosted_objective_impl(uuid,uuid,uuid[],boolean),
  public.forget_hosted_objective(uuid,uuid,uuid[],boolean) from public,anon,authenticated,service_role;
grant execute on function private.forget_hosted_objective_impl(uuid,uuid,uuid[],boolean),
  public.forget_hosted_objective(uuid,uuid,uuid[],boolean) to authenticated;
revoke all on function private.hosted_objective_payload(text),private.hosted_objective_node_id(uuid,text)
  from public,anon,authenticated,service_role;
commit;
