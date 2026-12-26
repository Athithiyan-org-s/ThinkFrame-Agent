-- No workflow inputs, intermediate outputs, lease details or worker IDs.
begin;
create function private.workflow_activity_impl(p_workspace uuid,p_id uuid)
returns jsonb language sql stable security definer set search_path='' as $$
  select jsonb_build_object('workspace_id',j.workspace_id,'actor_id',j.actor_id,'id',j.id,
    'attempt',j.attempt,'state',j.state,'nodes',(
      select jsonb_agg(jsonb_build_object('id',n.item->>'id','tool',n.item->>'tool',
        'state',case
          when (observed.outputs->(n.item->>'id'))->'skipped'='true'::jsonb then 'skipped'
          when observed.outputs ? (n.item->>'id') then 'completed'
          when j.state in ('queued','running') then 'pending'
          else 'unavailable' end) order by n.ordinal)
      from jsonb_array_elements(r.plan) with ordinality as n(item,ordinal)
    ))
    from private.durable_jobs j
    join private.tool_workflow_runs r on r.id=j.id and r.workspace_id=j.workspace_id and r.actor_id=j.actor_id
    left join private.workflow_progress p on p.job_id=j.id
    cross join lateral (select coalesce(j.result->'nodes',p.results,'{}'::jsonb) as outputs) observed
    where j.id=p_id and j.resource_id=j.id and j.kind='workflow_run'
      and j.workspace_id=p_workspace and j.actor_id=auth.uid()
      and private.job_actor_allowed(j.workspace_id,j.actor_id)
$$;
revoke all on function private.workflow_activity_impl(uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function private.workflow_activity_impl(uuid,uuid) to authenticated;
create function public.workflow_activity(p_workspace uuid,p_id uuid)
returns jsonb language sql stable security invoker set search_path='' as $$
  select private.workflow_activity_impl(p_workspace,p_id)
$$;
revoke all on function public.workflow_activity(uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function public.workflow_activity(uuid,uuid) to authenticated;
commit;
