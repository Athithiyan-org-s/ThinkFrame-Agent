-- Bounded operator observations, not controller admission or a user tool.
-- The response contains counts and enum/boolean facts only, never identities,
-- prompts, node definitions, source excerpts, artifact paths or credentials.
begin;

create function public.worker_graph_observation() returns jsonb
language plpgsql security definer set search_path='' as $body$
declare prior text:=current_setting('request.jwt.claims',true); stamp timestamptz:=clock_timestamp();
  target record; view jsonb; node jsonb; nodes jsonb; observations jsonb:='[]'::jsonb;
  total bigint; sampled integer:=0; unavailable integer:=0; local_holds bigint; hosted_holds bigint; media_holds bigint;
begin
  if auth.role() is distinct from 'service_role' then raise exception 'Forbidden' using errcode='42501'; end if;
  select count(*) into total from private.route_roots r join private.durable_jobs j on j.id=r.root_id
    where r.graph_plan is not null and j.created_at>stamp-interval '24 hours' and j.created_at<=stamp;
  for target in select r.root_id,r.graph_media_history_uncertain,j.workspace_id,j.actor_id
    from private.route_roots r join private.durable_jobs j on j.id=r.root_id
    where r.graph_plan is not null and j.created_at>stamp-interval '24 hours' and j.created_at<=stamp
    order by j.created_at desc,r.root_id limit 16 loop
    sampled:=sampled+1;
    perform set_config('request.jwt.claims',jsonb_build_object('role','authenticated','sub',target.actor_id)::text,true);
    begin
      view:=public.review_route_graph(target.workspace_id,target.root_id,false,null);
      if view->>'state' is distinct from 'bound' or jsonb_typeof(view->'nodes') is distinct from 'array'
        or jsonb_array_length(view->'nodes')>15 then
        unavailable:=unavailable+1;
        continue;
      end if;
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
        where p.root_id=target.root_id and p.dispatch_state in ('reserved','dispatched','uncertain');
      select count(*) into hosted_holds from public.ai_free_quota_reservations q
        where q.execution_state in ('reserved','claimed','ambiguous') and exists(
          select 1 from private.route_legs l left join private.gemini_chat_runs g on g.objective_root_id=l.id
            where l.root_id=target.root_id and (q.request_id=l.id or q.request_id=g.id));
      select count(*) into media_holds from private.route_legs l
        where l.root_id=target.root_id and l.media_reservation_state in ('reserved','unresolved');
      observations:=observations||jsonb_build_array(jsonb_build_object(
        'outcome',coalesce(view->>'objective_state','blocked'),'nodes',nodes,
        'media_history_uncertain',(select r.graph_media_history_uncertain from private.route_roots r where r.root_id=target.root_id),
        'local_unsettled',local_holds,'gemini_unsettled',hosted_holds,'media_unsettled',media_holds,
        'proposals_pending',(select count(*) from private.route_roots r,lateral jsonb_array_elements(r.graph_proposals) p
          where r.root_id=target.root_id and p->>'previous_graph_digest'=r.graph_digest
            and (p->>'expires_at')::timestamptz>stamp and p->>'payload_erased_at' is null)));
    exception when others then
      -- One inaccessible/expired objective is unavailable evidence, not a
      -- fabricated empty objective. Its error and identifiers are not returned.
      unavailable:=unavailable+1;
    end;
  end loop;
  perform set_config('request.jwt.claims',coalesce(prior,''),true);
  return jsonb_build_object('schema','thinkframe.operator-graph-observation.v1','window_hours',24,
    'roots_total',total,'sampled',sampled,'unavailable',unavailable,'truncated',total>sampled,
    'observations',observations);
exception when others then
  perform set_config('request.jwt.claims',coalesce(prior,''),true);
  raise;
end
$body$;
revoke all on function public.worker_graph_observation() from public,anon,authenticated,service_role;
grant execute on function public.worker_graph_observation() to service_role;

commit;
