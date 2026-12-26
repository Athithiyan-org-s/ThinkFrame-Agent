-- Concrete connector visibility and credential lifecycle over existing
-- connections, Vault bindings, synchronization leases and audit/activity rows.
-- No additional authentication service, hosted provider or synchronization queue.
begin;

alter table private.github_profile_connections
  add column credential_revision integer not null default 0 check(credential_revision>=0),
  add column credential_state text not null default 'disconnected'
    check(credential_state in ('disconnected','present','rejected')),
  add column health_observed_at timestamptz check(health_observed_at is null or isfinite(health_observed_at)),
  add column last_success_at timestamptz check(last_success_at is null or isfinite(last_success_at)),
  add column last_outcome text check(last_outcome in ('success','credential_rejected','rate_limited','provider_unavailable','invalid_response','unknown_failure')),
  add column oauth_intent text check(oauth_intent in ('connect','rotate')),
  add column exchange_until timestamptz check(exchange_until is null or isfinite(exchange_until));
-- Start the new credential counter at the retained binding; do not fabricate
-- historical rotations or a new provider observation.
update private.github_profile_connections set
  credential_revision=case when credential_id is null then 0 else 1 end,
  credential_state=case when credential_id is null then 'disconnected' else 'present' end,
  health_observed_at=synced_at,last_success_at=synced_at,
  last_outcome=case when synced_at is not null then 'success' end,
  oauth_intent=case when pending_hash is not null then 'connect' end;
alter table private.github_profile_connections
  add constraint github_credential_state_binding check((credential_id is null)=(credential_state='disconnected')),
  add constraint github_exchange_state_binding check(
    (oauth_intent is null)=(pending_hash is null and exchange_until is null)
    and not(pending_hash is not null and exchange_until is not null));

create or replace function private.github_clear_sync() returns trigger
language plpgsql security invoker set search_path='' as $body$
begin
  if new.credential_id is distinct from old.credential_id then
    new.credential_revision:=old.credential_revision+1;
    new.credential_state:=case when new.credential_id is null then 'disconnected' else 'present' end;
    new.auto_sync:=false; new.due_at:=null; new.lease:=null; new.lease_until:=null; new.failures:=0;
    new.pending_hash:=null; new.pending_until:=null; new.oauth_intent:=null; new.exchange_until:=null;
    if new.credential_id is null then
      new.health_observed_at:=null; new.last_success_at:=null; new.last_outcome:=null;
    end if;
  else new.credential_revision:=old.credential_revision;
  end if;
  return new;
end
$body$;

create function private.github_connection_projection(p_connection private.github_profile_connections)
returns jsonb language sql stable set search_path='' as $body$
  select jsonb_build_object('revision',coalesce(p_connection.revision,0),'login',p_connection.login,
    'public_repos',p_connection.public_repos,'synced_at',p_connection.synced_at,
    'credential_revision',coalesce(p_connection.credential_revision,0),
    'credential_state',coalesce(p_connection.credential_state,'disconnected'),
    'health_observed_at',p_connection.health_observed_at,'last_success_at',p_connection.last_success_at,
    'last_outcome',p_connection.last_outcome,'rotation_pending',coalesce(p_connection.oauth_intent='rotate'
      and coalesce(p_connection.pending_until,p_connection.exchange_until)>clock_timestamp(),false))
$body$;
revoke all on function private.github_connection_projection(private.github_profile_connections)
  from public,anon,authenticated,service_role;

create or replace function private.github_profile(p_workspace uuid,p_actor uuid,p_action text,p_version integer,
  p_state text,p_token text,p_profile jsonb)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare connection private.github_profile_connections%rowtype; secret uuid; retired uuid;
  outcome text; stamp timestamptz:=clock_timestamp();
