-- Extend the existing service-only observation horizon. Historical migrations
-- and source privacy remain unchanged. Retained reservations are not actual
-- hardware utilization, provider usage, settlement authority or refunds.
begin;

create index local_prompt_unsettled_root on private.local_prompt_reservations(root_id,run_id)
  where dispatch_state in ('reserved','dispatched','uncertain');

create or replace function public.worker_graph_observation() returns jsonb
language plpgsql security definer set search_path='' as $body$
declare prior text:=current_setting('request.jwt.claims',true); stamp timestamptz:=clock_timestamp();
  target record; view jsonb; node jsonb; nodes jsonb; observations jsonb:='[]'::jsonb;
  pass jsonb; sampled integer:=0; unavailable integer:=0; sampled_unsettled integer:=0; sampled_older integer:=0;
  local_holds bigint; hosted_holds bigint; media_holds bigint;
begin
  if auth.role() is distinct from 'service_role' then raise exception 'Forbidden' using errcode='42501'; end if;
  -- Totals and the selected identities come from one statement snapshot. Older
  -- bound graphs remain eligible while any actual durable hold/attempt remains;
  -- a retained root budget alone is not an outstanding process or provider call.
  with scope as materialized (
    select r.root_id,j.workspace_id,j.actor_id,j.created_at,
      j.created_at<=stamp-interval '24 hours' as older,
      (r.graph_media_history_uncertain or j.state in ('queued','running','reconciliation_required')
        or exists(select 1 from private.route_legs l join private.durable_jobs child on child.id=l.id
          where l.root_id=r.root_id and child.state in ('queued','running','reconciliation_required'))
        or exists(select 1 from private.route_legs l join private.gemini_chat_runs g on g.objective_root_id=l.id
          join private.durable_jobs child on child.id=g.id
          where l.root_id=r.root_id and child.state in ('queued','running','reconciliation_required'))
        or exists(select 1 from private.tool_workflow_runs w join private.durable_jobs controller on controller.id=w.id
          where controller.workspace_id=j.workspace_id and controller.actor_id=j.actor_id
            and controller.state in ('queued','running','reconciliation_required')
            and case when w.plan->0->>'tool'='graph_advance'
              then (w.plan->0->>'input')::jsonb->>'root'=r.root_id::text else false end)
        or exists(select 1 from private.local_prompt_reservations p where p.root_id=r.root_id
          and p.dispatch_state in ('reserved','dispatched','uncertain'))
        or exists(select 1 from private.route_legs l join private.local_prompt_reservations p on p.run_id=l.id
          where l.root_id=r.root_id and p.dispatch_state in ('reserved','dispatched','uncertain'))
        or exists(select 1 from private.route_legs l join public.ai_free_quota_reservations q on q.request_id=l.id
          where l.root_id=r.root_id and q.execution_state in ('reserved','claimed','ambiguous'))
        or exists(select 1 from private.route_legs l join private.gemini_chat_runs g on g.objective_root_id=l.id
          join public.ai_free_quota_reservations q on q.request_id=g.id
          where l.root_id=r.root_id and q.execution_state in ('reserved','claimed','ambiguous'))
        or exists(select 1 from private.route_legs l join private.objective_dispatches d on d.root=l.id
          join public.ai_free_quota_reservations q on q.request_id=d.child
          where l.root_id=r.root_id and q.execution_state in ('reserved','claimed','ambiguous'))
        or exists(select 1 from jsonb_array_elements(r.graph_authorizations) grant_row
          join public.ai_free_quota_reservations q on q.request_id::text=grant_row->>'request_id'
            and q.graph_admission_grant_digest=grant_row->>'grant_digest'
          where grant_row->>'action'='gemini' and q.workspace_id=j.workspace_id and q.user_id=j.actor_id
            and q.execution_state in ('reserved','claimed','ambiguous'))
        or exists(select 1 from private.route_legs l where l.root_id=r.root_id
          and l.media_reservation_state in ('reserved','unresolved'))) as unsettled
    from private.route_roots r join private.durable_jobs j on j.id=r.root_id
    where r.graph_plan is not null and j.created_at<=stamp
  ), candidates as materialized (
    select * from scope where not older or unsettled
  ), selected as (
    select * from candidates order by unsettled desc,
      case when unsettled then created_at end asc,
      case when not unsettled then created_at end desc,root_id limit 16
  ) select jsonb_build_object(
      'roots_total',(select count(*) from candidates),
      'recent_roots',(select count(*) from candidates where not older),
      'older_unsettled',(select count(*) from candidates where older),
      'unsettled_total',(select count(*) from candidates where unsettled),
      'targets',coalesce((select jsonb_agg(to_jsonb(s) order by s.unsettled desc,
        case when s.unsettled then s.created_at end asc,case when not s.unsettled then s.created_at end desc,s.root_id)
        from selected s),'[]'::jsonb)) into pass;

  for target in select * from jsonb_to_recordset(pass->'targets') as t(
    root_id uuid,workspace_id uuid,actor_id uuid,created_at timestamptz,older boolean,unsettled boolean) loop
    sampled:=sampled+1;
    sampled_unsettled:=sampled_unsettled+case when target.unsettled then 1 else 0 end;
    sampled_older:=sampled_older+case when target.older then 1 else 0 end;
    perform set_config('request.jwt.claims',jsonb_build_object('role','authenticated','sub',target.actor_id)::text,true);
    begin
      view:=public.review_route_graph(target.workspace_id,target.root_id,false,null);
      if view->>'state' is distinct from 'bound' or jsonb_typeof(view->'nodes') is distinct from 'array'
        or jsonb_array_length(view->'nodes')>15 then
        unavailable:=unavailable+1;
      else
        nodes:='[]'::jsonb;
        for node in select value from jsonb_array_elements(view->'nodes') loop
          nodes:=nodes||jsonb_build_array(jsonb_build_object(
            'state',node->>'state','execution_state',node->>'execution_state',
            'auto_authorization_state',coalesce(node->>'auto_authorization_state','none'),
            'auto_authorized',coalesce((node->>'auto_authorized')::boolean,false),
            'ready',coalesce((node->>'ready')::boolean,false),
            'authorization_required',coalesce((node->>'authorization_required')::boolean,false),
            'pending_dependencies',coalesce(jsonb_array_length(node->'pending_dependencies'),0)>0,
            'uncertain_dependencies',coalesce(jsonb_array_length(node->'uncertain_dependencies'),0)>0,
            'resource_wait',node->>'resource_wait_reason' is not null,
            'entitlement_blocked',node->>'entitlement_blocked_reason' is not null,
            'uncertain_execution',node->>'blocked_reason' in
              ('UNCERTAIN_EXECUTION_REQUIRES_RECONCILIATION','MEDIA_ROOT_RECONCILIATION_REQUIRED'),
            'dependencies_pending',node->>'blocked_reason'='DEPENDENCIES_PENDING'));
        end loop;
        select count(*) into local_holds from private.local_prompt_reservations p
          where p.dispatch_state in ('reserved','dispatched','uncertain') and (p.root_id=target.root_id or exists(
            select 1 from private.route_legs l where l.root_id=target.root_id and l.id=p.run_id));
        select count(*) into hosted_holds from public.ai_free_quota_reservations q
          where q.execution_state in ('reserved','claimed','ambiguous') and (exists(
            select 1 from private.route_legs l left join private.gemini_chat_runs g on g.objective_root_id=l.id
              where l.root_id=target.root_id and (q.request_id=l.id or q.request_id=g.id))
            or exists(select 1 from private.route_legs l join private.objective_dispatches d on d.root=l.id
              where l.root_id=target.root_id and q.request_id=d.child)
            or exists(select 1 from private.route_roots r,lateral jsonb_array_elements(r.graph_authorizations) grant_row
              where r.root_id=target.root_id and grant_row->>'action'='gemini'
                and q.request_id::text=grant_row->>'request_id' and q.graph_admission_grant_digest=grant_row->>'grant_digest'
                and q.workspace_id=target.workspace_id and q.user_id=target.actor_id));
        select count(*) into media_holds from private.route_legs l
          where l.root_id=target.root_id and l.media_reservation_state in ('reserved','unresolved');
        observations:=observations||jsonb_build_array(jsonb_build_object(
          'outcome',coalesce(view->>'objective_state','blocked'),'nodes',nodes,
          'media_history_uncertain',(select r.graph_media_history_uncertain from private.route_roots r where r.root_id=target.root_id),
          'local_unsettled',local_holds,'gemini_unsettled',hosted_holds,'media_unsettled',media_holds,
          'proposals_pending',(select count(*) from private.route_roots r,lateral jsonb_array_elements(r.graph_proposals) p
            where r.root_id=target.root_id and p->>'previous_graph_digest'=r.graph_digest
              and (p->>'expires_at')::timestamptz>stamp and p->>'payload_erased_at' is null)));
      end if;
    exception when others then
      -- Expired, deleted or membership-inaccessible projections stay counted
      -- in candidate coverage. Their absence cannot establish settlement.
      unavailable:=unavailable+1;
    end;
    perform set_config('request.jwt.claims',coalesce(prior,''),true);
  end loop;
  perform set_config('request.jwt.claims',coalesce(prior,''),true);
  return jsonb_build_object('schema','thinkframe.operator-graph-observation.v2','window_hours',24,
    'roots_total',pass->'roots_total','recent_roots',pass->'recent_roots','older_unsettled',pass->'older_unsettled',
    'unsettled_total',pass->'unsettled_total','sampled',sampled,'sampled_unsettled',sampled_unsettled,
    'sampled_older',sampled_older,'unavailable',unavailable,'truncated',(pass->>'roots_total')::bigint>sampled,
    'observations',observations);
exception when query_canceled or assert_failure then
  perform set_config('request.jwt.claims',coalesce(prior,''),true);
  raise;
when others then
  perform set_config('request.jwt.claims',coalesce(prior,''),true);
  raise;
end
$body$;
revoke all on function public.worker_graph_observation() from public,anon,authenticated,service_role;
grant execute on function public.worker_graph_observation() to service_role;

commit;
