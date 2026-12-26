-- Only pure workflow nodes may be resumed from this ledger. The existing
-- lease reader also checks lifetime and authority for local answer references.
begin;
create table private.workflow_progress (
  job_id uuid primary key references private.tool_workflow_runs(id) on delete cascade,
  context_digest bytea not null check (octet_length(context_digest)=32),
  results jsonb not null default '{}'::jsonb check (
    jsonb_typeof(results)='object' and octet_length(results::text)<=48000)
);
alter table private.workflow_progress enable row level security;
alter table private.workflow_progress force row level security;
revoke all on private.workflow_progress from public,anon,authenticated,service_role;

create function private.workflow_checkpoint_impl(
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
      or node->>'tool' not in ('sha256','text_stats','json_keys','media_info','line_diff')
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
revoke all on function private.workflow_checkpoint_impl(uuid,uuid,bigint,text,jsonb)
  from public,anon,authenticated,service_role;
grant execute on function private.workflow_checkpoint_impl(uuid,uuid,bigint,text,jsonb) to service_role;
create function public.workflow_checkpoint(
  p_id uuid,p_worker uuid,p_fence bigint,p_node text,p_output jsonb
) returns jsonb language sql security invoker set search_path='' as $$
  select private.workflow_checkpoint_impl(p_id,p_worker,p_fence,p_node,p_output)
$$;
revoke all on function public.workflow_checkpoint(uuid,uuid,bigint,text,jsonb)
  from public,anon,authenticated,service_role;
grant execute on function public.workflow_checkpoint(uuid,uuid,bigint,text,jsonb) to service_role;

-- Terminal jobs retain their normal result or failure record only.
create function private.clear_workflow_progress() returns trigger
language plpgsql security definer set search_path='' as $$
begin
  delete from private.workflow_progress where job_id=new.id;
  return new;
end $$;
revoke all on function private.clear_workflow_progress() from public,anon,authenticated,service_role;
create trigger workflow_progress_terminal after update of state on private.durable_jobs
for each row when (new.kind='workflow_run' and new.state in
    ('succeeded','failed','cancelled','reconciliation_required'))
execute function private.clear_workflow_progress();
commit;