begin
  if not pg_catalog.pg_has_role(session_user,'thinkframe_github_broker','member')
    or not private.job_actor_allowed(p_workspace,p_actor) then raise exception 'Forbidden' using errcode='42501'; end if;
  if p_action is null or p_action not in ('status','start','reauthorize','consume','credential','connect','sync','failure','disconnect') then
    raise exception 'Unsupported connection operation' using errcode='22023'; end if;
  perform pg_advisory_xact_lock(hashtextextended(p_workspace::text||p_actor::text,31));
  if p_action='start' then
    insert into private.github_profile_connections(workspace_id,actor_id) values(p_workspace,p_actor) on conflict do nothing;
  end if;
  select * into connection from private.github_profile_connections
    where workspace_id=p_workspace and actor_id=p_actor for update;
  if p_action='status' and not found then return private.github_connection_projection(connection); end if;
  if connection.revision is null or (p_action not in ('status','consume') and p_version is distinct from connection.revision) then
    raise exception 'Connection changed' using errcode='P0002'; end if;
  if not private.job_actor_allowed(p_workspace,p_actor) then raise exception 'Forbidden' using errcode='42501'; end if;
  if p_action in ('start','reauthorize') then
    if coalesce(p_state,'') !~ '^[a-f0-9]{64}$' or p_token is not null
      or (p_action='start') is distinct from (connection.credential_id is null) then
      raise exception 'Current credential and explicit authorization required' using errcode='42501'; end if;
    if p_action='start' and p_profile is not null or p_action='reauthorize' and (
      jsonb_typeof(p_profile) is distinct from 'object' or p_profile-array['consent','credential_revision']<>'{}'::jsonb
      or p_profile->'consent' is distinct from 'true'::jsonb
      or (p_profile->>'credential_revision')::integer is distinct from connection.credential_revision) then
      raise exception 'Exact credential rotation consent required' using errcode='42501'; end if;
    update private.github_profile_connections set pending_hash=p_state,pending_until=stamp+interval '5 minutes',
      oauth_intent=case when p_action='reauthorize' then 'rotate' else 'connect' end,exchange_until=null,
      auto_sync=false,due_at=null,lease=null,lease_until=null,revision=revision+1
      where workspace_id=p_workspace and actor_id=p_actor returning * into connection;
  elsif p_action='consume' then
    if connection.pending_hash is distinct from p_state or connection.pending_until<=stamp
      or connection.pending_hash is null or connection.oauth_intent is null or p_token is not null or p_profile is not null then
      raise exception 'One-use OAuth state expired or changed' using errcode='42501'; end if;
    update private.github_profile_connections set pending_hash=null,pending_until=null,
      exchange_until=least(connection.pending_until,stamp+interval '90 seconds'),revision=revision+1
      where workspace_id=p_workspace and actor_id=p_actor returning * into connection;
  elsif p_action='credential' then
    if connection.credential_id is null or connection.credential_state<>'present'
      or connection.oauth_intent is not null and coalesce(connection.pending_until,connection.exchange_until)>stamp
      or p_token is not null or p_state is not null or p_profile is not null then
      raise exception 'Credential reauthorization required' using errcode='42501'; end if;
    return (select jsonb_build_object('token',decrypted_secret,'github_id',connection.github_id,
      'credential_revision',connection.credential_revision) from vault.decrypted_secrets where id=connection.credential_id);
  elsif p_action in ('connect','sync') then
    if jsonb_typeof(p_profile) is distinct from 'object' or p_profile-array['id','login','public_repos']<>'{}'::jsonb
      or not(p_profile ?& array['id','login','public_repos']) or coalesce(p_profile->>'id','') !~ '^[0-9]{1,18}$'
      or jsonb_typeof(p_profile->'id') is distinct from 'number' or (p_profile->>'id')::bigint<1
      or jsonb_typeof(p_profile->'login') is distinct from 'string' or coalesce(p_profile->>'login','') !~ '^[a-zA-Z0-9-]{1,39}$'
      or jsonb_typeof(p_profile->'public_repos') is distinct from 'number'
      or coalesce(p_profile->>'public_repos','') !~ '^[0-9]{1,9}$' then
      raise exception 'Invalid bounded public profile' using errcode='22023'; end if;
    if p_action='connect' then
      if connection.exchange_until is null or connection.exchange_until<=stamp or connection.pending_hash is not null
        or connection.oauth_intent is null or coalesce(p_token,'') !~ '^gho_[A-Za-z0-9]{20,240}$'
        or connection.oauth_intent='connect' and connection.credential_id is not null
        or connection.oauth_intent='rotate' and (connection.credential_id is null or connection.github_id is distinct from (p_profile->>'id')::bigint) then
        raise exception 'Exact OAuth handoff or same-account rotation changed' using errcode='42501'; end if;
      retired:=connection.credential_id; secret:=vault.create_secret(p_token);
    else
      if connection.credential_id is null or connection.credential_state<>'present'
        or connection.github_id is distinct from (p_profile->>'id')::bigint or p_token is not null or p_state is not null then
        raise exception 'Current public-profile credential required' using errcode='42501'; end if;
      secret:=connection.credential_id;
    end if;
    update private.github_profile_connections set credential_id=secret,login=p_profile->>'login',
      github_id=(p_profile->>'id')::bigint,public_repos=(p_profile->>'public_repos')::integer,synced_at=stamp,
      health_observed_at=stamp,last_success_at=stamp,last_outcome='success',failures=0,
      pending_hash=null,pending_until=null,oauth_intent=null,exchange_until=null,
      lease=null,lease_until=null,revision=revision+1
      where workspace_id=p_workspace and actor_id=p_actor returning * into connection;
    if retired is not null then delete from vault.secrets where id=retired; end if;
  elsif p_action='failure' then
    outcome:=p_profile->>'outcome';
    if connection.credential_id is null or jsonb_typeof(p_profile) is distinct from 'object'
      or p_profile-array['outcome','credential_revision']<>'{}'::jsonb
      or (p_profile->>'credential_revision')::integer is distinct from connection.credential_revision
      or outcome is null or outcome not in ('credential_rejected','rate_limited','provider_unavailable','invalid_response','unknown_failure')
      or p_token is not null or p_state is not null then raise exception 'Current failure observation required' using errcode='42501'; end if;
    update private.github_profile_connections set health_observed_at=stamp,last_outcome=outcome,
      credential_state=case when outcome='credential_rejected' then 'rejected' else credential_state end,
      failures=case when outcome='credential_rejected' then 3 else least(3,failures+1) end,
      auto_sync=auto_sync and outcome<>'credential_rejected' and failures<2,
      due_at=case when auto_sync and outcome<>'credential_rejected' and failures<2 then due_at end,
      lease=null,lease_until=null,revision=revision+1
      where workspace_id=p_workspace and actor_id=p_actor returning * into connection;
  elsif p_action='disconnect' then
    retired:=connection.credential_id;
    update private.github_profile_connections set credential_id=null,login=null,github_id=null,public_repos=null,synced_at=null,
      credential_state='disconnected',pending_hash=null,pending_until=null,oauth_intent=null,exchange_until=null,
      auto_sync=false,due_at=null,lease=null,lease_until=null,revision=revision+1
      where workspace_id=p_workspace and actor_id=p_actor returning * into connection;
    if retired is not null then delete from vault.secrets where id=retired; end if;
  end if;
  return private.github_connection_projection(connection);
