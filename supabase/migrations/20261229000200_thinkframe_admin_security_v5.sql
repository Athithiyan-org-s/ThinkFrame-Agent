-- ThinkFrame AI Admin v7.0 Security Hardening (bootstrap, AAL2 MFA, final-owner lock, atomic key rotation)

create or replace function public.admin_bootstrap_initial_owner(
  p_user_id uuid,
  p_email text
)
returns jsonb
language plpgsql
security definer
set search_path = public, private, auth, pg_temp
as $$
declare
  v_email text;
  v_updated integer := 0;
begin
  if p_user_id is null or coalesce(trim(p_email), '') = '' then
    raise exception 'Initial owner user_id and email are required' using errcode = '22023';
  end if;

  perform pg_advisory_xact_lock(hashtext('thinkframe_admin_bootstrap'));

  select lower(trim(email)) into v_email
  from auth.users
  where id = p_user_id
    and deleted_at is null;

  if v_email is null or v_email <> lower(trim(p_email)) then
    raise exception 'Target user not found or email mismatch' using errcode = '42501';
  end if;

  update public.admin_bootstrap_state
  set initialized = true,
      owner_user_id = p_user_id,
      owner_email = v_email,
      initialized_at = now()
  where id = true
    and initialized = false;

  get diagnostics v_updated = row_count;
  if v_updated <> 1 then
    raise exception 'Admin bootstrap already completed' using errcode = '42501';
  end if;

  insert into private.admin_role_assignments (user_id, role_key, assigned_by)
  values (p_user_id, 'owner', p_user_id);

  insert into public.audit_events (actor_user_id, event_type, metadata)
  values (
    p_user_id,
    'admin.bootstrap_initial_owner',
    jsonb_build_object('target_type', 'admin_bootstrap_state', 'target_id', 'singleton', 'owner_email', v_email)
  );

  return jsonb_build_object(
    'initialized', true,
    'owner_user_id', p_user_id,
    'owner_email', v_email
  );
end;
$$;

revoke all on function public.admin_bootstrap_initial_owner(uuid, text) from public, anon, authenticated;
grant execute on function public.admin_bootstrap_initial_owner(uuid, text) to service_role;

create or replace function public.require_admin_aal2()
returns uuid
language plpgsql
stable
security definer
set search_path = public, private, auth, pg_temp
as $$
declare
  v_uid uuid;
  v_aal text;
  v_active boolean;
begin
  v_uid := auth.uid();
  if v_uid is null then
    raise exception 'Authentication required' using errcode = '42501';
  end if;

  v_aal := coalesce(nullif(current_setting('request.jwt.claims', true), '')::jsonb ->> 'aal', '');
  if v_aal <> 'aal2' then
    raise exception 'AAL2 MFA verification required' using errcode = '42501';
  end if;

  select exists (
    select 1
    from private.admin_role_assignments a
    where a.user_id = v_uid
      and a.revoked_at is null
      and a.suspended_at is null
  ) into v_active;

  if not coalesce(v_active, false) then
    raise exception 'Active administrative role required' using errcode = '42501';
  end if;

  return v_uid;
end;
$$;

revoke all on function public.require_admin_aal2() from public, anon;
grant execute on function public.require_admin_aal2() to authenticated, service_role;

create or replace function public.admin_has_permission(
  p_permission text,
  p_organization_id uuid default null,
  p_workspace_id uuid default null
)
returns boolean
language plpgsql
stable
security definer
set search_path = public, private, auth, pg_temp
as $$
declare
  v_uid uuid;
begin
  v_uid := public.require_admin_aal2();
  return exists (
    select 1
    from private.admin_role_assignments a
    join private.admin_role_permissions rp on rp.role_key = a.role_key
    where a.user_id = v_uid
      and a.revoked_at is null
      and a.suspended_at is null
      and rp.permission_key = p_permission
      and (
        (a.organization_id is null and a.workspace_id is null)
        or (p_organization_id is not null and a.organization_id = p_organization_id and a.workspace_id is null)
        or (p_workspace_id is not null and a.workspace_id = p_workspace_id)
      )
  );
