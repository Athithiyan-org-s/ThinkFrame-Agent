-- A bounded read of the existing ledgers. A lease is not a CPU sample.
begin;
create function public.objective_retained_usage(p_workspace uuid,p_id uuid) returns jsonb
language plpgsql security definer set search_path='' as $$
declare a uuid:=auth.uid(); i private.objective_intakes%rowtype; report jsonb;
begin
  if private.job_actor_allowed(p_workspace,a) is not true then
    raise exception 'Workspace unavailable' using errcode='42501'; end if;
  select * into i from private.objective_intakes where id=p_id and actor_id=a and workspace_id=p_workspace
    and erased_at is null and expires_at>clock_timestamp() for share;
  if not found or i.admitted_proposal is null then return '{}'::jsonb; end if;
  with legs as (
    select p_id as id union select id from private.route_legs where root_id=p_id
  ), jobs as (
    select j.id,j.kind,j.result from private.durable_jobs j where j.workspace_id=p_workspace and j.actor_id=a
      and (j.id in (select id from legs) or j.id in (
        select g.id from private.gemini_chat_runs g where g.objective_root_id in (select id from legs)))
  ), attempts as (
    select x.* from private.durable_attempt_resources x join jobs on jobs.id=x.job_id
      where x.actor_id=a and x.workspace_id=p_workspace
  ), holds as (
    select h.job_id,h.fence,h.dispatch_id,h.opened_at,h.released_at from private.neural_compute_holds h
      join jobs on jobs.id=h.job_id
  ), occupancy as (
    select h.dispatch_id,h.opened_at,h.released_at,false as delegated from holds h
    union all
    select d.dispatch_id,d.opened_at,d.released_at,true from private.neural_delegated_speech_holds d
      join holds h using(dispatch_id,job_id,fence)
  )
  select jsonb_build_object('id',p_id,'workspace_id',p_workspace,'actor_id',a,'proposal_id',i.admitted_proposal,
    'observed_at',statement_timestamp(),
    'known_attempts',(select count(*) from attempts),
    'timed_attempts',(select count(*) from attempts where receipt_digest is not null),
    'recorded_worker_ms',(select sum(worker_elapsed_ms) from attempts where receipt_digest is not null),
    'lease_ms',(select sum(greatest(0,floor(1000*extract(epoch from
      coalesce(c.closed,least(c.reserved_until,statement_timestamp()))-c.started)))) from private.compute_intervals c
        join attempts x on x.job_id=c.job_id and x.fence=c.fence),
    'open_holds',(select count(*) from occupancy where released_at is null),
    'open_speech_holds',(select count(*) from occupancy where delegated and released_at is null),
    'closed_hold_ms',(select sum(floor(1000*extract(epoch from released_at-opened_at))) from occupancy),
    'measured_cpu_ms',null,'gpu_utilization',null,
    'result_json_bytes',(select coalesce(sum(octet_length(result::text)),0) from jobs),
    'specialist_json_bytes',(select coalesce(sum(octet_length(s.result::text)),0)
      from private.local_specialist_tasks s join jobs j on j.id=s.root),
    'checkpoint_bytes',(select coalesce(sum(octet_length(c.artifact)),0)
      from private.neural_media_chunk_attempts c join jobs j on j.id=c.job_id),
    'media_bytes',(select coalesce(sum(octet_length(n.artifact)),0) from private.neural_media n join jobs j using(id)),
    'caption_revision_bytes',(select coalesce(sum(octet_length(c.artifact)),0)
      from private.neural_caption_revisions c join jobs j on j.id=c.job_id),
    'media_reserved_bytes',(select graph_media_storage_bytes_reserved from private.route_roots where root_id=p_id),
    'media_limit_bytes',(select graph_media_storage_bytes_limit from private.route_roots where root_id=p_id))
    into report;
  return report;
end $$;
revoke all on function public.objective_retained_usage(uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function public.objective_retained_usage(uuid,uuid) to authenticated;
commit;
