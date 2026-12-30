-- Unit 099: explicit standalone replacement after independent classification.
-- Graph jobs remain governed by the reviewed revision/authorization controller.
begin;
create table private.neural_replacement_lineage (
  previous_job uuid primary key,
  previous_dispatch uuid not null unique references private.neural_compute_holds(dispatch_id),
  replacement_job uuid not null unique,
  workspace_id uuid not null,
  actor_id uuid not null,
  created_at timestamptz not null default clock_timestamp(),
  check(previous_job<>replacement_job)
);
alter table private.neural_replacement_lineage enable row level security;
alter table private.neural_replacement_lineage force row level security;
revoke all on private.neural_replacement_lineage from public,anon,authenticated,service_role;

create function private.neural_replacement_allowed(p_previous uuid,p_workspace uuid,p_actor uuid)
returns boolean language sql security definer set search_path='' as $body$
  select exists(
    select 1 from private.durable_jobs j
    join private.neural_media n on n.id=j.id
    join private.neural_invocation_attempts a on a.job_id=j.id and a.state='reconciled'
    join private.neural_compute_holds h on h.dispatch_id=a.dispatch_id and h.released_at is not null
    join private.neural_supervisor_releases r on r.dispatch_id=h.dispatch_id and r.receipt_id is not null
    join private.neural_release_decisions d on d.dispatch_id=h.dispatch_id
      and d.decision='confirm_release' and d.primary_receipt_id=r.receipt_id
    where j.id=p_previous and j.workspace_id=p_workspace and j.actor_id=p_actor
      and j.kind='neural_media' and j.state in ('failed','cancelled','reconciliation_required')
      and j.result is null and n.artifact is null and j.finished_at is not null
      and n.expires_at>clock_timestamp() and private.job_actor_allowed(p_workspace,p_actor)
      and private.entitlement_job_allowed(p_workspace,'neural_media',j.id,true)
      and not exists(select 1 from private.route_legs l where l.id=j.id)
      and not exists(select 1 from private.neural_media_longform f where f.id=j.id)
      and not exists(select 1 from private.neural_replacement_lineage x where x.previous_job=j.id)
      and not exists(select 1 from private.neural_compute_holds x where x.job_id=j.id and x.released_at is null)
      and not exists(select 1 from private.neural_delegated_speech_holds x where x.job_id=j.id
        and (x.released_at is null or x.receipt_id is distinct from d.speech_receipt_id))
      and (n.source is null or exists(select 1 from private.vision_sources(p_workspace,p_actor) x where x=n.source))
      and (n.caption_source is null or exists(select 1 from private.vision_sources(p_workspace,p_actor) x where x=n.caption_source))
      and exists(select 1 from private.compute_listeners l where l.route=n.route and p_workspace=any(l.workspaces)
        and l.seen_at>clock_timestamp()-interval '45 seconds'
        and private.compute_free(l.device,l.identity,l.slots))
      and (n.route->>'family' not in ('speech-caption-srt','speech-caption-vtt','video-understanding')
        or (not exists(select 1 from private.neural_delegated_speech_holds x where x.released_at is null)
          and not exists(select 1 from private.neural_compute_holds x where x.device='cpu' and x.released_at is null)
          and not exists(select 1 from private.compute_allocations c join private.durable_jobs q
            on q.id=c.job_id and q.fence=c.fence where c.device='cpu' and q.state='running' and q.lease_until>clock_timestamp())
          and not exists(select 1 from private.durable_jobs q where q.kind='local_speech' and q.state='running')))
  )
$body$;
revoke all on function private.neural_replacement_allowed(uuid,uuid,uuid) from public,anon,authenticated,service_role;

create function public.submit_neural_replacement(p_workspace uuid,p_previous uuid,p_id uuid,p_route jsonb,
  p_prompt text,p_seed integer,p_consent boolean,p_source text,p_caption_source text)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare actor uuid:=auth.uid(); j private.durable_jobs%rowtype; n private.neural_media%rowtype;
  a private.neural_invocation_attempts%rowtype; existing private.neural_replacement_lineage%rowtype; reply jsonb;