end;
$$;

revoke all on function public.admin_has_permission(text, uuid, uuid) from public, anon;
grant execute on function public.admin_has_permission(text, uuid, uuid) to authenticated, service_role;

create or replace function private.admin_prevent_final_owner_loss()
returns trigger
language plpgsql
security definer
set search_path = public, private, pg_temp
as $$
declare
  v_remaining integer;
  v_was_active_owner boolean;
  v_still_active_owner boolean;
begin
  v_was_active_owner := (
    old.role_key = 'owner'
    and old.organization_id is null
    and old.workspace_id is null
    and old.revoked_at is null
    and old.suspended_at is null
  );

  if not v_was_active_owner then
    return coalesce(new, old);
  end if;

  if tg_op = 'DELETE' then
    v_still_active_owner := false;
  else
    v_still_active_owner := (
      new.role_key = 'owner'
      and new.organization_id is null
      and new.workspace_id is null
      and new.revoked_at is null
      and new.suspended_at is null
    );
  end if;

  if v_still_active_owner then
    return new;
  end if;

  perform pg_advisory_xact_lock(hashtext('thinkframe_admin_owner_lock'));

  select count(*) into v_remaining
  from private.admin_role_assignments
  where role_key = 'owner'
    and organization_id is null
    and workspace_id is null
    and revoked_at is null
    and suspended_at is null
    and id <> old.id;

  if v_remaining < 1 then
    raise exception 'Cannot remove, demote, or suspend the final global owner' using errcode = '42501';
  end if;

  return coalesce(new, old);
end;
$$;

drop trigger if exists trg_admin_prevent_final_owner_loss on private.admin_role_assignments;
create trigger trg_admin_prevent_final_owner_loss
before update or delete on private.admin_role_assignments
for each row
execute function private.admin_prevent_final_owner_loss();

create or replace function public.admin_rotate_api_key(
  p_existing_key_id uuid,
  p_new_name text,
  p_new_prefix text,
  p_new_hash text,
  p_scopes text[],
  p_expires_at timestamptz default null
)
returns uuid
language plpgsql
security definer
set search_path = public, private, auth, pg_temp
as $$
declare
  v_uid uuid;
  v_old private.admin_api_keys%rowtype;
  v_new_id uuid;
begin
  if not public.admin_has_permission('api_keys.rotate') then
    raise exception 'Permission denied: api_keys.rotate' using errcode = '42501';
  end if;

  v_uid := auth.uid();

  if p_existing_key_id is not null then
    select * into v_old
    from private.admin_api_keys
    where id = p_existing_key_id
      and revoked_at is null
    for update;

    if not found then
      raise exception 'Active API key not found' using errcode = 'P0002';
    end if;

    update private.admin_api_keys
    set revoked_at = now()
    where id = p_existing_key_id;
  end if;

  insert into private.admin_api_keys (
    name, key_prefix, key_hash, scopes, organization_id, workspace_id, created_by, rotated_from_id, expires_at
  )
  values (
    coalesce(nullif(trim(p_new_name), ''), v_old.name, 'admin-key'),
    p_new_prefix,
    p_new_hash,
    coalesce(p_scopes, v_old.scopes, '{}'),
    v_old.organization_id,
    v_old.workspace_id,
    v_uid,
    p_existing_key_id,
    p_expires_at
  )
  returning id into v_new_id;

  insert into public.audit_events (actor_user_id, workspace_id, event_type, metadata)
  values (
    v_uid,
    v_old.workspace_id,
    'admin.api_key_rotated',
    jsonb_build_object('target_type', 'admin_api_keys', 'target_id', v_new_id::text, 'rotated_from_id', p_existing_key_id, 'key_prefix', p_new_prefix)
  );

  return v_new_id;
end;
$$;

revoke all on function public.admin_rotate_api_key(uuid, text, text, text, text[], timestamptz) from public, anon;
grant execute on function public.admin_rotate_api_key(uuid, text, text, text, text[], timestamptz) to authenticated, service_role;
