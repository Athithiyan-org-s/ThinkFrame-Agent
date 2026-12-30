begin;
-- No destinations are provisioned by this migration. A destination is
-- workspace-specific and must separately match the worker's pinned origin.
create role thinkframe_delivery nologin noinherit nosuperuser nocreatedb nocreaterole noreplication nobypassrls;
grant usage on schema private to thinkframe_delivery;
create table private.artifact_destinations(
  workspace_id uuid primary key references public.workspaces on delete cascade,
  host text not null check(length(host)<=253 and host ~ '^[a-z0-9][a-z0-9.-]*\.[a-z]{2,63}$'),
  enabled boolean not null default false
);
create table private.artifact_dispatches(
  id uuid primary key,
  workspace_id uuid not null references public.workspaces on delete cascade,
  author uuid not null,
  reviewer uuid check(reviewer<>author),
  artifact uuid not null,
  revision integer not null,
  saved_at timestamptz not null,
  digest text not null,
  host text not null,
  state text not null default 'pending' check(state in
    ('pending','approved','rejected','revoked','queued','sending','accepted','unknown','expired')),
  created_at timestamptz not null default clock_timestamp(),
  expires_at timestamptz not null default clock_timestamp()+interval '20 minutes',
  decided_at timestamptz,
  queued_at timestamptz,
  sent_at timestamptz,
  closed_at timestamptz,
  claim uuid
);
create index artifact_dispatch_queue on private.artifact_dispatches(workspace_id,created_at desc);
create unique index single_artifact_dispatch on private.artifact_dispatches(workspace_id,author,artifact,revision,saved_at,host)
  where state in ('pending','approved','queued','sending','accepted','unknown');
alter table private.artifact_destinations enable row level security;
alter table private.artifact_destinations force row level security;
alter table private.artifact_dispatches enable row level security;
alter table private.artifact_dispatches force row level security;
revoke all on private.artifact_destinations,private.artifact_dispatches from public,anon,authenticated,service_role;

create function private.dispatch_admin(w uuid,u uuid) returns boolean language sql stable set search_path='' as $$
  select exists(select from public.workspace_members where workspace_id=w and user_id=u
    and status='active' and role in ('owner','admin'))
$$;
-- Recompute the exact UTF-8 wire body from the saved version at every approval
-- boundary. Retain no extra copy after the author deletes the original.
create function private.dispatch_body(d private.artifact_dispatches) returns text
language sql stable set search_path='' as $$
  select v.content::text from private.workspace_library_versions v
    join private.artifact_destinations t using(workspace_id)
    where v.workspace_id=d.workspace_id and v.actor_id=d.author and v.kind='artifact'
      and v.id=d.artifact and v.revision=d.revision and v.created_at=d.saved_at
      and t.enabled and t.host=d.host and private.job_actor_allowed(d.workspace_id,d.author)
      and encode(sha256(convert_to(v.content::text,'UTF8')),'hex')=d.digest
$$;

