begin;
-- AAI-06: explicitly registered fixed-path actions. Nothing is enabled by
-- this migration. Existing delivery IDs, constraints and receipt history stay.
create table private.external_action_destinations (
  workspace_id uuid not null references public.workspaces on delete cascade,
  host text not null check(length(host)<=253 and host ~ '^[a-z0-9][a-z0-9.-]*\.[a-z]{2,63}$'),
  action text not null check(action in ('create_work_item_v1','publish_review_notice_v1')),
  revision uuid not null default gen_random_uuid(),
  enabled boolean not null default false,
  expires_at timestamptz not null check(isfinite(expires_at)),
  primary key(workspace_id,host,action)
);
alter table private.external_action_destinations enable row level security;
alter table private.external_action_destinations force row level security;
revoke all on private.external_action_destinations from public,anon,authenticated,service_role,thinkframe_delivery;

create function private.rotate_external_action_revision() returns trigger
language plpgsql set search_path='' as $$
begin
  -- Even disable/re-enable or expiry extension invalidates old approvals.
  new.revision:=gen_random_uuid();
  return new;
end $$;
create trigger rotate_external_action_revision before update on private.external_action_destinations
for each row execute function private.rotate_external_action_revision();

alter table private.artifact_dispatches
  add column external_action text check(external_action in ('create_work_item_v1','publish_review_notice_v1')),
  add column action_config uuid,
  add constraint artifact_action_scope check(
    (external_action is null)=(action_config is null)
    and (external_action is null or (objective_id is not null and binding_digest is not null)));

create function private.external_action_available(w uuid,h text,effect text,revision_id uuid)
returns boolean language plpgsql volatile set search_path='' as $$
begin
  perform 1 from private.external_action_destinations a
    where a.workspace_id=w and a.host=h and a.action=effect and a.revision=revision_id
      and a.enabled and a.expires_at>clock_timestamp() for share;
  return found;
end $$;

create or replace function private.delivery_binding(d private.artifact_dispatches)
returns text language sql immutable set search_path='' as $$
  select encode(sha256(convert_to((jsonb_build_array(
    case when (d).external_action is null then 'deliver_artifact_v1' else (d).external_action end,(d).id,(d).workspace_id,(d).author,
    (d).objective_id,extract(epoch from (d).objective_created_at),(d).agent_id,
    (d).artifact,(d).revision,extract(epoch from (d).saved_at),
    (d).digest,(d).host,extract(epoch from (d).expires_at)
  ) || case when (d).external_action is null then '[]'::jsonb
            else jsonb_build_array((d).action_config) end
  )::text,'UTF8')),'hex')
$$;

create or replace function private.dispatch_body(d private.artifact_dispatches)
returns text language sql volatile set search_path='' as $$
  select v.content::text
    from private.workspace_library_versions v
    join private.artifact_destinations t using(workspace_id)
    where v.workspace_id=d.workspace_id and v.actor_id=d.author and v.kind='artifact'
      and v.id=d.artifact and v.revision=d.revision and v.created_at=d.saved_at
      and t.enabled and t.host=d.host and private.job_actor_allowed(d.workspace_id,d.author)
      and encode(sha256(convert_to(v.content::text,'UTF8')),'hex')=d.digest
      and (d.external_action is null or private.external_action_available(d.workspace_id,d.host,d.external_action,d.action_config))
      and (
        d.objective_id is null
        or (
          private.delivery_source_text(d.workspace_id,d.author,d.objective_id,
            d.objective_created_at,d.agent_id)=v.content->>'text'
          and d.binding_digest=private.delivery_binding(d)
        )
      )
    for share of v,t
$$;

