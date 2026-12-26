-- Expose only task identities, roles and lifecycle states through the
-- existing actor-scoped local run projection. Raw checkpoints stay private.
create or replace function private.local_ai_projection(j private.durable_jobs,r private.local_ai_runs)
returns jsonb language sql stable security invoker set search_path='' as $$
  select private.job_projection(j) || jsonb_build_object(
    'mode',(r).mode,'prompt',(r).prompt,'max_output',(r).max_output,
    'parent_id',(r).parent_id,'expires_at',(r).expires_at,'created_at',(j).created_at,
    'activity',case when (r).objective_checkpoint is null then null else (
      select jsonb_agg(jsonb_build_object(
        'id',task.id,'role',task.role,
        'state',case
          when (r).objective_checkpoint->'outputs' ? task.id then 'completed'
          when (r).objective_checkpoint->'missed' ? task.id then 'incomplete'
          when (j).state not in ('queued','running')
            and (r).objective_checkpoint->'started' ? task.id then 'incomplete'
          when (j).state not in ('queued','running') then 'skipped'
          when (j).state = 'running' and (r).objective_checkpoint->'started' ? task.id then 'running'
          else 'pending'
        end
      ) order by task.position)
      from (
        select node->>'id' as id,node->>'role' as role,position
        from jsonb_array_elements((r).objective_checkpoint#>'{proposal,tasks}')
          with ordinality as items(node,position)
        union all
        select 'answer',case
          when jsonb_array_length((r).objective_checkpoint#>'{proposal,tasks}') = 0 then 'chat'
          else 'finalize'
        end,2147483647
      ) as task
    ) end)
$$;