end
$body$;

create or replace function private.github_schedule(p_workspace uuid,p_actor uuid,p_version integer,p_enabled boolean)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare connection private.github_profile_connections%rowtype;
begin
  if not pg_catalog.pg_has_role(session_user,'thinkframe_github_broker','member')
    or not private.job_actor_allowed(p_workspace,p_actor) then raise exception 'Forbidden' using errcode='42501'; end if;
  if p_enabled is not null then
    update private.github_profile_connections set auto_sync=p_enabled,
      due_at=case when p_enabled then clock_timestamp()+interval '1 hour' end,
      pending_hash=case when p_enabled then null else pending_hash end,
      pending_until=case when p_enabled then null else pending_until end,
      oauth_intent=case when p_enabled then null else oauth_intent end,
      exchange_until=case when p_enabled then null else exchange_until end,
      failures=0,lease=null,lease_until=null,revision=revision+1
      where actor_id=p_actor and workspace_id=p_workspace and revision=p_version
        and (not p_enabled or credential_id is not null and credential_state='present'
          and (oauth_intent is null or coalesce(pending_until,exchange_until)<=clock_timestamp()))
      returning * into connection;
    if not found then raise exception 'Connection changed or reauthorization pending' using errcode='P0002'; end if;
  else
    select * into connection from private.github_profile_connections where actor_id=p_actor and workspace_id=p_workspace;
  end if;
  return jsonb_build_object('auto_sync',coalesce(connection.auto_sync,false),'failures',coalesce(connection.failures,0));
end
$body$;

