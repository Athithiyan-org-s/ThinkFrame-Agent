-- A dedicated reviewed render is an ordinary bounded pure workflow job.
-- No new queue, hosted media provider, service-role Storage upload or public
-- artifact URL. Its small validated bytes stay in the private job result.
begin;
alter table private.tool_workflow_runs add column media_expires_at timestamptz,
  add column media_mime text check(media_mime in ('image/bmp','audio/wav')),
  add constraint media_render_marker check((media_expires_at is null)=(media_mime is null));
create or replace function private.workflow_checkpoint_impl(
  p_id uuid,p_worker uuid,p_fence bigint,p_node text,p_output jsonb
) returns jsonb language plpgsql security definer set search_path='' as $$
declare context jsonb; fingerprint bytea; progress private.workflow_progress%rowtype; node jsonb;
begin
  -- Locks the job before the checkpoint, in the same order as finalization.
  context:=private.read_tool_workflow_context_impl(p_id,p_worker,p_fence);
  if context is null or context->>'id' is distinct from p_id::text then
    raise exception 'Workflow unavailable' using errcode='42501';
  end if;
  fingerprint:=sha256(convert_to(context::text,'UTF8'));
  select * into progress from private.workflow_progress where job_id=p_id for update;
  if not found then
    insert into private.workflow_progress(job_id,context_digest)
      values(p_id,fingerprint) returning * into progress;
  elsif progress.context_digest is distinct from fingerprint then
    raise exception 'Workflow source changed' using errcode='42501';
  end if;
  if p_node is null and p_output is null then return progress.results; end if;
  select value into node from jsonb_array_elements(context->'plan') where value->>'id'=p_node;
  if node is null or jsonb_typeof(p_output) is distinct from 'object'
      or octet_length(p_output::text)>48000
      or node->>'tool' not in ('sha256','text_stats','json_keys','media_info','line_diff','render_media')
      or (node->>'from_node' is not null and not (progress.results ? (node->>'from_node')))
      or (node#>>'{when,node}' is not null and not (progress.results ? (node#>>'{when,node}'))) then
    raise exception 'Invalid workflow step' using errcode='22023';
  end if;
  if progress.results ? p_node then
    if progress.results->p_node is distinct from p_output then
      raise exception 'Committed workflow step changed' using errcode='23505';
    end if;
  else
    update private.workflow_progress set results=results||jsonb_build_object(p_node,p_output)
      where job_id=p_id returning * into progress;
  end if;
  return progress.results;
end $$;
create or replace function private.list_tool_workflows_impl(p_workspace uuid)
returns jsonb language sql stable security definer set search_path='' as $$
  select coalesce(jsonb_agg(row_data order by created_at desc,id),'[]'::jsonb)
  from (
    select j.id,j.created_at,private.job_projection(j) row_data
    from private.durable_jobs j join private.tool_workflow_runs r on r.id=j.id
    where j.workspace_id=p_workspace and j.actor_id=auth.uid() and j.kind='workflow_run'
      and r.actor_id=j.actor_id and r.workspace_id=j.workspace_id and r.media_expires_at is null
      and private.job_actor_allowed(j.workspace_id,j.actor_id)
    order by j.created_at desc,j.id limit 10
  ) bounded
$$;
create or replace function private.read_tool_workflow_impl(p_id uuid,p_workspace uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); j private.durable_jobs%rowtype;
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor) then
    raise exception 'Forbidden' using errcode='42501';
  end if;
  select q.* into j from private.durable_jobs q join private.tool_workflow_runs r on r.id=q.id
    where q.id=p_id and q.workspace_id=p_workspace and q.actor_id=actor and q.kind='workflow_run'
      and r.workspace_id=q.workspace_id and r.actor_id=q.actor_id and r.media_expires_at is null;
  if not found then raise exception 'Forbidden' using errcode='42501'; end if;
  return private.job_projection(j);
end $$;

