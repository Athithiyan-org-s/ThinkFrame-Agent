begin;
-- Only compare released samples on the same credential, at the same output
-- ceiling and from prompts within a factor of two by encoded length.
create function private.comparable_routes_impl(p_workspace uuid,p_source uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); choices jsonb;
begin
  choices:=private.route_observations_impl(p_workspace,p_source);
  return (select coalesce(jsonb_agg(candidate||jsonb_build_object(
        'samples',s.n,'median_ms',s.elapsed,'median_first_ms',s.first_text,
        'median_tokens',s.tokens,'length_stops',s.clipped)),'[]'::jsonb)
    from jsonb_array_elements(choices) candidate
    join private.gemini_chat_runs source on source.id=p_source
    cross join lateral (
      select count(*) as n,
        percentile_disc(0.5) within group(order by sample.stream_ms) elapsed,
        percentile_disc(0.5) within group(order by sample.first_delta_ms) first_text,
        percentile_disc(0.5) within group(order by (sample.released#>>'{usage,total_tokens}')::bigint) tokens,
        count(*) filter(where sample.finish_reason='length') clipped
      from (
        select r.stream_ms,r.first_delta_ms,r.finish_reason,private.gemini_chat_projection(j,r) released
        from private.durable_jobs j join private.gemini_chat_runs r using(id)
        where j.workspace_id=p_workspace and j.actor_id=actor and j.kind='gemini_chat' and j.state='succeeded'
          and j.created_at>=now()-interval '24 hours' and r.expires_at>now()
          and r.account_id=source.account_id and r.credential_id=source.credential_id
          and r.model_id=candidate->>'model_id' and r.max_output=source.max_output
          and octet_length(r.prompt)*2>=octet_length(source.prompt)
          and octet_length(r.prompt)<=2*octet_length(source.prompt)
          and r.first_delta_ms is not null and r.stream_ms is not null and r.finish_reason in ('stop','length')
          and private.gemini_chat_projection(j,r)->>'answer_state'='available'
        order by j.created_at desc,j.id limit 24
      ) sample
    ) s);
end $$;
create function public.comparable_routes(p_workspace uuid,p_source uuid)
returns jsonb language sql security invoker set search_path='' as $$
  select private.comparable_routes_impl(p_workspace,p_source)
$$;
revoke all on function private.comparable_routes_impl(uuid,uuid),public.comparable_routes(uuid,uuid)
  from public,anon,authenticated,service_role;
grant execute on function private.comparable_routes_impl(uuid,uuid),public.comparable_routes(uuid,uuid) to authenticated;
commit;
