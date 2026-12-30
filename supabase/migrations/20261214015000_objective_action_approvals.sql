begin;
-- Reuse the existing artifact approval ledger for the currently registered
-- external effect. An agent can propose output, but cannot request, approve,
-- queue, revoke or dispatch an external effect on its own.
alter table private.artifact_dispatches
  add column objective_id uuid,
  add column objective_created_at timestamptz,
  add column agent_id text check(agent_id ~ '^[a-z][a-z0-9_-]{0,23}$'),
  add column binding_digest text check(binding_digest ~ '^[0-9a-f]{64}$'),
  add column receipt_id uuid,
  add column receipt_digest text check(receipt_digest ~ '^[0-9a-f]{64}$'),
  add column receipt_outcome text check(receipt_outcome in ('applied','not_applied')),
  add column receipt_observed_at timestamptz,
  add constraint artifact_objective_pair check(
    (objective_id is null)=(agent_id is null)
    and (objective_id is null)=(objective_created_at is null)
    and (objective_id is null)=(binding_digest is null)),
  add constraint artifact_receipt_pair check(
    (receipt_id is null)=(receipt_digest is null)
    and (receipt_id is null)=(receipt_outcome is null)
    and (receipt_id is null)=(receipt_observed_at is null)
    and (receipt_id is null or state in ('unknown','accepted')));
create unique index artifact_receipt_once
  on private.artifact_dispatches(host,receipt_id) where receipt_id is not null;
-- An objective/task/host external effect can be attempted only once. Rejection
-- or expiry before the dispatch claim may be reviewed again.
create unique index artifact_objective_effect_once
  on private.artifact_dispatches(workspace_id,author,objective_id,objective_created_at,agent_id,host)
  where objective_id is not null
    and state in ('pending','approved','queued','sending','accepted','unknown');

create function private.delivery_source_text(w uuid,a uuid,o uuid,stamp timestamptz,agent text)
returns text language plpgsql volatile set search_path='' as $$
declare result jsonb; value text;
begin
  select j.result into result
    from private.durable_jobs j
    join private.local_ai_runs r on r.id=j.id
    where j.id=o and j.created_at=stamp and j.workspace_id=w and j.actor_id=a
      and j.kind='local_chat' and j.state='succeeded'
      and r.expires_at>clock_timestamp()
    for share of j,r;
  if not found or not private.job_actor_allowed(w,a) then return null; end if;
  if agent='answer' then
    if jsonb_typeof(result->'text')='string' then return result->>'text'; end if;
    return null;
  end if;
  if jsonb_typeof(result->'steps') is distinct from 'array' then return null; end if;
  select min(s->>'text') into value
    from jsonb_array_elements(result->'steps') s
    where s->>'task_id'=agent and jsonb_typeof(s->'text')='string'
    having count(*)=1;
  return value;
end $$;

-- The binding commits to the registered action version, caller, workspace,
-- objective/task, exact saved artifact version, payload digest, destination
-- and expiry. It is evidence of authority, not a bearer capability.
create function private.delivery_binding(d private.artifact_dispatches)
returns text language sql immutable set search_path='' as $$
  select encode(sha256(convert_to(jsonb_build_array(
    'deliver_artifact_v1',(d).id,(d).workspace_id,(d).author,
    (d).objective_id,extract(epoch from (d).objective_created_at),(d).agent_id,
    (d).artifact,(d).revision,extract(epoch from (d).saved_at),
    (d).digest,(d).host,extract(epoch from (d).expires_at)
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
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor)
     or p_command is null or jsonb_typeof(p_command) is distinct from 'object'
     or op not in ('list','request','review','approve','reject','queue','revoke') then
    raise exception 'Forbidden' using errcode='42501';
  end if;

  select host into destination
    from private.artifact_destinations
    where workspace_id=p_workspace and enabled;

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
    insert into private.artifact_dispatches(
      id,workspace_id,author,artifact,revision,saved_at,digest,host,
      objective_id,objective_created_at,agent_id
    ) values(
      target,p_workspace,actor,v.id,v.revision,v.created_at,
      encode(sha256(convert_to(v.content::text,'UTF8')),'hex'),destination,
      objective,started,agent
    ) returning * into d;
    if objective is not null then
      update private.artifact_dispatches
        set binding_digest=private.delivery_binding(d)
        where id=target
        returning * into d;
    end if;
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
    'body',body,
    'entries',(
      select coalesce(jsonb_agg(
        (to_jsonb(t)-'claim'-'objective_created_at') order by t.created_at desc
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

-- The claim is committed before network I/O. Any lost acknowledgement or
-- ambiguous response is permanently non-retryable without a receiver receipt.
create or replace function private.take_artifact(w uuid,h text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare d private.artifact_dispatches%rowtype; body text; token uuid:=gen_random_uuid();
begin
  if not pg_has_role(session_user,'thinkframe_delivery','member') then
    raise exception 'Forbidden' using errcode='42501';
  end if;
  select * into d
    from private.artifact_dispatches
    where workspace_id=w and host=h and state='queued'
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

-- A separately trusted receiver receipt settles evidence only, not authority
-- to send again. The dedicated adapter verifies the receiver signature before
-- invoking this RPC. Receipt IDs and canonical receipt digests are one-use.
create function private.record_artifact_receipt(
  w uuid,h text,i uuid,dig text,binding text,rid uuid,
  outcome text,observed timestamptz,receipt text
) returns boolean language plpgsql security definer set search_path='' as $$
declare d private.artifact_dispatches%rowtype;
begin
  if not pg_has_role(session_user,'thinkframe_delivery','member') then
    raise exception 'Forbidden' using errcode='42501';
  end if;
  if rid is null or outcome is null or outcome not in ('applied','not_applied')
     or receipt is null or receipt !~ '^[0-9a-f]{64}$'
     or observed is null or not isfinite(observed)
     or observed>clock_timestamp()+interval '1 minute' then
    raise exception 'Invalid receipt' using errcode='22023';
  end if;
  select * into d
    from private.artifact_dispatches
    where workspace_id=w and host=h and id=i
    for update;
  if not found or d.digest is distinct from dig
     or d.binding_digest is distinct from binding
     or d.sent_at is null or observed<d.sent_at then
    raise exception 'Receipt scope mismatch' using errcode='42501';
  end if;
  if d.receipt_id is not null then
    if (d.receipt_id,d.receipt_digest,d.receipt_outcome,d.receipt_observed_at)
       is distinct from (rid,receipt,outcome,observed) then
      raise exception 'Conflicting receipt' using errcode='23505';
    end if;
    return true;
  end if;
  if d.state='sending' and d.sent_at<clock_timestamp()-interval '2 minutes' then
    update private.artifact_dispatches
      set state='unknown',closed_at=clock_timestamp(),claim=null
      where id=i;
  elsif d.state not in ('accepted','unknown') then
    raise exception 'Delivery not ready for reconciliation' using errcode='23505';
  end if;
  update private.artifact_dispatches
    set receipt_id=rid,receipt_digest=receipt,receipt_outcome=outcome,
        receipt_observed_at=observed
    where id=i;
  return true;
end $$;

revoke all on function private.delivery_source_text(uuid,uuid,uuid,timestamptz,text),
  private.delivery_binding(private.artifact_dispatches),
  private.record_artifact_receipt(uuid,text,uuid,text,text,uuid,text,timestamptz,text)
  from public,anon,authenticated,service_role;
grant execute on function private.record_artifact_receipt(
  uuid,text,uuid,text,text,uuid,text,timestamptz,text
) to thinkframe_delivery;
commit;