create function private.artifact_delivery_impl(p_workspace uuid,p_command jsonb) returns jsonb
language plpgsql security definer set search_path='' as $$
declare
  actor uuid:=auth.uid(); admin boolean:=private.dispatch_admin(p_workspace,actor);
  op text:=p_command->>'action'; target uuid:=(p_command->>'id')::uuid;
  d private.artifact_dispatches%rowtype; destination text; body text;
  v private.workspace_library_versions%rowtype;
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor) then
    raise exception 'Forbidden' using errcode='42501';
  end if;
  select host into destination from private.artifact_destinations where workspace_id=p_workspace and enabled;
  update private.artifact_dispatches set state='expired',closed_at=clock_timestamp()
    where workspace_id=p_workspace and state in ('pending','approved','queued') and expires_at<=clock_timestamp();
  update private.artifact_dispatches set state='unknown',closed_at=clock_timestamp(),claim=null
    where workspace_id=p_workspace and state='sending' and sent_at<clock_timestamp()-interval '2 minutes';
  if op='request' then
    perform pg_advisory_xact_lock(hashtextextended(p_workspace::text,863));
    select * into v from private.workspace_library_versions where workspace_id=p_workspace and actor_id=actor
      and id=(p_command->>'artifact')::uuid and revision=(p_command->>'revision')::integer and kind='artifact' for share;
    if not found or destination is null or destination is distinct from p_command->>'host'
       or p_command->'consent' is distinct from 'true'::jsonb
       or v.content is distinct from p_command->'content'
       or jsonb_typeof(v.content->'text') is distinct from 'string'
       or v.content-'text'-'studio'<>'{}'::jsonb
       or (select count(*) from private.artifact_dispatches where workspace_id=p_workspace
           and created_at>clock_timestamp()-interval '1 day')>=50 then
      raise exception 'Unavailable' using errcode='42501';
    end if;
    insert into private.artifact_dispatches(id,workspace_id,author,artifact,revision,saved_at,digest,host)
      values(target,p_workspace,actor,v.id,v.revision,v.created_at,encode(sha256(convert_to(v.content::text,'UTF8')),'hex'),destination);
  elsif op='list' then
    target:=null;
  else
    select * into d from private.artifact_dispatches where workspace_id=p_workspace and id=target for update;
    if not found or (actor<>d.author and not admin) then raise exception 'Forbidden' using errcode='42501'; end if;
    if op='review' then
      if d.state in ('pending','approved','queued') then body:=private.dispatch_body(d); end if;
    elsif p_command->>'digest' is distinct from d.digest or p_command->>'host' is distinct from d.host
       or p_command->'consent' is distinct from 'true'::jsonb then
      raise exception 'Consent required' using errcode='42501';
    elsif op='revoke' and d.state in ('pending','approved','queued') then
      update private.artifact_dispatches set state='revoked',closed_at=clock_timestamp() where id=target;
    elsif op in ('approve','reject') and d.state='pending' and admin and actor<>d.author
       and (op='reject' or private.dispatch_body(d) is not null) then
      update private.artifact_dispatches set reviewer=actor,decided_at=clock_timestamp(),
        state=case when op='approve' then 'approved' else 'rejected' end where id=target;
    elsif op='queue' and d.state='approved' and actor=d.author and private.dispatch_admin(p_workspace,d.reviewer)
      and private.dispatch_body(d) is not null then
      update private.artifact_dispatches set state='queued',queued_at=clock_timestamp() where id=target;
    else raise exception 'Approval changed' using errcode='23505';
    end if;
  end if;
  return jsonb_build_object('workspace_id',p_workspace,'actor_id',actor,'admin',admin,'destination',destination,
    'body',body,'entries',(select coalesce(jsonb_agg((to_jsonb(t)-'claim') order by t.created_at desc),'[]')
      from (select * from private.artifact_dispatches where workspace_id=p_workspace and (admin or author=actor)
        and (target is null or id=target) order by created_at desc limit 50) t));
end $$;
create function public.artifact_delivery(p_workspace uuid,p_command jsonb) returns jsonb
language sql security invoker set search_path='' as $$
  select private.artifact_delivery_impl(p_workspace,p_command)
$$;

-- Commit the irreversible boundary BEFORE attempting the network call.
-- Neither a crashed process nor a lost HTTP response permits another claim.
create function private.take_artifact(w uuid,h text) returns jsonb language plpgsql security definer set search_path='' as $$
declare d private.artifact_dispatches%rowtype; body text; token uuid:=gen_random_uuid();
begin
  if not pg_has_role(session_user,'thinkframe_delivery','member') then raise exception 'Forbidden'; end if;
  select * into d from private.artifact_dispatches where workspace_id=w and host=h and state='queued'
    and expires_at>clock_timestamp()+interval '15 seconds' order by queued_at limit 1 for update skip locked;
  if not found then return null; end if;
  body:=private.dispatch_body(d);
  if body is null or not private.dispatch_admin(w,d.reviewer) or d.author=d.reviewer then
    update private.artifact_dispatches set state='revoked',closed_at=clock_timestamp() where id=d.id;
    return null;
  end if;
  update private.artifact_dispatches set state='sending',claim=token,sent_at=clock_timestamp() where id=d.id;
  return jsonb_build_object('id',d.id,'claim',token,'body',body,'digest',d.digest,'host',d.host,'workspace',w);
end $$;
create function private.finish_artifact(i uuid,c uuid,ok boolean) returns void language plpgsql security definer set search_path='' as $$
begin
  if not pg_has_role(session_user,'thinkframe_delivery','member') then raise exception 'Forbidden'; end if;
  update private.artifact_dispatches set state=case when ok then 'accepted' else 'unknown' end,
    closed_at=clock_timestamp(),claim=null where id=i and claim=c and state='sending';
  if not found then raise exception 'Stale delivery'; end if;
end $$;
revoke all on function private.dispatch_admin(uuid,uuid),private.dispatch_body(private.artifact_dispatches),
  private.artifact_delivery_impl(uuid,jsonb),public.artifact_delivery(uuid,jsonb),
  private.take_artifact(uuid,text),private.finish_artifact(uuid,uuid,boolean)
  from public,anon,authenticated,service_role;
grant execute on function private.artifact_delivery_impl(uuid,jsonb),public.artifact_delivery(uuid,jsonb) to authenticated;
grant execute on function private.take_artifact(uuid,text),private.finish_artifact(uuid,uuid,boolean) to thinkframe_delivery;
commit;