create or replace function private.claim_github_profile() returns jsonb
language plpgsql security definer set search_path='' as $body$
declare connection private.github_profile_connections%rowtype;
begin
  if not pg_catalog.pg_has_role(session_user,'thinkframe_profile_sync','member') then raise exception 'Forbidden' using errcode='42501'; end if;
  select * into connection from private.github_profile_connections
    where auto_sync and due_at<=clock_timestamp() and credential_id is not null and credential_state='present'
      and oauth_intent is null and (lease_until is null or lease_until<=clock_timestamp())
      and private.job_actor_allowed(workspace_id,actor_id)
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

create function private.finish_github_profile(p_lease uuid,p_revision integer,p_credential_revision integer,p_profile jsonb,p_outcome text)
returns boolean language plpgsql security definer set search_path='' as $body$
declare connection private.github_profile_connections%rowtype; stamp timestamptz:=clock_timestamp();
begin
  if not pg_catalog.pg_has_role(session_user,'thinkframe_profile_sync','member') then raise exception 'Forbidden' using errcode='42501'; end if;
  if p_outcome is null or p_outcome not in ('success','credential_rejected','rate_limited','provider_unavailable','invalid_response','unknown_failure')
    or (p_profile is not null) is distinct from (p_outcome='success') then raise exception 'Invalid synchronization observation' using errcode='22023'; end if;
  if p_profile is not null and (jsonb_typeof(p_profile) is distinct from 'object'
    or p_profile-array['id','login','public_repos']<>'{}'::jsonb or not(p_profile ?& array['id','login','public_repos'])
    or jsonb_typeof(p_profile->'id') is distinct from 'number' or coalesce(p_profile->>'id','') !~ '^[0-9]{1,18}$'
    or jsonb_typeof(p_profile->'login') is distinct from 'string' or coalesce(p_profile->>'login','') !~ '^[a-zA-Z0-9-]{1,39}$'
    or jsonb_typeof(p_profile->'public_repos') is distinct from 'number' or coalesce(p_profile->>'public_repos','') !~ '^[0-9]{1,9}$') then
    raise exception 'Invalid bounded public profile' using errcode='22023'; end if;
  update private.github_profile_connections set login=coalesce(p_profile->>'login',login),
    public_repos=coalesce((p_profile->>'public_repos')::integer,public_repos),
    synced_at=case when p_profile is not null then stamp else synced_at end,
    health_observed_at=stamp,last_success_at=case when p_profile is not null then stamp else last_success_at end,
    last_outcome=p_outcome,credential_state=case when p_outcome='credential_rejected' then 'rejected' else credential_state end,
    failures=case when p_profile is not null then 0 when p_outcome='credential_rejected' then 3 else least(3,failures+1) end,
    auto_sync=(p_outcome<>'credential_rejected' and (p_profile is not null or failures<2)),
    due_at=case when p_outcome<>'credential_rejected' and (p_profile is not null or failures<2) then due_at end,
    lease=null,lease_until=null,revision=revision+1
    where auto_sync and revision=p_revision and credential_revision=p_credential_revision and credential_state='present'
      and lease=p_lease and lease_until>stamp and private.job_actor_allowed(workspace_id,actor_id)
      and (p_profile is null or github_id=(p_profile->>'id')::bigint)
    returning * into connection;
  return found;
end
$body$;
-- Existing deployed read-only consumers still settle against the exact lease
-- and connection revision. New consumers additionally hand back the key fence.
create or replace function private.finish_github_profile(p_lease uuid,p_revision integer,p_profile jsonb)
returns boolean language plpgsql security definer set search_path='' as $body$
declare credential_revision integer;
begin
  if not pg_catalog.pg_has_role(session_user,'thinkframe_profile_sync','member') then raise exception 'Forbidden' using errcode='42501'; end if;
  select c.credential_revision into credential_revision from private.github_profile_connections c
    where c.lease=p_lease and c.revision=p_revision;
  if not found then return false; end if;
  return private.finish_github_profile(p_lease,p_revision,credential_revision,p_profile,
    case when p_profile is null then 'unknown_failure' else 'success' end);
end
$body$;
revoke all on function private.finish_github_profile(uuid,integer,integer,jsonb,text) from public,anon,authenticated,service_role;
grant execute on function private.finish_github_profile(uuid,integer,integer,jsonb,text) to thinkframe_profile_sync;

alter table private.researcher_identity
  add column health_observed_at timestamptz check(health_observed_at is null or isfinite(health_observed_at)),
  add column last_success_at timestamptz check(last_success_at is null or isfinite(last_success_at)),
  add column last_outcome text check(last_outcome in ('success','provider_unavailable','invalid_response','rate_limited'));
