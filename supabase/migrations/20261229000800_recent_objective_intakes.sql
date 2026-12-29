begin;
-- A private index for reconnecting. Fetching content still requires the full
-- objective read path, including current evidence and release decisions.
create function public.recent_objective_intakes(p_workspace uuid) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare
  actor uuid := auth.uid();
  entries jsonb;
begin
  if actor is null or p_workspace is null or private.job_actor_allowed(p_workspace,actor) is not true then
    raise exception 'Objective scope unavailable' using errcode='42501';
  end if;
  select coalesce(jsonb_agg(to_jsonb(item) order by item.created_at desc,item.id desc),'[]'::jsonb)
  into entries from (
    select i.id,i.version,i.created_at,i.expires_at,i.cancelled_at is not null as cancelled
    from private.objective_intakes i
    where i.workspace_id=p_workspace and i.actor_id=actor and i.erased_at is null
      and i.expires_at>statement_timestamp()
    order by i.created_at desc,i.id desc limit 32
  ) item;
  return jsonb_build_object('workspace_id',p_workspace,'actor_id',actor,'items',entries);
end
$body$;
revoke all on function public.recent_objective_intakes(uuid) from public,anon,authenticated,service_role;
grant execute on function public.recent_objective_intakes(uuid) to authenticated;
notify pgrst,'reload schema';
commit;
