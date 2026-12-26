-- Private, account-scoped preferences; no credentials or executable endpoints.
create table private.model_hub_preferences (
  actor_id uuid not null references auth.users(id) on delete cascade,
  provider_id text not null check (provider_id in ('openrouter','gemini','groq','deepseek')),
  model_id text not null check (length(model_id) between 1 and 200 and model_id ~ '^[a-zA-Z0-9._:/-]+$' and strpos(model_id,'://') = 0),
  favorite boolean not null default false,
  viewed_at timestamptz,
  primary key (actor_id, provider_id, model_id)
);
alter table private.model_hub_preferences enable row level security;
revoke all on private.model_hub_preferences from public, anon, authenticated, service_role;

create function private.require_model_hub_preference_actor()
returns uuid language plpgsql stable security definer set search_path = ''
as $$
declare v_actor uuid := auth.uid();
begin
  if v_actor is null or not exists (
    select 1 from auth.users u where u.id = v_actor
      and u.email_confirmed_at is not null and not u.is_anonymous
      and (u.banned_until is null or u.banned_until <= now())
  ) or not exists (
    select 1 from public.workspace_members m where m.user_id = v_actor and m.status = 'active'
  ) then
    raise exception 'Forbidden' using errcode = '42501';
  end if;
  return v_actor;
end;
$$;
revoke all on function private.require_model_hub_preference_actor() from public, anon, authenticated, service_role;

create function private.read_model_hub_preferences_impl()
returns jsonb language plpgsql stable security definer set search_path = ''
as $$
declare v_actor uuid := private.require_model_hub_preference_actor();
begin
  return jsonb_build_object(
    'favorites', coalesce((
      select jsonb_agg(jsonb_build_object('providerId', p.provider_id, 'modelId', p.model_id)
        order by p.provider_id, p.model_id)
      from private.model_hub_preferences p where p.actor_id = v_actor and p.favorite
    ), '[]'::jsonb),
    'recent', coalesce((
      select jsonb_agg(jsonb_build_object('providerId', p.provider_id, 'modelId', p.model_id, 'viewedAt', p.viewed_at)
        order by p.viewed_at desc, p.provider_id, p.model_id)
      from private.model_hub_preferences p where p.actor_id = v_actor and p.viewed_at is not null
    ), '[]'::jsonb)
  );
end;
$$;
revoke all on function private.read_model_hub_preferences_impl() from public, anon, authenticated, service_role;
grant execute on function private.read_model_hub_preferences_impl() to authenticated;

create function private.update_model_hub_preferences_impl(
  p_provider_id text, p_model_id text, p_action text, p_favorite boolean
)
returns jsonb language plpgsql volatile security definer set search_path = ''
as $$
declare
  v_actor uuid := private.require_model_hub_preference_actor();
  v_snapshot jsonb;
begin
  if p_provider_id is null or p_provider_id not in ('openrouter','gemini','groq','deepseek')
    or p_model_id is null or length(p_model_id) not between 1 and 200
    or p_model_id !~ '^[a-zA-Z0-9._:/-]+$' or strpos(p_model_id,'://') <> 0
    or p_action is null or p_action not in ('favorite','view')
    or (p_action = 'favorite' and p_favorite is null)
    or (p_action = 'view' and p_favorite is not null) then
    raise exception 'Invalid preference' using errcode = '22023';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('model-hub-preferences:' || v_actor::text, 0));
  perform private.require_model_hub_preference_actor();
  -- Saving/viewing requires current registry metadata, but removal works even
  -- when a model has disappeared from the registry.
  if p_action = 'view' or p_favorite then
    v_snapshot := private.read_model_hub_snapshot_impl(p_provider_id);
    if v_snapshot is null or jsonb_typeof(v_snapshot->'models') is distinct from 'array'
      or (v_snapshot->>'discoveredAt') is null
      or (v_snapshot->>'discoveredAt')::timestamptz < now() - interval '15 minutes'
      or (v_snapshot->>'discoveredAt')::timestamptz > now()
      or not exists (
        select 1 from jsonb_array_elements(v_snapshot->'models') m
        where m->>'providerId' = p_provider_id and m->>'providerModelId' = p_model_id
      ) then
      raise exception 'Model unavailable' using errcode = '22023';
    end if;
  end if;
  if p_action = 'favorite' and p_favorite then
    if not exists (select 1 from private.model_hub_preferences
      where actor_id = v_actor and provider_id = p_provider_id and model_id = p_model_id and favorite)
      and (select count(*) from private.model_hub_preferences where actor_id = v_actor and favorite) >= 100 then
      raise exception 'Favorite limit reached' using errcode = '22023';
    end if;
    insert into private.model_hub_preferences(actor_id,provider_id,model_id,favorite)
      values(v_actor,p_provider_id,p_model_id,true)
      on conflict(actor_id,provider_id,model_id) do update set favorite = true;
  elsif p_action = 'favorite' then
    update private.model_hub_preferences set favorite = false
      where actor_id = v_actor and provider_id = p_provider_id and model_id = p_model_id;
  else
    insert into private.model_hub_preferences(actor_id,provider_id,model_id,viewed_at)
      values(v_actor,p_provider_id,p_model_id,clock_timestamp())
      on conflict(actor_id,provider_id,model_id) do update set viewed_at = excluded.viewed_at;
    update private.model_hub_preferences p set viewed_at = null where p.actor_id = v_actor and
      (p.provider_id,p.model_id) in (
        select r.provider_id,r.model_id from private.model_hub_preferences r
        where r.actor_id = v_actor and r.viewed_at is not null
        order by r.viewed_at desc,r.provider_id,r.model_id offset 50
      );
  end if;
  delete from private.model_hub_preferences where actor_id = v_actor and not favorite and viewed_at is null;
  return private.read_model_hub_preferences_impl();
end;
$$;
revoke all on function private.update_model_hub_preferences_impl(text,text,text,boolean) from public, anon, authenticated, service_role;
grant execute on function private.update_model_hub_preferences_impl(text,text,text,boolean) to authenticated;

create function public.read_model_hub_preferences()
returns jsonb language sql stable security invoker set search_path = ''
as $$ select private.read_model_hub_preferences_impl(); $$;
revoke all on function public.read_model_hub_preferences() from public, anon, authenticated, service_role;
grant execute on function public.read_model_hub_preferences() to authenticated;

create function public.update_model_hub_preferences(
  p_provider_id text, p_model_id text, p_action text, p_favorite boolean
)
returns jsonb language sql volatile security invoker set search_path = ''
as $$ select private.update_model_hub_preferences_impl(p_provider_id,p_model_id,p_action,p_favorite); $$;
revoke all on function public.update_model_hub_preferences(text,text,text,boolean) from public, anon, authenticated, service_role;
grant execute on function public.update_model_hub_preferences(text,text,text,boolean) to authenticated;