create function private.observe_orcid_public_works(p_workspace uuid,p_actor uuid,p_revision integer,p_outcome text)
returns boolean language plpgsql security definer set search_path='' as $body$
begin
  if not pg_catalog.pg_has_role(session_user,'thinkframe_orcid_broker','member')
    or not private.job_actor_allowed(p_workspace,p_actor) then raise exception 'Forbidden' using errcode='42501'; end if;
  if p_outcome is null or p_outcome not in ('success','provider_unavailable','invalid_response','rate_limited') then
    raise exception 'Invalid public-works observation' using errcode='22023'; end if;
  update private.researcher_identity set health_observed_at=clock_timestamp(),
    last_success_at=case when p_outcome='success' then clock_timestamp() else last_success_at end,last_outcome=p_outcome
    where workspace_id=p_workspace and actor_id=p_actor and revision=p_revision and researcher is not null;
  return found;
end
$body$;
revoke all on function private.observe_orcid_public_works(uuid,uuid,integer,text) from public,anon,authenticated,service_role;
grant execute on function private.observe_orcid_public_works(uuid,uuid,integer,text) to thinkframe_orcid_broker;

create function private.reset_orcid_observation() returns trigger
language plpgsql set search_path='' as $body$
begin
  if new.researcher is distinct from old.researcher then
    new.health_observed_at:=null; new.last_success_at:=null; new.last_outcome:=null;
  end if;
  return new;
end
$body$;
create trigger reset_orcid_observation before update on private.researcher_identity
  for each row execute function private.reset_orcid_observation();
revoke all on function private.reset_orcid_observation() from public,anon,authenticated,service_role;

-- Existing audit rows retain safe lifecycle/lease observations. Credentials,
-- state values, public profile bodies, DOI selections and prompt data are never
-- copied into this journal. Reads are scoped again in the public projection.
create function private.audit_connector_change() returns trigger
language plpgsql security definer set search_path='' as $body$
declare before jsonb:=case when tg_op='INSERT' then '{}'::jsonb else to_jsonb(old) end;
  after jsonb:=to_jsonb(new); connector text; actor uuid; workspace uuid; event text;
  revision integer; credential_revision integer; metadata jsonb;
begin
  workspace:=(after->>'workspace_id')::uuid; revision:=(after->>'revision')::integer;
  if tg_table_name='github_profile_connections' then
    connector:='github'; actor:=(after->>'actor_id')::uuid; credential_revision:=(after->>'credential_revision')::integer;
    metadata:=jsonb_build_object('connection_revision',revision,'credential_revision',credential_revision,
      'credential_state',after->>'credential_state','auto_sync',after->'auto_sync','execution_authorized',false);
    if after->>'credential_id' is distinct from before->>'credential_id' then
      event:=case when after->>'credential_id' is null then 'disconnected'
        when before->>'credential_id' is null then 'connected' else 'credential_rotated' end;
    elsif after->>'pending_hash' is not null and after->>'pending_hash' is distinct from before->>'pending_hash' then
      event:=case when after->>'oauth_intent'='rotate' then 'reauthorization_started' else 'authorization_started' end;
    elsif after->>'exchange_until' is not null and after->>'exchange_until' is distinct from before->>'exchange_until' then
      event:='authorization_consumed';
    elsif after->>'health_observed_at' is not null and after->>'health_observed_at' is distinct from before->>'health_observed_at' then
      event:=case when after->>'last_outcome'='success' then 'sync_succeeded' else 'sync_failed' end;
      metadata:=metadata||jsonb_build_object('outcome',after->>'last_outcome','lease_id',before->>'lease',
        'evidence_source','server_profile_observation');
    elsif after->>'lease' is not null and after->>'lease' is distinct from before->>'lease' then
      event:='sync_claimed'; metadata:=metadata||jsonb_build_object('lease_id',after->>'lease');
    elsif after->'auto_sync' is distinct from before->'auto_sync' and tg_op='UPDATE' then
      event:=case when after->'auto_sync'='true'::jsonb then 'sync_enabled' else 'sync_disabled' end;
    elsif after->>'due_at' is not null and (after->>'due_at')::timestamptz<(before->>'due_at')::timestamptz then
      event:='signed_push_wakeup';
    end if;
  elsif tg_table_name='researcher_identity' then
    connector:='orcid'; actor:=(after->>'actor_id')::uuid;
    metadata:=jsonb_build_object('connection_revision',revision,'token_retained',false,'execution_authorized',false);
    if after->>'health_observed_at' is not null and after->>'health_observed_at' is distinct from before->>'health_observed_at' then
      event:=case when after->>'last_outcome'='success' then 'works_read_succeeded' else 'works_read_failed' end;
      metadata:=metadata||jsonb_build_object('outcome',after->>'last_outcome','evidence_source','server_public_works_observation');
    elsif after->>'pending_hash' is not null and after->>'pending_hash' is distinct from before->>'pending_hash' then
      event:='authorization_started';
    end if;
    -- Existing ORCID connect/disconnect audit events already cover identity
    -- transitions; preserve them without adding duplicate transition entries.
  elsif tg_table_name='ai_gemini_owner_connections' then
    connector:='gemini'; actor:=(after->>'user_id')::uuid;
    metadata:=jsonb_build_object('connection_revision',revision,'execution_authorized',false,
      'credential_verification_authorizes_inference',false);
    if after->>'credential_id' is distinct from before->>'credential_id' then
      event:=case when after->>'credential_id' is null then 'disconnected'
        when before->>'credential_id' is null then 'credential_saved' else 'credential_replaced' end;
    elsif after->>'verification_last_outcome' is not null
      and (after->>'verification_last_outcome',after->>'verification_response_digest')
        is distinct from (before->>'verification_last_outcome',before->>'verification_response_digest') then
      event:='credential_verification_observed';
      metadata:=metadata||jsonb_build_object('outcome',after->>'verification_last_outcome','evidence_source','models_list_verification');
    end if;
  end if;
  if event is not null then
    insert into public.audit_events(actor_user_id,workspace_id,event_type,metadata)
      values(actor,workspace,'integration.'||connector||'.'||event,metadata);
  end if;
  return new;