begin
  if actor is null or p_consent is distinct from true or p_previous is null or p_id is null or p_previous=p_id
    or not private.job_actor_allowed(p_workspace,actor) then
    raise exception 'Explicit replacement review required' using errcode='42501'; end if;
  select * into j from private.durable_jobs where id=p_previous for update;
  if not found or (j.workspace_id,j.actor_id,j.kind) is distinct from (p_workspace,actor,'neural_media'::text) then
    raise exception 'Replacement unavailable' using errcode='42501'; end if;
  select * into n from private.neural_media where id=p_previous for update;
  if not found or (n.route,n.prompt,n.seed,n.source->>'token',n.caption_source->>'token') is distinct from
      (p_route,p_prompt,p_seed,p_source,p_caption_source) then
    raise exception 'Exact private replacement review changed' using errcode='42501'; end if;
  select * into existing from private.neural_replacement_lineage where previous_job=p_previous;
  if found then
    if existing.replacement_job<>p_id then raise exception 'Replacement already admitted' using errcode='23505'; end if;
    -- Read the same admission; do not enqueue or send any effect again.
    if not exists(select 1 from private.durable_jobs where id=p_id and workspace_id=p_workspace and actor_id=actor) then
      raise exception 'Replacement history unavailable' using errcode='42501'; end if;
    return public.neural_jobs(p_workspace,'submit',p_id,p_route,p_prompt,p_seed,true,p_source,p_caption_source);
  end if;
  if not pg_try_advisory_xact_lock(hashtextextended(n.route->>'device',3901))
    or not private.neural_replacement_allowed(p_previous,p_workspace,actor) then
    raise exception 'Replacement not eligible' using errcode='42501'; end if;
  if n.route->>'family' in ('speech-caption-srt','speech-caption-vtt','video-understanding')
    and not pg_try_advisory_xact_lock(hashtextextended('cpu',3901)) then
    raise exception 'Delegated CPU unavailable' using errcode='42501'; end if;
  if exists(select 1 from private.durable_jobs where id=p_id) then
    raise exception 'New immutable job required' using errcode='23505'; end if;
  select * into strict a from private.neural_invocation_attempts where job_id=p_previous and state='reconciled';
  reply:=public.neural_jobs(p_workspace,'submit',p_id,p_route,p_prompt,p_seed,true,p_source,p_caption_source);
  if not exists(select 1 from private.durable_jobs where id=p_id and state='queued' and attempt=0 and fence=0) then
    raise exception 'Replacement admission unavailable' using errcode='42501'; end if;
  insert into private.neural_replacement_lineage(previous_job,previous_dispatch,replacement_job,workspace_id,actor_id)
    values(p_previous,a.dispatch_id,p_id,p_workspace,actor);
  return reply;
end
$body$;
revoke all on function public.submit_neural_replacement(uuid,uuid,uuid,jsonb,text,integer,boolean,text,text)
  from public,anon,authenticated,service_role;
grant execute on function public.submit_neural_replacement(uuid,uuid,uuid,jsonb,text,integer,boolean,text,text)
  to authenticated;

create or replace function private.neural_execution_facts(p_job uuid) returns jsonb
language sql security definer set search_path='' as $body$
  with job as (
    select q.*,n.route from private.durable_jobs q join private.neural_media n on n.id=q.id
    where q.id=p_job and q.kind='neural_media'
  ), evidence as (
    select count(*) attempts,
      count(*) filter(where h.released_at is null) primary_holds,
      count(*) filter(where d.invocation_id is not null and d.released_at is null) speech_holds,
      count(*) filter(where r.receipt_id is not null and h.released_at is not null
        and (d.invocation_id is null or d.receipt_id is not null and d.released_at is not null)) confirmed,
      count(*) filter(where r.receipt_id is not null and r.receipt_body::jsonb->>'outcome'='completed') completed,
      count(*) filter(where a.state='settled' or c.state='published') settled,
      count(*) filter(where h.released_at is null or (d.invocation_id is not null and d.released_at is null)) unresolved
    from private.neural_compute_holds h
    left join private.neural_supervisor_releases r on r.dispatch_id=h.dispatch_id
    left join private.neural_delegated_speech_holds d on d.dispatch_id=h.dispatch_id
    left join private.neural_invocation_attempts a on a.dispatch_id=h.dispatch_id
    left join private.neural_media_chunk_attempts c on c.id=h.dispatch_id
    where h.job_id=p_job
  )
  select jsonb_build_object('job_id',j.id,
    'processing_state',case
      when j.cancel_requested_at is not null and j.state in ('queued','running') then 'cancellation_requested'
      when j.state='queued' and not private.compute_free(j.route->>'device',
        encode(sha256(convert_to(j.route::text,'UTF8')),'hex'),1) then 'waiting_for_resources'
      when j.state='queued' then 'queued'
      when j.state='running' and e.unresolved>0 and j.lease_until>statement_timestamp()
        and j.deadline>statement_timestamp() then 'processing'
      when j.state='running' and e.confirmed>0 and e.confirmed=e.attempts then 'process_stopped'
      when j.state='running' then 'admitted'
      else 'finished' end,
    'release_state',case
      when e.unresolved>0 and j.state='running' and j.lease_until>statement_timestamp()
        and j.deadline>statement_timestamp() and j.cancel_requested_at is null then 'pending'
      when e.unresolved>0 then 'uncertain'
      when e.attempts>0 and e.confirmed=e.attempts then 'confirmed'
      when e.attempts=0 and j.state='queued' and j.attempt=0 then 'not_started'
      else 'unavailable' end,
    'publication_state',case when j.state='succeeded' then 'published'
      when j.state='running' and e.completed>e.settled then 'pending'
      when j.state in ('failed','cancelled','reconciliation_required') then 'not_published' else 'not_yet_published' end,
    'settlement_state',case when j.state='succeeded' and e.attempts>0 and e.settled=e.attempts then 'settled'
      when e.completed>e.settled and j.state='running' then 'pending'
      when j.state='reconciliation_required' or e.unresolved>0 and j.state not in ('queued','running') then 'reconciliation_required'
      else 'unavailable' end,
    'replacement_state',case when private.neural_replacement_allowed(j.id,j.workspace_id,j.actor_id) then 'review_required'
      when e.attempts>0 then 'blocked' else 'not_applicable' end,
    'cancel_requested',j.cancel_requested_at is not null,
    'can_cancel',j.state in ('queued','running') and j.cancel_requested_at is null,
    'reconciliation_required',j.state='reconciliation_required' or (e.unresolved>0 and
      (j.state not in ('queued','running') or j.lease_until<=statement_timestamp() or j.deadline<=statement_timestamp())),
    'attempts',e.attempts,'primary_holds',e.primary_holds,'delegated_holds',e.speech_holds,
    'confirmed_attempts',e.confirmed)
  from job j cross join evidence e