create function private.media_render_jobs_impl(p_workspace uuid,p_action text,p_id uuid,p_design jsonb,p_consent boolean)
returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); mime text; plan jsonb; run private.tool_workflow_runs%rowtype; job private.durable_jobs%rowtype;
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor)
     or p_action is null or p_action not in ('submit','list','read','cancel','erase')
     or (p_action='list')<>(p_id is null) or (p_action='submit')<>(p_design is not null)
     or p_consent is distinct from (p_action in ('submit','erase')) then
    raise exception 'Media permission denied' using errcode='42501';
  end if;
  if p_action='submit' then
    if jsonb_typeof(p_design) is distinct from 'object' or octet_length(p_design::text)>4096
       or coalesce(p_design->>'kind','') not in ('graphic','melody') then
      raise exception 'Invalid design' using errcode='22023';
    end if;
    mime:=case p_design->>'kind' when 'graphic' then 'image/bmp' else 'audio/wav' end;
    plan:=jsonb_build_array(jsonb_build_object('id','render','tool','render_media','input',p_design::text));
    perform pg_advisory_xact_lock(hashtextextended(p_id::text,0));
    select * into run from private.tool_workflow_runs where id=p_id;
    if found then
      if (run.actor_id,run.workspace_id,run.plan,run.media_mime) is distinct from (actor,p_workspace,plan,mime)
         or run.media_expires_at<=clock_timestamp() then
        raise exception 'Media conflict' using errcode='23505';
      end if;
    else
      perform pg_advisory_xact_lock(hashtextextended(p_workspace::text||actor::text,3));
      if (select count(*) from private.tool_workflow_runs where workspace_id=p_workspace and actor_id=actor
            and created_at>clock_timestamp()-interval '1 hour')>=20
        or (select count(*) from private.tool_workflow_runs where workspace_id=p_workspace and actor_id=actor
            and media_expires_at is not null and created_at>clock_timestamp()-interval '24 hours')>=20
        or (select count(*) from private.durable_jobs where workspace_id=p_workspace and actor_id=actor
            and kind='workflow_run' and state in ('queued','running'))>=4 then
        raise exception 'Media capacity reached' using errcode='22023';
      end if;
      perform private.enqueue_durable_job_impl(p_id,p_workspace,actor,'workflow_run',p_id,clock_timestamp()+interval '5 minutes',3);
      insert into private.tool_workflow_runs(id,workspace_id,actor_id,plan,media_mime,media_expires_at)
        values(p_id,p_workspace,actor,plan,mime,clock_timestamp()+interval '24 hours');
    end if;
  elsif p_action in ('read','cancel','erase') then
    select j.* into job from private.durable_jobs j join private.tool_workflow_runs r on r.id=j.id
      where j.id=p_id and j.kind='workflow_run' and j.actor_id=actor and j.workspace_id=p_workspace
        and r.actor_id=actor and r.workspace_id=p_workspace and r.media_expires_at>clock_timestamp() for update of j;
    if not found then raise exception 'Media unavailable' using errcode='42501'; end if;
    if p_action='cancel' then
      perform private.cancel_durable_job_impl(p_id,p_workspace);
    elsif p_action='erase' then
      if job.state in ('queued','running') then raise exception 'Cancel first' using errcode='42501'; end if;
      update private.tool_workflow_runs set media_expires_at=clock_timestamp(),plan='[]'::jsonb where id=p_id;
      delete from private.workflow_progress where job_id=p_id;
      update private.durable_jobs set result=null where id=p_id;
    end if;
  end if;
  return (select coalesce(jsonb_agg(jsonb_build_object(
    'id',j.id,'workspace_id',j.workspace_id,'actor_id',j.actor_id,'state',j.state,'mime',r.media_mime,
    'expires_at',r.media_expires_at,'artifact',case when p_action='read' and j.state='succeeded' then j.result#>'{nodes,render}' end
  ) order by j.created_at desc,j.id),'[]'::jsonb)
    from private.durable_jobs j join private.tool_workflow_runs r on r.id=j.id
    where j.kind='workflow_run' and j.workspace_id=p_workspace and j.actor_id=actor
      and r.workspace_id=p_workspace and r.actor_id=actor and r.media_expires_at>clock_timestamp()
      and (p_action not in ('submit','read') or j.id=p_id));
end $$;
create function public.media_render_jobs(p_workspace uuid,p_action text,p_id uuid,p_design jsonb,p_consent boolean)
returns jsonb language sql security invoker set search_path='' as $$
  select private.media_render_jobs_impl(p_workspace,p_action,p_id,p_design,p_consent)
$$;
revoke all on function private.media_render_jobs_impl(uuid,text,uuid,jsonb,boolean),public.media_render_jobs(uuid,text,uuid,jsonb,boolean)
  from public,anon,authenticated,service_role;
grant execute on function private.media_render_jobs_impl(uuid,text,uuid,jsonb,boolean),public.media_render_jobs(uuid,text,uuid,jsonb,boolean) to authenticated;
create function private.expire_media_renders_impl() returns integer
language plpgsql security definer set search_path='' as $$
declare n integer;
begin
  delete from private.durable_jobs where id in (
    select j.id from private.durable_jobs j join private.tool_workflow_runs r on r.id=j.id
    where j.kind='workflow_run' and j.state not in ('queued','running')
      and r.media_expires_at<=clock_timestamp() and r.created_at<clock_timestamp()-interval '24 hours'
    order by r.created_at limit 100 for update of j skip locked);
  get diagnostics n=row_count;
  return n;
end $$;
create function public.expire_media_renders() returns integer language sql security invoker set search_path='' as $$
  select private.expire_media_renders_impl()
$$;
revoke all on function private.expire_media_renders_impl(),public.expire_media_renders() from public,anon,authenticated,service_role;
grant execute on function private.expire_media_renders_impl(),public.expire_media_renders() to service_role;
commit;