end
$body$;
revoke all on function private.audit_connector_change() from public,anon,authenticated,service_role;
create trigger audit_github_connector after insert or update on private.github_profile_connections
  for each row execute function private.audit_connector_change();
create trigger audit_orcid_connector after insert or update on private.researcher_identity
  for each row execute function private.audit_connector_change();
create trigger audit_gemini_connector after insert or update on private.ai_gemini_owner_connections
  for each row execute function private.audit_connector_change();

create index connector_actor_history on public.audit_events(workspace_id,actor_user_id,created_at desc,id)
  where event_type like 'integration.%';

create function private.connector_health_projection(p_outcome text,p_observed timestamptz,p_success timestamptz,
  p_source text,p_window integer)
returns jsonb language sql stable set search_path='' as $body$
  select jsonb_build_object('status',case when p_source='caller_activity_journal' then 'unverified_report'
      when p_observed is null then 'unobserved' when p_outcome in ('success','verified') then 'observed_success'
      when p_outcome='credential_rejected' then 'credential_rejected' when p_outcome='rate_limited' then 'rate_limited'
      when p_outcome in ('review_credential','review_cost') then 'review_required' else 'unavailable' end,
    'observed_at',p_observed,'last_success_at',p_success,'last_outcome',p_outcome,'evidence_source',p_source,
    'freshness_window_seconds',p_window,'observation_within_window',coalesce(p_observed between
      statement_timestamp()-make_interval(secs=>p_window) and statement_timestamp(),false))
$body$;
revoke all on function private.connector_health_projection(text,timestamptz,timestamptz,text,integer)
  from public,anon,authenticated,service_role;

