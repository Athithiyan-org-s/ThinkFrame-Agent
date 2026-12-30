begin;
create function private.list_tool_workflows_impl(p_workspace uuid)
returns jsonb language sql stable security definer set search_path='' as $$
  select coalesce(jsonb_agg(row_data order by created_at desc,id),'[]'::jsonb)
  from (
    select j.id,j.created_at,private.job_projection(j) row_data
    from private.durable_jobs j join private.tool_workflow_runs r on r.id=j.id
    where j.workspace_id=p_workspace and j.actor_id=auth.uid() and j.kind='workflow_run'
      and r.actor_id=j.actor_id and r.workspace_id=j.workspace_id
      and private.job_actor_allowed(j.workspace_id,j.actor_id)
    order by j.created_at desc,j.id limit 10
  ) bounded
$$;
revoke all on function private.list_tool_workflows_impl(uuid) from public,anon,authenticated,service_role;
grant execute on function private.list_tool_workflows_impl(uuid) to authenticated;
create function public.list_tool_workflows(p_workspace uuid)
returns jsonb language sql stable security invoker set search_path='' as $$
  select private.list_tool_workflows_impl(p_workspace)
$$;
revoke all on function public.list_tool_workflows(uuid) from public,anon,authenticated,service_role;
grant execute on function public.list_tool_workflows(uuid) to authenticated;
commit;
