-- Read-only metadata projection for confirmed, active workspace members.
-- Keep the operator publication and original service-only snapshot readers unchanged.
create function private.read_model_hub_snapshot_impl(p_provider_id text)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_actor uuid := auth.uid();
begin
  if v_actor is null or not exists (
    select 1 from auth.users u
    where u.id = v_actor and u.email_confirmed_at is not null
      and not u.is_anonymous and (u.banned_until is null or u.banned_until <= now())
  ) or not exists (
    select 1 from public.workspace_members m
    where m.user_id = v_actor and m.status = 'active'
  ) then
    raise exception 'Forbidden' using errcode = '42501';
  end if;
  if p_provider_id = 'openrouter' then
    return public.read_ai_catalog_snapshot();
  elsif p_provider_id in ('gemini', 'groq', 'deepseek') then
    return public.read_ai_direct_catalog_snapshot(p_provider_id);
  end if;
  raise exception 'Invalid provider' using errcode = '22023';
end;
$$;
revoke all on function private.read_model_hub_snapshot_impl(text)
  from public, anon, authenticated, service_role;
grant execute on function private.read_model_hub_snapshot_impl(text) to authenticated;

create function public.read_model_hub_snapshot(p_provider_id text)
returns jsonb language sql stable security invoker set search_path = ''
as $$
  select private.read_model_hub_snapshot_impl(p_provider_id)
$$;
revoke all on function public.read_model_hub_snapshot(text)
  from public, anon, authenticated, service_role;
grant execute on function public.read_model_hub_snapshot(text) to authenticated;