$body$;
create or replace function public.neural_release_review(p_dispatch uuid default null)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare result jsonb;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode='42501'; end if;
  select jsonb_build_object('schema','thinkframe.neural-release-review.v1',
    'total',count(*),'items',coalesce(jsonb_agg(item order by opened_at,dispatch_id)
      filter(where position<=40),'[]'::jsonb)) into result
  from (
    select h.opened_at,h.dispatch_id,row_number() over(order by h.opened_at,h.dispatch_id) as position,
      jsonb_build_object('dispatch_id',h.dispatch_id,'job_id',h.job_id,'fence',h.fence,
        'device',h.device,'kind',h.kind,'opened_at',h.opened_at,'released_at',h.released_at,
        'job_state',j.state,'history_erased',j.id is null,
        'attempt',r.binding->'attempt','ordinal',r.binding#>'{allocation,checkpoint,ordinal}',
        'allocation_identity',r.binding#>'{allocation,identity}',
        'primary_receipt_id',r.receipt_id,'primary_outcome',r.receipt_body::jsonb->>'outcome',
        'primary_supervisor_generation',r.receipt_body::jsonb->>'supervisor_generation',
        'speech_invocation_id',s.invocation_id,'speech_released_at',s.released_at,
        'speech_receipt_id',s.receipt_id,'speech_outcome',s.receipt_body::jsonb->>'outcome',
        'speech_supervisor_generation',s.receipt_body::jsonb->>'supervisor_generation',
        'decisions',coalesce((select jsonb_agg(jsonb_build_object('id',d.id,'decision',d.decision,
            'recorded_at',d.recorded_at,'primary_receipt_id',d.primary_receipt_id,
            'speech_receipt_id',d.speech_receipt_id) order by d.recorded_at)
          from private.neural_release_decisions d where d.dispatch_id=h.dispatch_id),'[]'::jsonb)) item
    from private.neural_compute_holds h
    left join private.neural_supervisor_releases r on r.dispatch_id=h.dispatch_id
    left join private.neural_delegated_speech_holds s on s.dispatch_id=h.dispatch_id
    left join private.durable_jobs j on j.id=h.job_id
    where (p_dispatch is not null and h.dispatch_id=p_dispatch)
      or (p_dispatch is null and (h.released_at is null or s.invocation_id is not null and s.released_at is null
        or r.receipt_id is not null and (j.id is null or j.state in ('failed','cancelled','reconciliation_required'))
          and not exists(select 1 from private.neural_release_decisions d
              where d.dispatch_id=h.dispatch_id and d.decision='confirm_release')))
  ) source;
  return result;
end
$body$;

commit;
