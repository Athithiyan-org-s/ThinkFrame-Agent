begin;
-- Administrative pauses never confer access. Existing workspace, ownership,
-- expiry, review and revision checks remain in the underlying operations.
create function private.require_scope_admission(actor uuid, workspace uuid, feature text)
returns void language plpgsql security definer set search_path='' as $$
begin
  if private.workload_admitted(actor,workspace,feature) is not true then
    raise exception 'Platform policy paused this operation' using errcode='42501';
  end if;
end
$$;
revoke all on function private.require_scope_admission(uuid,uuid,text) from public,anon,authenticated,service_role;

create function private.apply_scope_admission()
returns trigger language plpgsql security definer set search_path='' as $$
begin
  case tg_table_name
    when 'template_events' then
      if new.action in ('publish','restore','share_users','share_group','install','upgrade') then
        perform private.require_scope_admission(new.actor_id,new.workspace_id,
          case when new.action in ('install','upgrade') then 'marketplace_install_enabled'
               else 'marketplace_publish_enabled' end);
      end if;
    when 'knowledge_share_approvals' then
      perform private.require_scope_admission(new.requester_id,new.workspace_id,'knowledge_sharing_enabled');
      perform private.require_scope_admission(new.reviewer_id,new.workspace_id,'knowledge_sharing_enabled');
    when 'artifact_dispatches' then
      perform private.require_scope_admission(new.author,new.workspace_id,'artifact_delivery_enabled');
      perform private.require_scope_admission(new.reviewer,new.workspace_id,'artifact_delivery_enabled');
    when 'github_profile_connections' then
      perform private.require_scope_admission(new.actor_id,new.workspace_id,'github_profile_enabled');
  end case;
  return new;
end
$$;
revoke all on function private.apply_scope_admission() from public,anon,authenticated,service_role;
create trigger platform_marketplace_policy before insert on private.template_events
  for each row execute function private.apply_scope_admission();
create trigger platform_share_policy before update of state on private.knowledge_share_approvals
  for each row when (new.state is distinct from old.state and new.state in ('approved','executed'))
  execute function private.apply_scope_admission();
create trigger platform_delivery_policy before update of state on private.artifact_dispatches
  for each row when (new.state is distinct from old.state and new.state in ('approved','queued','sending'))
  execute function private.apply_scope_admission();
create trigger platform_github_schedule before update of auto_sync on private.github_profile_connections
  for each row when (new.auto_sync and not old.auto_sync) execute function private.apply_scope_admission();

alter function private.github_profile(uuid,uuid,text,integer,text,text,jsonb) rename to github_profile_scoped;
revoke all on function private.github_profile_scoped(uuid,uuid,text,integer,text,text,jsonb)
  from public,anon,authenticated,service_role,thinkframe_github_broker;
