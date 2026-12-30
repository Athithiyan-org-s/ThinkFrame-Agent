begin;
-- Enrich only currently eligible routes. Use the same private released-answer
-- projection as Chat, never held answers or unconfirmed provider token counts.
create function private.route_observations_impl(p_workspace uuid,p_source uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); candidates jsonb;
begin
  candidates:=private.gemini_routes_impl(p_workspace,p_source);
  return (select coalesce(jsonb_agg(candidate||jsonb_build_object(
      'binding',encode(sha256(convert_to(jsonb_build_array(c.account_id,c.credential_id,c.revision,
        candidate->>'model_id',extract(epoch from g.authorized_at),extract(epoch from g.expires_at))::text,'UTF8')),'hex'),
      'samples',sample.n,'median_ms',sample.elapsed,'median_first_ms',sample.first_text,
      'remaining_requests',a.quota_limit-a.quota_used)),'[]'::jsonb)
    from jsonb_array_elements(candidates) candidate
    join private.gemini_chat_runs src on src.id=p_source
    join private.ai_gemini_owner_connections c on c.account_id=src.account_id and c.credential_id=src.credential_id
      and c.user_id=actor and c.workspace_id=p_workspace
    join public.ai_free_accounts a on a.id=c.account_id and a.credential_id=c.credential_id
    left join private.gemini_model_grants g on g.account_id=c.account_id and g.credential_id=c.credential_id
      and g.model_id=candidate->>'model_id' and g.connection_revision=c.revision
      and g.user_id=actor and g.workspace_id=p_workspace and g.model_id<>c.model_id
    cross join lateral (
      select count(*) as n,percentile_disc(0.5) within group(order by recent.stream_ms) as elapsed,
        percentile_disc(0.5) within group(order by recent.first_delta_ms) as first_text from (
          select r.first_delta_ms,r.stream_ms from private.durable_jobs j join private.gemini_chat_runs r using(id)
          where j.workspace_id=p_workspace and j.actor_id=actor and j.kind='gemini_chat' and j.state='succeeded'
            and j.created_at>=now()-interval '24 hours' and r.expires_at>now()
            and r.account_id=c.account_id and r.credential_id=c.credential_id and r.model_id=candidate->>'model_id'
            and r.stream_ms is not null and r.first_delta_ms is not null
            and private.gemini_chat_projection(j,r)->>'answer_state'='available'
          order by j.created_at desc,j.id limit 24
        ) recent
    ) sample
    where c.model_id=candidate->>'model_id' or g.expires_at>clock_timestamp());
end $$;
create function public.route_observations(p_workspace uuid,p_source uuid)
returns jsonb language sql security invoker set search_path='' as $$
  select private.route_observations_impl(p_workspace,p_source)
$$;

create function private.submit_observed_route_impl(p_workspace uuid,p_source uuid,p_id uuid,p_model text,
    p_consent boolean,p_prompt text,p_maximum integer,p_binding text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid();
begin
  if actor is null or p_consent is distinct from true or not private.job_actor_allowed(p_workspace,actor) then
    raise exception 'Forbidden' using errcode='42501';
  end if;
  perform 1 from private.ai_gemini_owner_connections c join private.gemini_chat_runs r
    on c.account_id=r.account_id and c.credential_id=r.credential_id and r.id=p_source
    where c.workspace_id=p_workspace and c.user_id=actor for share of c;
  if not found then raise exception 'Unavailable' using errcode='42501'; end if;
  perform 1 from private.gemini_model_grants g where g.workspace_id=p_workspace and g.user_id=actor
    and g.model_id=p_model for share;
  if not exists(select from jsonb_array_elements(private.route_observations_impl(p_workspace,p_source)) item
      where item->>'model_id'=p_model and item->>'binding'=p_binding) then
    raise exception 'Grant changed' using errcode='23505';
  end if;
  return private.gemini_reroute_impl(p_workspace,p_source,p_id,p_model,p_consent,p_prompt,p_maximum);
end $$;
create function public.submit_observed_route(p_workspace uuid,p_source uuid,p_id uuid,p_model text,
    p_consent boolean,p_prompt text,p_maximum integer,p_binding text)
returns jsonb language sql security invoker set search_path='' as $$
  select private.submit_observed_route_impl(p_workspace,p_source,p_id,p_model,p_consent,p_prompt,p_maximum,p_binding)
$$;
revoke all on function private.route_observations_impl(uuid,uuid),public.route_observations(uuid,uuid),
  private.submit_observed_route_impl(uuid,uuid,uuid,text,boolean,text,integer,text),
  public.submit_observed_route(uuid,uuid,uuid,text,boolean,text,integer,text) from public,anon,authenticated,service_role;
grant execute on function private.route_observations_impl(uuid,uuid),public.route_observations(uuid,uuid),
  private.submit_observed_route_impl(uuid,uuid,uuid,text,boolean,text,integer,text),
  public.submit_observed_route(uuid,uuid,uuid,text,boolean,text,integer,text) to authenticated;
commit;