create function public.read_connector_registry(p_workspace uuid,p_connector text default null,p_offset integer default 0)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare actor uuid:=auth.uid(); stamp timestamptz:=statement_timestamp();
  github private.github_profile_connections%rowtype; orcid private.researcher_identity%rowtype;
  gemini private.ai_gemini_owner_connections%rowtype; account public.ai_free_accounts%rowtype;
  health public.ai_provider_account_health%rowtype; activity private.local_tool_activity%rowtype;
  entries jsonb:='[]'::jsonb; history jsonb; retained jsonb; connection jsonb; observed jsonb;
  synchronization jsonb; policies jsonb; models jsonb; credential_present boolean; state text; outcome text; connector text;
  history_count integer;
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor) or p_offset is null or p_offset not between 0 and 30000
    or p_connector is not null and p_connector not in ('github','orcid','crossref','datacite','gemini') then
    raise exception 'Invalid connector scope' using errcode='42501'; end if;
  select * into github from private.github_profile_connections where workspace_id=p_workspace and actor_id=actor;
  select * into orcid from private.researcher_identity where workspace_id=p_workspace and actor_id=actor;
  select * into gemini from private.ai_gemini_owner_connections where workspace_id=p_workspace and user_id=actor;
  for connector in select unnest(array['github','orcid','crossref','datacite','gemini']) loop
    if p_connector is not null and p_connector<>connector then continue; end if;
    synchronization:=jsonb_build_object('supported',false,'enabled',false,'credential_revision',null,
      'next_due_at',null,'lease_until',null,'failures',0);
    policies:=jsonb_build_object('strict_free_required',connector='gemini',
      'context_transfer_consent_required',connector='gemini','execution_authorized',false,
      'new_exact_authorization_required',true,'models_with_current_route_evidence','[]'::jsonb);
    if connector='github' then
      credential_present:=github.credential_id is not null and exists(select 1 from vault.secrets where id=github.credential_id);
      state:=case when github.credential_id is not null and (not credential_present or github.credential_state='rejected') then 'reauthorization_required'
        when credential_present then 'connected' when github.pending_until>stamp then 'pending_authorization' else 'disconnected' end;
      connection:=jsonb_build_object('state',state,'revision',coalesce(github.revision,0),
        'credential_revision',coalesce(github.credential_revision,0),'identity_label',github.login,
        'credential_stored',credential_present,'credential_kind','oauth_token','granted_scopes','[]'::jsonb,
        'rotation_pending',coalesce(github.oauth_intent='rotate' and coalesce(github.pending_until,github.exchange_until)>stamp,false),
        'verification_expires_at',null,'verification_outcome',null);
      observed:=private.connector_health_projection(github.last_outcome,github.health_observed_at,github.last_success_at,
        'server_profile_observation',300);
      synchronization:=jsonb_build_object('supported',true,'enabled',coalesce(github.auto_sync,false),
        'credential_revision',coalesce(github.credential_revision,0),'next_due_at',github.due_at,
        'lease_until',github.lease_until,'failures',coalesce(github.failures,0));
    elsif connector='orcid' then
      connection:=jsonb_build_object('state',case when orcid.researcher is not null then 'connected'
          when orcid.pending_until>stamp then 'pending_authorization' else 'disconnected' end,
        'revision',coalesce(orcid.revision,0),'credential_revision',null,'identity_label',orcid.researcher,
        'credential_stored',false,'credential_kind','none',
        'granted_scopes',case when orcid.researcher is not null then '["/authenticate"]'::jsonb else '[]'::jsonb end,
        'rotation_pending',false,'verification_expires_at',null,'verification_outcome',null);
      observed:=private.connector_health_projection(orcid.last_outcome,orcid.health_observed_at,orcid.last_success_at,
        'server_public_works_observation',300);
    elsif connector='gemini' then
      select * into account from public.ai_free_accounts where id=gemini.account_id and provider_id='gemini';
      credential_present:=gemini.credential_id is not null and exists(select 1 from private.ai_provider_vault_bindings b
        join vault.secrets s on s.id=b.vault_secret_id where b.id=gemini.credential_id and b.account_id=gemini.account_id and b.revoked_at is null);
      state:='disconnected';
      if credential_present then
        state:='pending_verification';
        if account.credential_id=gemini.credential_id and account.credential_verified_at is not null then
          state:=case when account.credential_expires_at>stamp and account.credential_verified_at between stamp-interval '24 hours' and stamp
            then 'credential_verified' else 'verification_expired' end;
        end if;
      end if;
      connection:=jsonb_build_object('state',state,'revision',coalesce(gemini.revision,0),
        'credential_revision',case when gemini.revision is not null then gemini.revision end,'identity_label',gemini.model_id,
        'credential_stored',credential_present,'credential_kind','api_key','granted_scopes','[]'::jsonb,
        'rotation_pending',false,'verification_expires_at',case when state='credential_verified' then account.credential_expires_at end,
        'verification_outcome',gemini.verification_last_outcome);
      select * into health from public.ai_provider_account_health where account_id=gemini.account_id
        and credential_id=gemini.credential_id and provider_id='gemini';
      outcome:=case when health.review_reason is not null then 'review_'||health.review_reason
        when health.rate_limit_unknown or health.rate_limit_until>stamp then 'rate_limited'
        when health.last_successful then 'success' when health.account_id is not null then 'provider_unavailable' end;
      observed:=private.connector_health_projection(outcome,health.observed_at,
        case when health.last_successful then health.observed_at end,'provider_health_ledger',30);
      -- Reuse the existing authoritative route-evidence reader. Returned model
      -- evidence neither transfers context nor reserves quota or authorizes a call.
      select coalesce(jsonb_agg(m->>'model_id'),'[]'::jsonb) into models from jsonb_array_elements(private.route_models(p_workspace)) m;
      policies:=policies||jsonb_build_object('models_with_current_route_evidence',models,
        'credential_verification_authorizes_inference',false,
        'workspace_feature_allowed',private.workspace_feature_allowed(p_workspace,'gemini_inference'));
    else
      connection:=jsonb_build_object('state','public_lookup','revision',0,'credential_revision',null,'identity_label',null,
        'credential_stored',false,'credential_kind','none','granted_scopes','[]'::jsonb,'rotation_pending',false,
        'verification_expires_at',null,'verification_outcome',null);
      select * into activity from private.local_tool_activity where workspace_id=p_workspace and actor_id=actor
        and tool=case connector when 'crossref' then 'crossref_work' else 'datacite_record' end
        order by created_at desc,id desc limit 1;
      observed:=private.connector_health_projection(activity.state,activity.created_at,null,
        case when activity.id is null then 'none' else 'caller_activity_journal' end,300);
    end if;
    entries:=entries||jsonb_build_array(jsonb_build_object('id',connector,'connection',connection,'health',observed,
      'synchronization',synchronization,'policy',policies,'execution_authorized',false));
  end loop;
  with audit_records as (
    select e.id,split_part(e.event_type,'.',2) as connector_id,split_part(e.event_type,'.',3) as event,e.created_at,
      coalesce(e.metadata->>'evidence_source','server_connection_audit') as evidence_source,
      coalesce(e.metadata->'connection_revision',e.metadata->'revision') as connection_revision,
      e.metadata->'credential_revision' as credential_revision,e.metadata->>'outcome' as outcome,
      e.metadata->>'lease_id' as lease_id,null::text as agent,false as execution_authorized
    from public.audit_events e where e.workspace_id=p_workspace and e.actor_user_id=actor and e.event_type like 'integration.%'
      and split_part(e.event_type,'.',2) in ('github','orcid','gemini')
      and (p_connector is null or split_part(e.event_type,'.',2)=p_connector)
    order by e.created_at desc,e.id desc limit p_offset+51
  ), records as (
    select * from audit_records
    union all
    select t.id,case t.tool when 'github_public' then 'github' when 'crossref_work' then 'crossref' else 'datacite' end,
      'agent_lookup_'||t.state,t.created_at,'caller_activity_journal',null::jsonb,null::jsonb,t.state,null::text,t.agent,false
    from private.local_tool_activity t where t.workspace_id=p_workspace and t.actor_id=actor
      and t.tool in ('github_public','crossref_work','datacite_record')
  ), selected as (
    select * from records where p_connector is null or connector_id=p_connector
      order by created_at desc,id desc,evidence_source limit 51 offset p_offset
  ) select coalesce(jsonb_agg(to_jsonb(s) order by s.created_at desc,s.id desc,s.evidence_source),'[]'::jsonb) into retained from selected s;
  history_count:=jsonb_array_length(retained);
  select coalesce(jsonb_agg(value order by position),'[]'::jsonb) into history
    from jsonb_array_elements(retained) with ordinality r(value,position) where position<=50;
  return jsonb_build_object('schema','thinkframe.connectors.v1','workspace_id',p_workspace,'actor_id',actor,
    'observed_at',stamp,'entries',entries,'history',history,'history_complete',history_count<=50,
    'history_retention','server_audit_and_bounded_caller_journal','remote_probe_performed',false,'execution_authorized',false);
end
$body$;
revoke all on function public.read_connector_registry(uuid,text,integer) from public,anon,authenticated,service_role;
grant execute on function public.read_connector_registry(uuid,text,integer) to authenticated;

commit;