create function private.github_profile(p_workspace uuid,p_actor uuid,p_action text,p_version integer,
  p_state text,p_token text,p_profile jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
begin
  if p_action in ('start','reauthorize','consume','credential','connect','sync') then
    perform private.require_scope_admission(p_actor,p_workspace,'github_profile_enabled');
  end if;
  return private.github_profile_scoped(p_workspace,p_actor,p_action,p_version,p_state,p_token,p_profile);
end
$$;
revoke all on function private.github_profile(uuid,uuid,text,integer,text,text,jsonb)
  from public,anon,authenticated,service_role;
grant execute on function private.github_profile(uuid,uuid,text,integer,text,text,jsonb) to thinkframe_github_broker;

-- Skip paused tenants before leasing so one workspace cannot starve another.
create or replace function private.claim_github_profile() returns jsonb
language plpgsql security definer set search_path='' as $body$
declare connection private.github_profile_connections%rowtype;
begin
  if not pg_catalog.pg_has_role(session_user,'thinkframe_profile_sync','member') then raise exception 'Forbidden' using errcode='42501'; end if;
  select * into connection from private.github_profile_connections
    where auto_sync and due_at<=clock_timestamp() and credential_id is not null and credential_state='present'
      and oauth_intent is null and (lease_until is null or lease_until<=clock_timestamp())
      and private.job_actor_allowed(workspace_id,actor_id)
      and private.workload_admitted(actor_id,workspace_id,'github_profile_enabled')
      and exists(select 1 from vault.secrets where id=credential_id)
    order by due_at,workspace_id,actor_id limit 1 for update skip locked;
  if not found then return null; end if;
  update private.github_profile_connections set lease=gen_random_uuid(),lease_until=clock_timestamp()+interval '45 seconds',
    due_at=clock_timestamp()+interval '1 hour' where actor_id=connection.actor_id and workspace_id=connection.workspace_id returning * into connection;
  return (select jsonb_build_object('lease',connection.lease,'id',connection.github_id,'revision',connection.revision,
    'credential_revision',connection.credential_revision,'token',decrypted_secret)
    from vault.decrypted_secrets where id=connection.credential_id);
end
$body$;
create or replace function private.take_artifact(w uuid,h text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare d private.artifact_dispatches%rowtype; body text; token uuid:=gen_random_uuid();
begin
  if not pg_has_role(session_user,'thinkframe_delivery','member') then
    raise exception 'Forbidden' using errcode='42501';
  end if;
  select * into d
    from private.artifact_dispatches
    where workspace_id=w and host=h and state='queued' and external_action is null
      and expires_at>clock_timestamp()+interval '15 seconds'
      and private.workload_admitted(author,workspace_id,'artifact_delivery_enabled')
      and private.workload_admitted(reviewer,workspace_id,'artifact_delivery_enabled')
    order by queued_at limit 1
    for update skip locked;
  if not found then return null; end if;

  -- Serialize the final decision against membership removal, source deletion
  -- and destination changes. A model-generated result is never authority.
  perform 1 from public.workspace_members
    where workspace_id=w and user_id in (d.author,d.reviewer)
    order by user_id for share;
  body:=private.dispatch_body(d);
  if body is null or d.expires_at<=clock_timestamp()+interval '15 seconds'
     or not private.job_actor_allowed(w,d.author)
     or not private.dispatch_admin(w,d.reviewer) or d.author=d.reviewer then
    update private.artifact_dispatches
      set state='revoked',closed_at=clock_timestamp()
      where id=d.id;
    return null;
  end if;
  update private.artifact_dispatches
    set state='sending',claim=token,sent_at=clock_timestamp()
    where id=d.id;
  return jsonb_build_object(
    'id',d.id,'claim',token,'body',body,'digest',d.digest,
    'host',d.host,'workspace',w,'binding_digest',d.binding_digest
  );
end $$;

create or replace function private.take_external_action(w uuid,h text,effect text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare d private.artifact_dispatches%rowtype; body text; token uuid:=gen_random_uuid();
begin
  if not pg_has_role(session_user,'thinkframe_delivery','member')
     or effect is null or effect not in ('create_work_item_v1','publish_review_notice_v1') then
    raise exception 'Forbidden' using errcode='42501';
  end if;
  select * into d
    from private.artifact_dispatches
    where workspace_id=w and host=h and state='queued' and external_action=effect
      and expires_at>clock_timestamp()+interval '15 seconds'
      and private.workload_admitted(author,workspace_id,'artifact_delivery_enabled')
      and private.workload_admitted(reviewer,workspace_id,'artifact_delivery_enabled')
    order by queued_at limit 1
    for update skip locked;
  if not found then return null; end if;

  -- Serialize the final decision against membership removal, source deletion
  -- and destination changes. A model-generated result is never authority.
  perform 1 from public.workspace_members
    where workspace_id=w and user_id in (d.author,d.reviewer)
    order by user_id for share;
  body:=private.dispatch_body(d);
  if body is null or d.expires_at<=clock_timestamp()+interval '15 seconds'
     or not private.job_actor_allowed(w,d.author)
     or not private.dispatch_admin(w,d.reviewer) or d.author=d.reviewer then
    update private.artifact_dispatches
      set state='revoked',closed_at=clock_timestamp()
      where id=d.id;
    return null;
  end if;
  update private.artifact_dispatches
    set state='sending',claim=token,sent_at=clock_timestamp()
    where id=d.id;
  return jsonb_build_object(
    'id',d.id,'claim',token,'body',body,'digest',d.digest,
    'host',d.host,'workspace',w,'binding_digest',d.binding_digest,'external_action',d.external_action
  );
end $$;


commit;