create or replace function private.artifact_delivery_impl(p_workspace uuid,p_command jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  actor uuid:=auth.uid();
  admin boolean:=private.dispatch_admin(p_workspace,actor);
  op text:=p_command->>'action';
  target uuid:=(p_command->>'id')::uuid;
  d private.artifact_dispatches%rowtype;
  destination text;
  body text;
  v private.workspace_library_versions%rowtype;
  objective uuid:=(p_command->>'objective_id')::uuid;
  agent text:=p_command->>'agent_id';
  started timestamptz;
  effect text:=p_command->>'external_action';
  configuration uuid;
  available_actions jsonb;
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor)
     or p_command is null or jsonb_typeof(p_command) is distinct from 'object'
     or op not in ('list','request','review','approve','reject','queue','revoke') then
    raise exception 'Forbidden' using errcode='42501';
  end if;

  select host into destination
    from private.artifact_destinations
    where workspace_id=p_workspace and enabled;

  select coalesce(jsonb_agg(a.action order by a.action),'[]'::jsonb) into available_actions
    from private.external_action_destinations a
    where a.workspace_id=p_workspace and a.host=destination and a.enabled and a.expires_at>clock_timestamp();

  update private.artifact_dispatches set state='expired',closed_at=clock_timestamp()
    where workspace_id=p_workspace and state in ('pending','approved','queued')
      and expires_at<=clock_timestamp();
  -- An abandoned send is uncertain, not retryable. A later signed receiver
  -- receipt may reconcile it, but no new claim is issued.
  update private.artifact_dispatches set state='unknown',closed_at=clock_timestamp(),claim=null
    where workspace_id=p_workspace and state='sending'
      and sent_at<clock_timestamp()-interval '2 minutes';

  if op='request' then
    perform pg_advisory_xact_lock(hashtextextended(p_workspace::text,863));
    if target is null or (objective is null)<>(agent is null)
       or (effect is not null and (objective is null or effect not in ('create_work_item_v1','publish_review_notice_v1')))
       or (agent is not null and agent !~ '^[a-z][a-z0-9_-]{0,23}$') then
      raise exception 'Invalid objective binding' using errcode='22023';
    end if;
    select * into v
      from private.workspace_library_versions
      where workspace_id=p_workspace and actor_id=actor
        and id=(p_command->>'artifact')::uuid
        and revision=(p_command->>'revision')::integer
        and kind='artifact'
      for share;
    if not found or destination is null or destination is distinct from p_command->>'host'
       or p_command->'consent' is distinct from 'true'::jsonb
       or v.content is distinct from p_command->'content'
       or jsonb_typeof(v.content->'text') is distinct from 'string'
       or v.content-'text'-'studio'<>'{}'::jsonb
       or (select count(*) from private.artifact_dispatches
           where workspace_id=p_workspace
             and created_at>clock_timestamp()-interval '1 day')>=50 then
      raise exception 'Unavailable' using errcode='42501';
    end if;
    if effect is not null then
      select a.revision into configuration from private.external_action_destinations a
        where a.workspace_id=p_workspace and a.host=destination and a.action=effect
          and a.enabled and a.expires_at>clock_timestamp()+interval '20 minutes' for share;
      if not found or jsonb_typeof(v.content->'studio') is distinct from 'string'
         or length(btrim(v.content->>'text'))=0 or octet_length(v.content::text)>32000 then
        raise exception 'External action unavailable' using errcode='42501';
      end if;
    end if;
    if objective is not null then
      select j.created_at into started
        from private.durable_jobs j
        where j.id=objective and j.workspace_id=p_workspace and j.actor_id=actor
          and j.kind='local_chat' and j.state='succeeded'
        for share;
      if not found
         or private.delivery_source_text(p_workspace,actor,objective,started,agent)
              is distinct from v.content->>'text' then
        raise exception 'Released objective output required' using errcode='42501';
      end if;
    end if;
    -- Compute the immutable binding before inserting, so the original paired
    -- objective/binding CHECK is satisfied in the same statement.
    d.id:=target; d.workspace_id:=p_workspace; d.author:=actor;
    d.artifact:=v.id; d.revision:=v.revision; d.saved_at:=v.created_at;
    d.digest:=encode(sha256(convert_to(v.content::text,'UTF8')),'hex');
    d.host:=destination; d.objective_id:=objective; d.objective_created_at:=started;
    d.agent_id:=agent; d.external_action:=effect; d.action_config:=configuration;
    d.expires_at:=clock_timestamp()+interval '20 minutes';
    if objective is not null then d.binding_digest:=private.delivery_binding(d); end if;
    insert into private.artifact_dispatches(
      id,workspace_id,author,artifact,revision,saved_at,digest,host,
      objective_id,objective_created_at,agent_id,external_action,action_config,expires_at,binding_digest
    ) values(
      d.id,d.workspace_id,d.author,d.artifact,d.revision,d.saved_at,d.digest,d.host,
      d.objective_id,d.objective_created_at,d.agent_id,d.external_action,d.action_config,d.expires_at,d.binding_digest
    ) returning * into d;
  elsif op='list' then
    target:=null;
  else
    if target is null then
      raise exception 'Approval unavailable' using errcode='22023';
    end if;
    select * into d
      from private.artifact_dispatches
      where workspace_id=p_workspace and id=target
      for update;
    if not found or (actor<>d.author and not admin) then
      raise exception 'Forbidden' using errcode='42501';
    end if;
    if op='review' then
      if d.state in ('pending','approved','queued') then
        body:=private.dispatch_body(d);
      end if;
    elsif p_command->>'digest' is distinct from d.digest
       or p_command->>'host' is distinct from d.host
       or p_command->>'external_action' is distinct from d.external_action
       or p_command->>'binding_digest' is distinct from d.binding_digest
       or p_command->'consent' is distinct from 'true'::jsonb then
      raise exception 'Consent required' using errcode='42501';
    elsif op='revoke' and d.state in ('pending','approved','queued') then
      update private.artifact_dispatches
        set state='revoked',closed_at=clock_timestamp()
        where id=target;
    elsif op in ('approve','reject') and d.state='pending'
       and admin and actor<>d.author
       and (op='reject' or private.dispatch_body(d) is not null) then
      update private.artifact_dispatches
        set reviewer=actor,decided_at=clock_timestamp(),
            state=case when op='approve' then 'approved' else 'rejected' end
        where id=target;
    elsif op='queue' and d.state='approved'
       and actor=d.author and private.dispatch_admin(p_workspace,d.reviewer)
       and private.dispatch_body(d) is not null then
      update private.artifact_dispatches
        set state='queued',queued_at=clock_timestamp()
        where id=target;
    else
      raise exception 'Approval changed' using errcode='23505';
    end if;
  end if;

  return jsonb_build_object(
    'workspace_id',p_workspace,'actor_id',actor,'admin',admin,'destination',destination,
    'body',body,'enabled_actions',available_actions,
    'entries',(
      select coalesce(jsonb_agg(
        (to_jsonb(t)-'claim'-'objective_created_at'-'action_config') order by t.created_at desc
      ),'[]')
      from (
        select * from private.artifact_dispatches
        where workspace_id=p_workspace and (admin or author=actor)
          and (target is null or id=target)
        order by created_at desc limit 50
      ) t
    )
  );
end $$;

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

create function private.take_external_action(w uuid,h text,effect text)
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


revoke all on function private.rotate_external_action_revision(),
  private.external_action_available(uuid,text,text,uuid),
  private.take_external_action(uuid,text,text) from public,anon,authenticated,service_role;
grant execute on function private.take_external_action(uuid,text,text) to thinkframe_delivery;
commit;
